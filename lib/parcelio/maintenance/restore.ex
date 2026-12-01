defmodule Parcelio.Maintenance.Restore do
  @moduledoc false

  alias Parcelio.Maintenance
  alias Parcelio.Maintenance.{Boot, Database, Snapshot, Storage}

  def run(source) do
    database = Maintenance.database()
    parent = Path.dirname(database)

    Storage.with_lock(database <> ".server.lock", fn ->
      Maintenance.with_database_lock(fn ->
        Boot.clean_staging()

        if Boot.empty_target?() do
          staged(source, parent, fn copy, entry ->
            with :ok <- Storage.sync(copy),
                 true <- Boot.empty_target?(),
                 :ok <- File.ln(copy, database),
                 :ok <- Storage.sync_directory(parent) do
              {:ok, entry}
            else
              false -> {:error, :restore_requires_empty_volume}
              error -> error
            end
          end)
        else
          {:error, :restore_requires_empty_volume}
        end
      end)
    end)
  end

  def drill(source, parent), do: staged(source, parent, fn _, _ -> :ok end)

  defp staged(source, parent, publish) do
    with {:ok, entry} <- Snapshot.verify(source),
         :ok <- compatible_version(entry["app_version"]),
         :ok <- Storage.require_space(parent, entry["bytes"] * 2) do
      Storage.temporary(parent, ".parcelio-snapshot-", fn stage ->
        copy = Path.join(stage, "database")
        input = Path.join(source, "database.sqlite3")
        checksum = entry["sha256"]
        versions = entry["migrations"]

        with :ok <- File.cp(input, copy),
             :ok <- File.chmod(copy, 0o600),
             {:ok, ^checksum} <- Storage.hash(copy),
             :ok <- Database.sanitize_restore(copy),
             {:ok, ^versions} <- Database.verify(copy),
             :ok <- Database.readable?(copy) do
          publish.(copy, entry)
        else
          {:error, _} = error -> error
          _ -> {:error, :restore_validation_failed}
        end
      end)
    end
  end

  defp compatible_version("unknown"), do: :ok

  defp compatible_version(version) do
    if Version.compare(Maintenance.version(), version) == :lt,
      do: {:error, :incompatible_downgrade},
      else: :ok
  end
end
