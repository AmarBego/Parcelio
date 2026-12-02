defmodule Parcelio.Notifications.Subscription do
  use Ecto.Schema

  schema "push_subscriptions" do
    belongs_to :user, Parcelio.Accounts.User
    belongs_to :mobile_session, Parcelio.Accounts.UserToken
    field :endpoint, :string, redact: true
    field :p256dh, :string, redact: true
    field :auth, :string, redact: true
    field :label, :string
    timestamps(type: :utc_datetime)
  end
end
