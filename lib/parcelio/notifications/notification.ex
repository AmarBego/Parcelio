defmodule Parcelio.Notifications.Notification do
  use Ecto.Schema

  schema "notifications" do
    belongs_to :user, Parcelio.Accounts.User
    belongs_to :parcel, Parcelio.Tracking.Parcel
    belongs_to :snapshot, Parcelio.Tracking.Snapshot
    belongs_to :assessment, Parcelio.DeliveryIntelligence.Assessment
    field :assessment_key, :string
    field :kinds, :map
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
