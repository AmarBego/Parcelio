defmodule Parcelio.Tracking.FollowUp do
  use Ecto.Schema

  schema "parcel_follow_ups" do
    belongs_to :owner, Parcelio.Accounts.User
    belongs_to :recipient, Parcelio.Accounts.User
    belongs_to :parcel, Parcelio.Tracking.Parcel
    field :kind, :string
    field :title, :string
    field :due_on, :date
    field :receive_window, :string
    field :state, :string, default: "open"
    field :manual, :boolean, default: false
    field :revision, :integer, default: 1
    field :notified, :boolean, default: false
    timestamps(type: :utc_datetime)
  end
end
