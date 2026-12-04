defmodule Parcelio.Notifications.FollowUpDelivery do
  use Ecto.Schema

  schema "follow_up_deliveries" do
    belongs_to :notice, Parcelio.Notifications.FollowUpNotice
    belongs_to :subscription, Parcelio.Notifications.Subscription
    field :attempts, :integer, default: 0
    field :next_attempt_at, :utc_datetime
  end
end
