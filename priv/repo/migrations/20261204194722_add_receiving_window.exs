defmodule Parcelio.Repo.Migrations.AddReceivingWindow do
  use Ecto.Migration

  def change do
    alter table(:parcel_follow_ups) do
      add :receive_window, :string
    end
  end
end
