defmodule Parcelio.Repo.Migrations.SecureBrowserSessionRotation do
  use Ecto.Migration

  def change do
    alter table(:users_tokens) do
      add :session_family, :binary
      add :family_started_at, :utc_datetime
    end

    create index(:users_tokens, [:session_family])

    create unique_index(:users_tokens, [:session_family],
             where: "context = 'session'",
             name: :one_current_browser_session
           )

    execute("DELETE FROM users_tokens WHERE context = 'session'", "SELECT 1")
  end
end
