defmodule Parcelio.Tracking.Snapshot do
  use Ecto.Schema

  schema "tracking_snapshots" do
    belongs_to :parcel, Parcelio.Tracking.Parcel
    field :response, :map, redact: true
    field :http_status, :integer
    field :successful, :boolean
    field :estimate_changed, :boolean, default: false
    field :estimate, :map
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
