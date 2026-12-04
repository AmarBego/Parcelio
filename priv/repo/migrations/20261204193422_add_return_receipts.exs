defmodule Parcelio.Repo.Migrations.AddReturnReceipts do
  use Ecto.Migration

  def change do
    create table(:return_receipts, primary_key: false) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), primary_key: true
      add :owner_id, references(:users, on_delete: :delete_all), null: false
      add :jpeg, :binary, null: false
    end
  end
end
