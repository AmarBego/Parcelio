defmodule Parcelio.Notifications.FollowUpNotice do
  use Ecto.Schema

  schema "follow_up_notices" do
    belongs_to :follow_up, Parcelio.Tracking.FollowUp
    belongs_to :user, Parcelio.Accounts.User
    field :revision, :integer
    field :inserted_at, :utc_datetime
  end
end
