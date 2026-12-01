defmodule Parcelio.Maintenance.Boot do
  @moduledoc false

  alias Parcelio.{Maintenance, Repo}
  alias Parcelio.Maintenance.{Database, Storage}

  def prepare do
    if System.get_env("PARCELIO_SERVER_LOCK") == "1" do
      Maintenance.with_database_lock(&prepare_locked/0)
    else
      {:error, :start_with_parcelio_server}
    end
  end

  def journal_path, do: Maintenance.database() <> ".maintenance.json"

  def journal do
    case Storage.read_json(journal_path()) do
      {:error, :enoent} ->
        {:ok, %{}}

      {:ok, %{"phase" => "migrating"}} = result ->
        result

      {:ok, %{"phase" => "upgrade-blocked", "migrations" => versions}} = result
      when is_list(versions) ->
        result

      {:ok, %{"phase" => "ready", "app_version" => version, "migrations" => versions}} = result
      when is_binary(version) and is_list(versions) ->
        result

      _ ->
        {:error, :invalid_maintenance_journal}
    end
  end

  def current_schema do
    known = Database.known_migrations()

    with {:ok, state} <- journal(),
         :ok <- allow_boot(state),
         {:ok, versions} <- Database.versions(Maintenance.database()),
         :ok <- compatible(state, versions, known),
         true <- versions == known do
      :ok
    else
      false -> {:error, :schema_requires_restart}
      error -> error
    end
  end

  def empty_target? do
    path = Maintenance.database()

    Enum.all?(
      [path, path <> "-wal", path <> "-shm", path <> "-journal", journal_path()],
      fn file ->
        File.lstat(file) == {:error, :enoent}
      end
    )
  end

  defp prepare_locked do
    known = Database.known_migrations()
    clean_staging()

    with true <- known != [],
         {:ok, state} <- journal(),
         :ok <- allow_boot(state),
         {:ok, source} <- existing_versions(),
         :ok <- compatible(state, source, known),
         :ok <- migrate(state, source, known) do
      ready = %{
        "phase" => "ready",
        "app_version" => Maintenance.version(),
        "revision" => System.get_env("PARCELIO_SOURCE_REVISION", "unknown"),
        "migrations" => known
      }

      if ready == state, do: :ok, else: Storage.write_json(journal_path(), ready)
    else
      false -> {:error, :missing_release_migrations}
      error -> error
    end
  end

  def clean_staging do
    Maintenance.database()
    |> Path.dirname()
    |> Storage.clean_staging(~r/\A\.parcelio-(snapshot|write)-[0-9a-f]{24}\z/)
  end

  defp existing_versions do
    case Database.versions(Maintenance.database()) do
      {:error, :enoent} ->
        if empty_target?(), do: {:ok, []}, else: {:error, :database_missing}

      result ->
        result
    end
  end

  defp compatible(state, source, known) do
    cond do
      source != [] and not Database.supported?(source, known) ->
        {:error, :incompatible_database}

      state["app_version"] &&
          Version.compare(Maintenance.version(), state["app_version"]) == :lt ->
        {:error, :incompatible_downgrade}

      state["migrations"] && state["migrations"] != source ->
        {:error, :unexpected_database_version}

      true ->
        :ok
    end
  rescue
    Version.InvalidVersionError -> {:error, :invalid_maintenance_journal}
  end

  defp allow_boot(%{"phase" => "migrating"}), do: {:error, :recovery_required}
  defp allow_boot(_), do: :ok

  defp migrate(_state, known, known), do: :ok

  defp migrate(state, source, target) do
    with {:ok, recovery} <- recovery_point(state, source),
         :ok <-
           Storage.write_json(journal_path(), %{
             "phase" => "migrating",
             "recovery_point" => recovery,
             "source_version" => state["app_version"] || "unknown",
             "target_version" => Maintenance.version(),
             "source_migrations" => source,
             "target_migrations" => target,
             "started_at" => DateTime.to_iso8601(DateTime.utc_now(:second))
           }),
         {:ok, _, _} <-
           Ecto.Migrator.with_repo(Repo, fn repo ->
             Ecto.Migrator.run(repo, :up, all: true, log: false)
           end),
         {:ok, ^target} <- Database.verify(Maintenance.database()) do
      :ok
    else
      {:error, {:pre_upgrade_backup_failed, code}} = failure ->
        Storage.write_json(
          journal_path(),
          Map.merge(state, %{
            "phase" => "upgrade-blocked",
            "migrations" => source,
            "target_version" => Maintenance.version(),
            "error" => code
          })
        )

        failure

      {:error, _} = error ->
        error

      _ ->
        {:error, :migration_verification_failed}
    end
  rescue
    _ -> {:error, :migration_failed}
  end

  defp recovery_point(_state, []), do: {:ok, nil}

  defp recovery_point(state, _source) do
    case Maintenance.pre_upgrade(
           state["app_version"] || "unknown",
           state["revision"] || "unknown"
         ) do
      {:ok, entry} -> {:ok, entry["id"]}
      {:error, reason} -> {:error, {:pre_upgrade_backup_failed, Maintenance.error_code(reason)}}
    end
  end
end
