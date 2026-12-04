defmodule Parcelio.Repo.Migrations.FlagMissingDeliveries do
  use Ecto.Migration

  def change do
    alter table(:parcels), do: add(:missing_since, :utc_datetime)
  end
end
