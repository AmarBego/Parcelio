defmodule Parcelio.Repo.Migrations.CreateMaintenancePreferences do
  use Ecto.Migration

  def change do
    create table(:maintenance_preferences, primary_key: false) do
      add :id, :integer, primary_key: true
      add :automatic, :boolean, null: false, default: true
      add :at, :time, null: false, default: "03:00:00"
      add :timezone, :string, null: false, default: "Europe/Zurich"
      add :daily, :integer, null: false, default: 7
      add :weekly, :integer, null: false, default: 4
      add :monthly, :integer, null: false, default: 3
    end
  end
end
