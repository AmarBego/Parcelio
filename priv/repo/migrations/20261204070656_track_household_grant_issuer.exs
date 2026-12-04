defmodule Parcelio.Repo.Migrations.TrackHouseholdGrantIssuer do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :grant_generation, :integer, null: false, default: 0
    end

    alter table(:household_links) do
      add :issuer_id, references(:users, on_delete: :delete_all)
      add :issuer_generation, :integer
    end

    create index(:household_links, [:issuer_id])
    execute("DELETE FROM household_links WHERE kind IN ('invitation','recovery')", "SELECT 1")
  end
end
