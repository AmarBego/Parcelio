defmodule Parcelio.Repo.Migrations.AddParcelRelationships do
  use Ecto.Migration

  def change do
    alter table(:parcels) do
      add :order_group, :string
      add :leg_of_id, references(:parcels, on_delete: :delete_all)
      add :return_of_id, references(:parcels, on_delete: :nilify_all)
      add :handed_over_on, :date
    end

    create index(:parcels, [:order_group])
    create index(:parcels, [:leg_of_id])
    create index(:parcels, [:return_of_id])
  end
end
