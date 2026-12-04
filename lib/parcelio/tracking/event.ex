defmodule Parcelio.Tracking.Event do
  use Ecto.Schema

  schema "tracking_events" do
    belongs_to :parcel, Parcelio.Tracking.Parcel
    field :source_carrier, :string, virtual: true
    field :fingerprint, :string
    field :occurred_at, :utc_datetime_usec
    field :carrier_time, :string
    field :sort_time, :string
    field :tie_order, :integer, default: 0
    field :description, :string
    field :location, :string
    field :stage, :string
    field :recipient_action, :string
    field :data, :map, redact: true
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
