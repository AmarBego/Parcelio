defmodule Parcelio.Repo.Migrations.AddDeliveryFollowUps do
  use Ecto.Migration

  def change do
    create table(:parcel_follow_ups) do
      add :owner_id, references(:users, on_delete: :delete_all), null: false
      add :recipient_id, references(:users, on_delete: :delete_all), null: false
      add :parcel_id, references(:parcels, on_delete: :delete_all)
      add :kind, :string, null: false
      add :title, :string
      add :due_on, :date
      add :state, :string, null: false, default: "open"
      add :manual, :boolean, null: false, default: false
      add :revision, :integer, null: false, default: 1
      add :notified, :boolean, null: false, default: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:parcel_follow_ups, [:parcel_id, :kind])
    create index(:parcel_follow_ups, [:recipient_id, :state])
    create index(:parcel_follow_ups, [:notified, :due_on])

    create table(:follow_up_notices) do
      add :follow_up_id, references(:parcel_follow_ups, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :revision, :integer, null: false
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:follow_up_notices, [:follow_up_id, :revision])
    create index(:follow_up_notices, [:user_id, :id])

    create table(:follow_up_deliveries) do
      add :notice_id, references(:follow_up_notices, on_delete: :delete_all), null: false
      add :subscription_id, references(:push_subscriptions, on_delete: :delete_all), null: false
      add :attempts, :integer, default: 0, null: false
      add :next_attempt_at, :utc_datetime, null: false
    end

    create unique_index(:follow_up_deliveries, [:notice_id, :subscription_id])
    create index(:follow_up_deliveries, [:next_attempt_at])
  end
end
