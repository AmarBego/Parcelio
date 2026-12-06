defmodule Parcelio.Maintenance.Database do
  @moduledoc false

  alias Exqlite.Sqlite3, as: SQLite
  alias Parcelio.Maintenance.Storage
  alias Parcelio.Repo

  def known_migrations do
    Repo
    |> Ecto.Migrator.migrations_path()
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.map(fn file -> file |> Path.basename() |> Integer.parse() |> elem(0) end)
    |> Enum.sort()
  end

  def supported?(versions, known \\ known_migrations()),
    do: versions != [] and versions == Enum.take(known, length(versions))

  def versions(path), do: with_database(path, :readonly, &migrations/1)

  def copy(source, destination) do
    with_database(source, :readonly, fn db ->
      with :ok <- SQLite.execute(db, "PRAGMA synchronous=FULL"),
           {:ok, []} <- query(db, "VACUUM INTO ?", [destination]),
           :ok <- File.chmod(destination, 0o600) do
        Storage.sync(destination)
      end
    end)
  end

  def verify(path) do
    with_database(path, :readonly, fn db ->
      with {:ok, [["ok"]]} <- query(db, "PRAGMA integrity_check(1)"),
           {:ok, []} <- query(db, "SELECT 1 FROM pragma_foreign_key_check LIMIT 1"),
           {:ok, versions} <- migrations(db),
           true <- supported?(versions) do
        {:ok, versions}
      else
        _ -> {:error, :database_integrity_or_schema}
      end
    end)
  end

  defp migrations(db) do
    with {:ok, rows} <-
           query(db, "SELECT version FROM schema_migrations ORDER BY version"),
         true <- Enum.all?(rows, &match?([version] when is_integer(version), &1)),
         {:ok, [[2]]} <-
           query(
             db,
             "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('users', 'parcels')"
           ) do
      {:ok, List.flatten(rows)}
    else
      _ -> {:error, :unrecognized_database}
    end
  end

  def sanitize_restore(path) do
    with_database(path, :readwrite, fn db ->
      with :ok <- SQLite.execute(db, "PRAGMA foreign_keys=ON"),
           :ok <- SQLite.execute(db, "BEGIN IMMEDIATE"),
           :ok <- clear_dispatch(db),
           :ok <- SQLite.execute(db, "COMMIT"),
           {:ok, [["delete"]]} <- query(db, "PRAGMA journal_mode=DELETE") do
        :ok
      end
    end)
  end

  defp clear_dispatch(db) do
    with {:ok, tables} <- query(db, "SELECT name FROM sqlite_master WHERE type='table'") do
      [
        {"users_tokens", "DELETE FROM users_tokens"},
        {"push_deliveries", "DELETE FROM push_deliveries WHERE sent_at IS NULL"},
        {"follow_up_deliveries", "DELETE FROM follow_up_deliveries"},
        {"household_links", "DELETE FROM household_links"},
        {"delivery_assessment_jobs", "DELETE FROM delivery_assessment_jobs"},
        {"parcels", "UPDATE parcels SET lease_token=NULL, lease_until=NULL, refresh_requested=0"},
        {"delivery_intelligence_settings",
         "UPDATE delivery_intelligence_settings SET test_at=NULL, test_lease_until=NULL, schedule_since=CURRENT_TIMESTAMP"},
        {"household_delivery_provider",
         """
         UPDATE household_delivery_provider SET test_at=NULL, test_lease_until=NULL, test_user_id=NULL;
         UPDATE delivery_intelligence_settings SET test_user_id=NULL;
         """}
      ]
      |> Enum.filter(fn {table, _} -> [table] in tables end)
      |> Enum.map_join(";\n", &elem(&1, 1))
      |> then(&SQLite.execute(db, &1))
    end
  end

  def readable?(path) do
    with_database(path, :readonly, fn db ->
      with {:ok, [[_]]} <- query(db, "SELECT count(*) FROM users"),
           {:ok, [[_]]} <- query(db, "SELECT count(*) FROM parcels"),
           do: :ok
    end)
  end

  defp with_database(path, mode, fun) do
    with {:ok, %{size: size}} when size > 0 <- Storage.regular(path),
         {:ok, db} <- SQLite.open(path, mode: mode) do
      try do
        with :ok <- SQLite.set_busy_timeout(db, 5_000),
             :ok <- SQLite.execute(db, "PRAGMA trusted_schema=OFF") do
          fun.(db)
        end
      after
        SQLite.close(db)
      end
    else
      {:ok, _} -> {:error, :unrecognized_database}
      error -> error
    end
  end

  defp query(db, sql, params \\ []) do
    with {:ok, statement} <- SQLite.prepare(db, sql) do
      try do
        with :ok <- SQLite.bind(statement, params), do: SQLite.fetch_all(db, statement, 32)
      after
        SQLite.release(db, statement)
      end
    end
  end
end
