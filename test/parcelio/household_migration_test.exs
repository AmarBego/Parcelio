defmodule Parcelio.HouseholdMigrationTest do
  use ExUnit.Case

  alias Parcelio.{Accounts, Repo}
  alias Parcelio.Accounts.{Household, User}
  alias Parcelio.Tracking.Parcel

  @previous_version 20_261_201_172_226

  setup_all do
    migrations =
      for path <- Path.wildcard(Path.join(Ecto.Migrator.migrations_path(Repo), "*.exs")) do
        [version, name] = Path.basename(path, ".exs") |> String.split("_", parts: 2)
        module = Module.concat(Parcelio.Repo.Migrations, Macro.camelize(name))
        unless Code.ensure_loaded?(module), do: Code.require_file(path)
        {String.to_integer(version), module}
      end

    %{migrations: migrations}
  end

  setup context do
    path =
      Path.join(
        System.tmp_dir!(),
        "parcelio-household-test-#{System.unique_integer([:positive])}.sqlite"
      )

    on_exit(fn -> Enum.each([path, path <> "-wal", path <> "-shm"], &File.rm/1) end)

    # Establish the persistent journal mode before the pool opens parallel connections.
    {:ok, db} = Exqlite.Sqlite3.open(path)

    try do
      :ok = Exqlite.Sqlite3.execute(db, "PRAGMA journal_mode=WAL")
    after
      :ok = Exqlite.Sqlite3.close(db)
    end

    repo =
      start_supervised!(
        {Repo, name: nil, database: path, pool: DBConnection.ConnectionPool, pool_size: 4}
      )

    Repo.put_dynamic_repo(repo)

    if context[:existing],
      do: Ecto.Migrator.run(Repo, context.migrations, :up, to: @previous_version, log: false)

    %{repo: repo}
  end

  @tag :existing
  test "one existing account becomes administrator and keeps credentials and private shipments",
       %{migrations: migrations} do
    now = DateTime.utc_now(:second)
    hash = Bcrypt.hash_pwd_salt("Existing household password")
    insert_pre_household_user("owner@example.com", hash, now)
    token = :crypto.strong_rand_bytes(32)

    Repo.query!(
      "INSERT INTO users_tokens (user_id, token, context, authenticated_at, inserted_at) VALUES (1, ?, 'session', ?, ?)",
      [{:blob, token}, DateTime.to_naive(now), DateTime.to_naive(now)]
    )

    Repo.query!("""
    INSERT INTO parcels (user_id, tracking_number, tracking_key, metadata, carrier_candidates,
      notification_preferences, inserted_at, updated_at)
    VALUES (1, 'LEGACY123', 'LEGACY123', '{}', '{}', '{}', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    """)

    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false)
    assert [user] = Repo.all(User)
    assert user.role == :administrator
    assert user.hashed_password == hash
    assert Accounts.get_user_by_email(user.email) == user
    refute Accounts.get_user_by_session_token(token)
    assert %Parcel{user_id: 1, visibility: :private} = Repo.one!(Parcel)
    assert {:error, :initialized} = Household.issue_setup()
  end

  @tag :existing
  test "multiple pre-existing accounts require explicit and single-use selection", %{
    migrations: migrations
  } do
    now = DateTime.utc_now(:second)
    insert_pre_household_user("first@example.com", "first-hash", now)
    insert_pre_household_user("second@example.com", "second-hash", now)
    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false)

    assert Enum.all?(Repo.all(User), &(&1.role == :member))
    assert {:error, :initialized} = Household.issue_setup()
    assert {:ok, %{role: :administrator}} = Household.select_administrator("second@example.com")
    assert {:error, :selection_unavailable} = Household.select_administrator("first@example.com")
    assert Accounts.get_user_by_email("first@example.com").role == :member
  end

  test "upgrading v0.6 expires old household invitations and recoveries but keeps console setup",
       %{migrations: migrations} do
    Ecto.Migrator.run(Repo, migrations, :up, to: 20_261_202_013_339, log: false)

    for kind <- ["invitation", "recovery", "setup"] do
      Repo.query!(
        "INSERT INTO household_links (kind, digest, expires_at, inserted_at) VALUES (?, ?, datetime('now', '+1 hour'), CURRENT_TIMESTAMP)",
        [kind, {:blob, :crypto.strong_rand_bytes(32)}]
      )
    end

    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false)
    assert Repo.query!("SELECT kind FROM household_links").rows == [["setup"]]
  end

  test "SQLite serializes concurrent setup and invitation redemption", %{
    repo: repo,
    migrations: migrations
  } do
    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false)
    assert {:ok, token} = Household.issue_setup()
    assert {:ok, digest} = Household.exchange(:setup, token)

    assert [{:error, :invalid_link}, {:ok, admin}] =
             race(repo, :setup, digest, ["first@example.com", "second@example.com"])

    assert admin.role == :administrator
    assert Repo.aggregate(User, :count) == 1

    assert {:ok, invitation} =
             Household.invite(
               Accounts.Scope.for_user(%{admin | authenticated_at: DateTime.utc_now(:second)}),
               ""
             )

    assert {:ok, digest} = Household.exchange(:invitation, invitation)

    assert [{:error, :invalid_link}, {:ok, member}] =
             race(repo, :invitation, digest, ["third@example.com", "fourth@example.com"])

    assert member.role == :member
    assert Repo.aggregate(User, :count) == 2
  end

  test "concurrent device redemptions and browser renewal preserve revocation boundaries",
       context do
    Ecto.Migrator.run(Repo, context.migrations, :up, all: true, log: false)
    {:ok, setup} = Household.issue_setup()
    {:ok, digest} = Household.exchange(:setup, setup)
    password = "A concurrent household password"

    {:ok, user} =
      Household.register(:setup, digest, %{
        display_name: "Owner",
        email: "owner@example.test",
        password: password,
        password_confirmation: password
      })

    parent = Accounts.generate_user_session_token(user)
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    {:ok, code} = Accounts.MobileDevices.approve(Accounts.Scope.for_user(user), challenge, parent)
    supervisor = start_supervised!({Task.Supervisor, []}, id: make_ref())

    run = fn actions ->
      Task.Supervisor.async_stream_nolink(
        supervisor,
        actions,
        fn act ->
          Repo.put_dynamic_repo(context.repo)
          act.()
        end,
        max_concurrency: 2
      )
      |> Enum.map(fn {:ok, result} -> result end)
    end

    exchange = fn -> Accounts.MobileDevices.exchange(code, verifier) end
    assert [{:error, :invalid_pairing}, {:ok, _}] = run.([exchange, exchange]) |> Enum.sort()

    [rotated, _] =
      run.([
        fn -> Accounts.generate_user_session_token(user, parent, :renew) end,
        fn -> Accounts.delete_user_session_token(parent) end
      ])

    refute Accounts.get_user_by_session_token(parent)
    if rotated, do: refute(Accounts.get_user_by_session_token(rotated))
  end

  defp race(repo, kind, digest, emails) do
    supervisor = start_supervised!({Task.Supervisor, []}, id: make_ref())

    supervisor
    |> Task.Supervisor.async_stream_nolink(
      emails,
      fn email ->
        Repo.put_dynamic_repo(repo)
        password = "A concurrent household password"

        Household.register(kind, digest, %{
          display_name: "Household",
          email: email,
          password: password,
          password_confirmation: password
        })
      end,
      max_concurrency: 2
    )
    |> Enum.map(fn {:ok, result} -> result end)
    |> Enum.sort()
  end

  defp insert_pre_household_user(email, hash, now) do
    now = DateTime.to_naive(now)

    Repo.query!(
      "INSERT INTO users (email, hashed_password, confirmed_at, inserted_at, updated_at) VALUES (?, ?, ?, ?, ?)",
      [email, hash, now, now, now]
    )
  end
end
