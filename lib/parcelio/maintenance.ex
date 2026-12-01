defmodule Parcelio.Maintenance do
  @moduledoc "Verified recovery points and instance backup policy."

  alias Parcelio.{Accounts, Repo}
  alias Parcelio.Maintenance.{Preferences, Restore, Snapshot, Storage}

  def root, do: Application.get_env(:parcelio, :backup_path)
  def available?, do: is_binary(root())
  def database, do: Repo.config()[:database] |> Path.expand()
  def preferences, do: Repo.get(Preferences, 1) || %Preferences{id: 1}
  def version, do: Snapshot.app_version()

  def request(scope, operation, args \\ []) do
    if Accounts.administrator?(scope) do
      Parcelio.Tracking.Scheduler.request_maintenance(operation, args)
    else
      {:error, :forbidden}
    end
  end

  def update_preferences(scope, attrs) do
    if Accounts.administrator?(scope) do
      Repo.transact(
        fn ->
          preferences()
          |> Preferences.changeset(attrs)
          |> Repo.insert_or_update()
        end,
        mode: :immediate
      )
    else
      {:error, :forbidden}
    end
  end

  def status do
    if available?() do
      prefs = preferences()
      now = DateTime.utc_now(:second)
      state = operation()
      inventory = Snapshot.inventory(root())

      {entries, storage_available?} =
        case inventory do
          {:ok, entries} -> {entries, true}
          _ -> {[], false}
        end

      interrupted? =
        state["phase"] in ["backup", "verify"] and
          DateTime.diff(now, parse_time(state["attempted_at"]) || now) > 310

      %{
        entries: entries,
        preferences: prefs,
        operation: state,
        last_backup: List.first(entries),
        last_verified_at: parse_time(state["verified_at"]),
        last_drill_at: parse_time(state["drill_at"]),
        next: if(prefs.automatic, do: next_slot(prefs, now)),
        warning:
          cond do
            not storage_available? ->
              "Backup storage is unavailable."

            interrupted? ->
              "A maintenance operation was interrupted. Check your recovery points."

            state["phase"] == "failed" ->
              error_message(state["error"])

            state["drill_warning"] ->
              "The isolated restore check needs attention."

            state["retention_warning"] ->
              "Backups are available. Old recovery points could not be removed."

            entries == [] ->
              "No verified recovery point is available."

            true ->
              nil
          end
      }
    else
      nil
    end
  end

  def due?(now) do
    if available?() do
      prefs = preferences()
      state = operation()
      last = parse_time(state["automatic_slot"])
      attempt = parse_time(state["attempted_at"])
      due = current_slot(prefs, now)

      prefs.automatic and
        (is_nil(last) or DateTime.compare(due, last) == :gt) and
        (is_nil(attempt) or DateTime.diff(now, attempt) >= 3_600)
    else
      false
    end
  end

  def current_slot(prefs, now) do
    local = DateTime.shift_zone!(now, prefs.timezone)
    date = DateTime.to_date(local)
    today = slot(prefs, date)
    if DateTime.compare(today, now) == :gt, do: slot(prefs, Date.add(date, -1)), else: today
  end

  def next_slot(prefs, now) do
    current = current_slot(prefs, now)
    slot(prefs, Date.add(DateTime.to_date(current), 1))
  end

  defp slot(prefs, date) do
    case DateTime.new(date, prefs.at, prefs.timezone) do
      {:ok, at} -> at
      {:ambiguous, earlier, _later} -> earlier
      {:gap, _before, after_gap} -> after_gap
    end
  end

  def run_worker(operation, args \\ []) do
    script = Path.join(System.fetch_env!("RELEASE_ROOT"), "bin/parcelio-maintenance")

    case System.cmd(script, [operation | args], stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {_output, _status} -> {:error, :worker_failed}
    end
  end

  def create(reason) when reason in ["manual", "automatic"] do
    with_database_lock(fn -> create_locked(reason) end)
  end

  def with_database_lock(fun), do: Storage.with_lock(database() <> ".operations.lock", fun)

  defp create_locked(reason) do
    with_storage(fn root ->
      track(root, "backup", fn state ->
        with :ok <- Parcelio.Maintenance.Boot.current_schema(),
             {:ok, prefs, _} <- Ecto.Migrator.with_repo(Repo, fn _ -> preferences() end),
             {:ok, entry} <- Snapshot.create(root, database(), reason) do
          now = DateTime.utc_now(:second)
          at = DateTime.to_iso8601(now)
          slot = if(reason == "automatic", do: DateTime.to_iso8601(current_slot(prefs, now)))

          complete =
            Map.merge(state, %{
              "phase" => "complete",
              "backup_id" => entry["id"],
              "verified_at" => at,
              "automatic_slot" => slot || state["automatic_slot"]
            })

          with :ok <- write_operation(root, complete) do
            status =
              Map.put(
                complete,
                "retention_warning",
                Snapshot.retain(root, prefs, entry["id"]) != :ok
              )
              |> drill_if_due(root, entry, now)

            write_operation(root, status)

            {:ok, entry}
          end
        end
      end)
    end)
  end

  defp drill_if_due(state, root, %{"id" => id}, now) do
    last = parse_time(state["drill_at"])

    if is_nil(last) or DateTime.diff(now, last, :day) >= 7 do
      case Restore.drill(Path.join(root, id), root) do
        :ok ->
          Map.merge(state, %{"drill_at" => DateTime.to_iso8601(now), "drill_warning" => false})

        _ ->
          Map.put(state, "drill_warning", true)
      end
    else
      state
    end
  end

  def verify(id) do
    if Snapshot.id?(id) do
      with_storage(fn root ->
        track(root, "verify", fn state ->
          with {:ok, %{"id" => ^id} = entry} <- Snapshot.verify(Path.join(root, id)),
               :ok <-
                 write_operation(
                   root,
                   Map.merge(state, %{
                     "phase" => "complete",
                     "verified_at" => DateTime.to_iso8601(DateTime.utc_now(:second)),
                     "verified_id" => id
                   })
                 ) do
            {:ok, entry}
          else
            {:ok, _} -> {:error, :invalid_backup_id}
            error -> error
          end
        end)
      end)
    else
      {:error, :invalid_backup_id}
    end
  end

  def pre_upgrade(source_version, source_revision) do
    with_storage(fn root ->
      Snapshot.create(root, database(), "pre-upgrade",
        source_version: source_version,
        source_revision: source_revision
      )
    end)
  end

  def with_storage(fun) do
    root = root()
    data_directory = Path.dirname(database())

    if is_binary(root) and root != data_directory and
         not String.starts_with?(root, data_directory <> "/") do
      with :ok <- Storage.private_directory(root),
           :ok <- Storage.separate_mount(root, data_directory) do
        Storage.with_lock(Path.join(root, ".maintenance.lock"), fn -> fun.(root) end)
      end
    else
      {:error, :backup_path_required}
    end
  end

  def operation(root \\ root()) do
    case root && Storage.read_json(Path.join(root, ".operation.json")) do
      {:ok, state} -> state
      _ -> %{}
    end
  end

  defp track(root, phase, fun) do
    state =
      root
      |> operation()
      |> Map.drop(["error", "retention_warning"])
      |> Map.merge(%{
        "phase" => phase,
        "attempted_at" => DateTime.to_iso8601(DateTime.utc_now(:second))
      })

    with :ok <- write_operation(root, state) do
      case fun.(state) do
        {:ok, _} = result ->
          result

        {:error, reason} = error ->
          write_operation(
            root,
            Map.merge(state, %{"phase" => "failed", "error" => error_code(reason)})
          )

          error
      end
    end
  end

  defp write_operation(root, data),
    do: Storage.write_json(Path.join(root, ".operation.json"), data)

  defp parse_time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, parsed, _} -> parsed
      _ -> nil
    end
  end

  defp parse_time(_), do: nil

  def error_code(reason)
      when reason in [:eacces, :erofs, :enoent, :enospc, :insufficient_storage],
      do: Atom.to_string(reason)

  def error_code(reason) when is_atom(reason), do: Atom.to_string(reason)
  def error_code(_), do: "maintenance_failed"

  def error_message(reason) when reason in ["enospc", "insufficient_storage"],
    do: "There is not enough free space to safely create a recovery point."

  def error_message(reason)
      when reason in [
             "eacces",
             "erofs",
             "enoent",
             "backup_path_required",
             "backup_mount_required",
             "lock_unavailable"
           ],
      do: "Backup storage is unavailable or is not writable."

  def error_message(_),
    do: "Maintenance did not complete. Check storage and the recovery instructions."
end
