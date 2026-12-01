defmodule Parcelio.Notifications.Delivery do
  use Ecto.Schema

  schema "push_deliveries" do
    belongs_to :notification, Parcelio.Notifications.Notification
    belongs_to :subscription, Parcelio.Notifications.Subscription
    field :attempted_at, :utc_datetime
    field :sent_at, :utc_datetime
  end
end
