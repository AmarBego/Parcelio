defmodule Parcelio.Repo.Migrations.AddParcelPickupCollector do
  use Ecto.Migration

  def change do
    alter table(:parcels) do
      add :pickup_by_id, references(:users, on_delete: :nilify_all)
    end

    create index(:parcels, [:pickup_by_id])
  end
end
