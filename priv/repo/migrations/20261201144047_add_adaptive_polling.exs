defmodule Parcelio.Repo.Migrations.AddAdaptivePolling do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :polling_mode, :string, null: false, default: "adaptive"
    end

    alter table(:parcels) do
      add :polling_interval_seconds, :integer
      add :refresh_requested, :boolean, default: false, null: false
    end

    execute(
      "UPDATE parcels SET refresh_requested = 1 WHERE status = 'delivered' AND next_refresh_at IS NOT NULL",
      "SELECT 1"
    )

    create table(:tracking_cooldowns, primary_key: false) do
      add :source, :string, primary_key: true
      add :retry_at, :utc_datetime, null: false
    end
  end
end
