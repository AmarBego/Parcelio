defmodule Parcelio.MaintenanceTest do
  use ExUnit.Case, async: false

  alias Exqlite.Sqlite3, as: SQLite
  alias Parcelio.{Maintenance, Repo}
  alias Parcelio.Maintenance.{Boot, Database, Preferences, Restore, Snapshot, Storage}

  setup %{tmp_dir: dir} do
    data = Path.join(dir, "data")
    backups = Path.join(dir, "backups")
    File.mkdir!(data)
    File.mkdir!(backups)
    database = Path.join(data, "parcelio.db")

    config = Application.fetch_env!(:parcelio, Repo)
    Application.put_env(:parcelio, Repo, Keyword.put(config, :database, database))
    on_exit(fn -> Application.put_env(:parcelio, Repo, config) end)

    old = Application.get_env(:parcelio, :backup_path)
    Application.put_env(:parcelio, :backup_path, backups)
    on_exit(fn -> Application.put_env(:parcelio, :backup_path, old) end)

    %{database: database, backups: backups, data: data}
  end

  @tag :tmp_dir
  test "an online snapshot contains committed changes while a WAL writer is active", ctx do
    create_database(ctx.database)

    with_connection(ctx.database, fn db ->
      :ok =
        SQLite.execute(
          db,
          "INSERT INTO parcels(id) VALUES (1); BEGIN IMMEDIATE; INSERT INTO parcels(id) VALUES (2)"
        )

      assert {:ok, entry} = Snapshot.create(ctx.backups, ctx.database, "manual")
      path = Path.join(ctx.backups, entry["id"])
      assert {:ok, ^entry} = Snapshot.verify(path)
      assert [[1]] = rows(Path.join(path, "database.sqlite3"), "SELECT id FROM parcels")
      :ok = SQLite.execute(db, "COMMIT")
    end)

    assert [[1], [2]] = rows(ctx.database, "SELECT id FROM parcels ORDER BY id")
  end

  @tag :tmp_dir
  test "invalid artifacts and symlinks cannot claim a recovery point", ctx do
    create_database(ctx.database)
    assert {:ok, entry} = Snapshot.create(ctx.backups, ctx.database, "manual")
    path = Path.join(ctx.backups, entry["id"])
    data = Path.join(path, "database.sqlite3")
    File.rename!(data, data <> ".old")
    File.ln_s!(data <> ".old", data)
    assert {:error, _} = Snapshot.verify(path)
    assert {:ok, []} = Snapshot.inventory(ctx.backups)

    File.rm!(data)
    File.rename!(data <> ".old", data)
    File.write!(Path.join(path, "manifest.json"), Jason.encode!(Map.put(entry, "format", 99)))
    assert {:error, :invalid_manifest} = Snapshot.verify(path)
  end

  @tag :tmp_dir
  test "retention ignores a corrupted newest snapshot and keeps a protected point", ctx do
    create_database(ctx.database)

    assert {:ok, protected} =
             Snapshot.create(ctx.backups, ctx.database, "pre-upgrade",
               now: ~U[2026-08-03 03:00:00Z]
             )

    assert {:ok, obsolete} =
             Snapshot.create(ctx.backups, ctx.database, "manual", now: ~U[2026-10-01 03:00:00Z])

    assert {:ok, kept} =
             Snapshot.create(ctx.backups, ctx.database, "automatic",
               now: ~U[2026-10-02 03:00:00Z]
             )

    assert {:ok, corrupt} =
             Snapshot.create(ctx.backups, ctx.database, "automatic",
               now: ~U[2026-10-03 03:00:00Z]
             )

    path = Path.join([ctx.backups, corrupt["id"], "database.sqlite3"])
    File.open!(path, [:read, :write], fn io -> IO.binwrite(io, "corrupt") end)
    assert {:error, _} = Snapshot.verify(Path.dirname(path))
    assert :ok = Snapshot.retain(ctx.backups, %Preferences{daily: 1, weekly: 0, monthly: 0})
    refute File.exists?(Path.join(ctx.backups, obsolete["id"]))
    assert {:ok, ^kept} = Snapshot.verify(Path.join(ctx.backups, kept["id"]))
    assert {:ok, ^protected} = Snapshot.verify(Path.join(ctx.backups, protected["id"]))
    assert :ok = Snapshot.remove(ctx.backups, protected["id"])
    assert {:error, :last_recovery_point} = Snapshot.remove(ctx.backups, kept["id"])
  end

  @tag :tmp_dir
  test "retention keeps the newly published backup when timestamps match", ctx do
    create_database(ctx.database)
    now = ~U[2026-10-01 03:00:00Z]

    assert {:ok, _} = Snapshot.create(ctx.backups, ctx.database, "automatic", now: now)
    assert {:ok, _} = Snapshot.create(ctx.backups, ctx.database, "manual", now: now)
    assert {:ok, [other, published]} = Snapshot.inventory(ctx.backups)
    assert other["created_at"] == published["created_at"]

    prefs = %Preferences{daily: 1, weekly: 0, monthly: 0}
    assert :ok = Snapshot.retain(ctx.backups, prefs, published["id"])

    assert {:ok, ^published} = Snapshot.verify(Path.join(ctx.backups, published["id"]))
    assert {:ok, [^published]} = Snapshot.inventory(ctx.backups)
  end

  @tag :tmp_dir
  test "independent processes cannot hold the same operation lock", ctx do
    supervisor = start_supervised!(Task.Supervisor)
    owner = self()
    lock = Path.join(ctx.data, "lock")

    task =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Storage.with_lock(lock, fn ->
          send(owner, :locked)
          receive do: (:release -> :ok)
        end)
      end)

    assert_receive :locked, 2_000
    assert {:error, :operation_in_progress} = Storage.with_lock(lock, fn -> flunk() end)
    send(task.pid, :release)
    assert :ok = Task.await(task)
  end

  @tag :tmp_dir
  test "restore rejects an occupied volume and a different deployment secret", ctx do
    create_database(ctx.database)
    assert {:ok, entry} = Snapshot.create(ctx.backups, ctx.database, "manual")
    source = Path.join(ctx.backups, entry["id"])
    assert {:error, :restore_requires_empty_volume} = Restore.run(source)

    config = Application.fetch_env!(:parcelio, Repo)
    target = Path.join(ctx.data, "restored.db")
    Application.put_env(:parcelio, Repo, Keyword.put(config, :database, target))

    endpoint = Application.fetch_env!(:parcelio, ParcelioWeb.Endpoint)
    on_exit(fn -> Application.put_env(:parcelio, ParcelioWeb.Endpoint, endpoint) end)

    Application.put_env(
      :parcelio,
      ParcelioWeb.Endpoint,
      Keyword.put(endpoint, :secret_key_base, String.duplicate("x", 64))
    )

    assert {:error, :backup_secret_mismatch} = Restore.run(source)
    refute File.exists?(target)
    Application.put_env(:parcelio, ParcelioWeb.Endpoint, endpoint)

    assert {:ok, ^entry} = Restore.run(source)
    assert {:error, :restore_requires_empty_volume} = Restore.run(source)
    assert {:ok, _} = Database.verify(target)
  end

  @tag :tmp_dir
  test "restoring a backup discards queued reminder pushes and preserves the reminder history",
       ctx do
    create_database(ctx.database)

    with_connection(ctx.database, fn db ->
      :ok =
        SQLite.execute(db, """
        CREATE TABLE parcel_follow_ups (id INTEGER PRIMARY KEY, notified INTEGER);
        CREATE TABLE follow_up_notices (id INTEGER PRIMARY KEY, follow_up_id INTEGER REFERENCES parcel_follow_ups);
        CREATE TABLE follow_up_deliveries (notice_id INTEGER REFERENCES follow_up_notices);
        INSERT INTO parcel_follow_ups VALUES (1, 1);
        INSERT INTO follow_up_notices VALUES (2, 1);
        INSERT INTO follow_up_deliveries VALUES (2);
        """)
    end)

    assert {:ok, entry} = Snapshot.create(ctx.backups, ctx.database, "manual")
    target = Path.join(ctx.data, "restored.db")
    config = Application.fetch_env!(:parcelio, Repo)
    Application.put_env(:parcelio, Repo, Keyword.put(config, :database, target))
    assert {:ok, ^entry} = Restore.run(Path.join(ctx.backups, entry["id"]))

    assert rows(target, "SELECT * FROM follow_up_deliveries") == []
    assert rows(target, "SELECT * FROM follow_up_notices") == [[2, 1]]
    assert rows(target, "SELECT * FROM parcel_follow_ups") == [[1, 1]]
    assert rows(ctx.database, "SELECT * FROM follow_up_deliveries") == [[2]]
  end

  @tag :tmp_dir
  test "incompatible or interrupted startup never creates a replacement database", ctx do
    previous = System.get_env("PARCELIO_SERVER_LOCK")
    System.put_env("PARCELIO_SERVER_LOCK", "1")

    on_exit(fn ->
      if previous,
        do: System.put_env("PARCELIO_SERVER_LOCK", previous),
        else: System.delete_env("PARCELIO_SERVER_LOCK")
    end)

    :ok = Storage.write_json(Boot.journal_path(), %{"phase" => "migrating"})
    assert {:error, :recovery_required} = Boot.prepare()
    refute File.exists?(ctx.database)

    File.rm!(Boot.journal_path())
    File.write!(ctx.database, "not SQLite")
    assert {:error, :unrecognized_database} = Boot.prepare()
    assert File.read!(ctx.database) == "not SQLite"
  end

  @tag :tmp_dir
  test "a release refuses a database with unknown applied migrations", ctx do
    create_database(ctx.database)
    before = System.get_env("PARCELIO_SERVER_LOCK")
    System.put_env("PARCELIO_SERVER_LOCK", "1")

    on_exit(fn ->
      if before,
        do: System.put_env("PARCELIO_SERVER_LOCK", before),
        else: System.delete_env("PARCELIO_SERVER_LOCK")
    end)

    with_connection(ctx.database, fn db ->
      :ok = SQLite.execute(db, "INSERT INTO schema_migrations VALUES (20990101000000)")
    end)

    assert {:error, :incompatible_database} = Boot.prepare()

    assert [[20_990_101_000_000]] =
             rows(ctx.database, "SELECT max(version) FROM schema_migrations")

    refute File.exists?(Boot.journal_path())
  end

  @tag :tmp_dir
  test "running out of space is reported before publication", ctx do
    assert {:error, :insufficient_storage} =
             Storage.require_space(ctx.backups, 1_000_000_000_000_000)

    assert {:ok, []} = Snapshot.inventory(ctx.backups)
  end

  @tag :tmp_dir
  test "a killed staging worker cannot publish and the next backup clears its files", ctx do
    create_database(ctx.database)
    supervisor = start_supervised!(Task.Supervisor)
    owner = self()

    task =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Storage.temporary(ctx.backups, ".parcelio-snapshot-", fn path ->
          File.write!(Path.join(path, "database.sqlite3"), "incomplete")
          send(owner, {:staged, path})
          receive do: (:finish -> :ok)
        end)
      end)

    assert_receive {:staged, staged}, 2_000
    Process.exit(task.pid, :kill)
    assert_receive {:DOWN, ref, :process, _, :killed}, 2_000
    assert ref == task.ref
    assert File.dir?(staged)
    assert {:ok, []} = Snapshot.inventory(ctx.backups)
    assert {:ok, entry} = Snapshot.create(ctx.backups, ctx.database, "manual")
    refute File.exists?(staged)
    assert {:ok, [^entry]} = Snapshot.inventory(ctx.backups)
  end

  @tag :tmp_dir
  test "clock transitions use one daily slot and a missed run does not replay earlier slots" do
    prefs = %Preferences{at: ~T[02:30:00], timezone: "Europe/Zurich"}
    gap = Maintenance.current_slot(prefs, ~U[2026-03-29 07:00:00Z])
    assert gap.hour == 3
    earlier = Maintenance.current_slot(prefs, ~U[2026-10-25 00:45:00Z])
    assert DateTime.to_unix(earlier) == DateTime.to_unix(~U[2026-10-25 00:30:00Z])
    assert earlier == Maintenance.current_slot(prefs, ~U[2026-10-25 01:45:00Z])

    assert DateTime.to_date(Maintenance.next_slot(prefs, ~U[2026-10-25 01:45:00Z])) ==
             ~D[2026-10-26]
  end

  defp create_database(path) do
    [first, second | _] = Database.known_migrations()

    with_connection(path, fn db ->
      :ok =
        SQLite.execute(db, """
        PRAGMA journal_mode=WAL;
        CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY);
        INSERT INTO schema_migrations VALUES (#{first}), (#{second});
        CREATE TABLE users (id INTEGER PRIMARY KEY);
        CREATE TABLE parcels (
          id INTEGER PRIMARY KEY, lease_token BLOB, lease_until TEXT, refresh_requested INTEGER
        );
        """)
    end)
  end

  defp rows(path, sql) do
    with_connection(path, fn db ->
      {:ok, statement} = SQLite.prepare(db, sql)
      {:ok, rows} = SQLite.fetch_all(db, statement)
      :ok = SQLite.release(db, statement)
      rows
    end)
  end

  defp with_connection(path, fun) do
    {:ok, db} = SQLite.open(path)

    try do
      fun.(db)
    after
      SQLite.close(db)
    end
  end
end
