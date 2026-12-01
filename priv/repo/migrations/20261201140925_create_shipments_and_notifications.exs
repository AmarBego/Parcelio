defmodule Parcelio.Repo.Migrations.CreateShipmentsAndNotifications do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :notification_preferences, :map, null: false, default: %{}
    end

    create table(:parcels) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :tracking_number, :string, null: false
      add :tracking_key, :string, null: false
      add :name, :string
      add :merchant, :string
      add :notes, :text
      add :tags, :string
      add :postcode, :string
      add :phone_digits, :string
      add :carrier_override, :string
      add :carrier, :string
      add :carrier_name, :string
      add :carrier_url, :text
      add :stage, :string
      add :status, :string
      add :status_text, :text
      add :metadata, :map, null: false, default: %{}
      add :carrier_candidates, :map, null: false, default: %{}
      add :notification_preferences, :map, null: false, default: %{}
      add :delivered_at, :utc_datetime
      add :archived_at, :utc_datetime
      add :last_synced_at, :utc_datetime
      add :last_attempt_at, :utc_datetime
      add :last_error, :string
      add :next_refresh_at, :utc_datetime
      add :refresh_after, :utc_datetime
      add :lease_until, :utc_datetime
      add :lease_token, :binary
      add :failures, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create unique_index(:parcels, [:user_id, :tracking_key])
    create index(:parcels, [:user_id, :archived_at, :delivered_at])
    create index(:parcels, [:next_refresh_at])

    create table(:tracking_snapshots) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), null: false
      add :response, :map, null: false
      add :http_status, :integer
      add :successful, :boolean, null: false
      add :estimate_changed, :boolean, null: false, default: false
      add :estimate, :map
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:tracking_snapshots, [:parcel_id, :estimate_changed, :inserted_at])

    create table(:tracking_events) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), null: false
      add :fingerprint, :string, null: false
      add :occurred_at, :utc_datetime_usec
      add :carrier_time, :string
      add :sort_time, :string
      add :tie_order, :integer, null: false, default: 0
      add :description, :text
      add :location, :string
      add :stage, :string
      add :recipient_action, :string
      add :data, :map, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:tracking_events, [:parcel_id, :fingerprint])
    create index(:tracking_events, [:parcel_id, :sort_time, :tie_order])

    create table(:push_subscriptions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :endpoint, :text, null: false
      add :p256dh, :string, null: false
      add :auth, :string, null: false
      add :label, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:push_subscriptions, [:user_id])
    create unique_index(:push_subscriptions, [:endpoint])

    create table(:notifications) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), null: false
      add :snapshot_id, references(:tracking_snapshots, on_delete: :delete_all), null: false
      add :kinds, :map, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:notifications, [:snapshot_id])

    create table(:push_deliveries) do
      add :notification_id, references(:notifications, on_delete: :delete_all), null: false
      add :subscription_id, references(:push_subscriptions, on_delete: :delete_all), null: false
      add :attempted_at, :utc_datetime
      add :sent_at, :utc_datetime
    end

    create unique_index(:push_deliveries, [:notification_id, :subscription_id])
    create index(:push_deliveries, [:subscription_id])
    create index(:push_deliveries, [:attempted_at])
  end
end
