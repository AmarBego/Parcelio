defmodule Parcelio.Repo.Migrations.AddHouseholdAccounts do
  use Ecto.Migration

  def up do
    execute "ALTER TABLE users ADD COLUMN display_name TEXT"

    execute "ALTER TABLE users ADD COLUMN role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('member', 'administrator'))"

    execute "ALTER TABLE users ADD COLUMN status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled'))"

    create index(:users, [:role, :status])

    create table(:household_state, primary_key: false) do
      add :id, :integer, primary_key: true
      add :initialized_at, :utc_datetime
      add :admin_selection_pending, :boolean, null: false, default: false
    end

    execute """
    INSERT INTO household_state (id, initialized_at, admin_selection_pending)
    SELECT 1, CASE WHEN COUNT(*) > 0 THEN CURRENT_TIMESTAMP END, COUNT(*) > 1 FROM users
    """

    execute """
    UPDATE users SET role = 'administrator' WHERE (SELECT COUNT(*) FROM users) = 1
    """

    execute """
    CREATE TRIGGER users_initialize_household AFTER INSERT ON users
    BEGIN
      UPDATE household_state SET initialized_at = CURRENT_TIMESTAMP
      WHERE id = 1 AND initialized_at IS NULL;
    END
    """

    create table(:household_links) do
      add :kind, :string, null: false
      add :digest, :binary, null: false
      add :email, :string
      add :user_id, references(:users, on_delete: :delete_all)
      add :expires_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:household_links, [:digest])
    create index(:household_links, [:kind, :expires_at])
    create index(:household_links, [:user_id, :kind])
  end

  def down do
    drop table(:household_links)
    execute "DROP TRIGGER users_initialize_household"
    drop table(:household_state)
    drop index(:users, [:role, :status])
    execute "ALTER TABLE users DROP COLUMN status"
    execute "ALTER TABLE users DROP COLUMN role"
    execute "ALTER TABLE users DROP COLUMN display_name"
  end
end
