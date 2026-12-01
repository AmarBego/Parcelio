defmodule Parcelio.Repo.Migrations.AddHouseholdParcelVisibility do
  use Ecto.Migration

  def up do
    execute "ALTER TABLE parcels ADD COLUMN visibility TEXT NOT NULL DEFAULT 'private' CHECK (visibility IN ('private', 'household'))"
    create index(:parcels, [:visibility])

    create table(:parcel_follows, primary_key: false) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :preferences, :map, null: false, default: %{}
    end

    create index(:parcel_follows, [:user_id])

    alter table(:notifications) do
      add :user_id, references(:users, on_delete: :delete_all)
    end

    execute """
    UPDATE notifications SET user_id = (SELECT user_id FROM parcels WHERE parcels.id = notifications.parcel_id)
    """

    drop index(:notifications, [:snapshot_id], name: :notifications_tracking_snapshot_index)
    drop index(:notifications, [:parcel_id, :assessment_key])

    create unique_index(:notifications, [:user_id, :snapshot_id],
             where: "assessment_id IS NULL",
             name: :notifications_recipient_snapshot_index
           )

    create unique_index(:notifications, [:user_id, :parcel_id, :assessment_key],
             where: "assessment_key IS NOT NULL",
             name: :notifications_recipient_assessment_index
           )
  end
end
