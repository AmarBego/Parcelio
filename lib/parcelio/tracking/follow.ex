defmodule Parcelio.Tracking.Follow do
  use Ecto.Schema

  @primary_key false
  schema "parcel_follows" do
    belongs_to :parcel, Parcelio.Tracking.Parcel, primary_key: true
    belongs_to :user, Parcelio.Accounts.User, primary_key: true
    field :preferences, :map, default: %{}
  end
end
