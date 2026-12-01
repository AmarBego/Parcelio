defmodule Parcelio.DeliveryIntelligence.Job do
  use Ecto.Schema

  @primary_key {:parcel_id, :id, autogenerate: false}
  schema "delivery_assessment_jobs" do
    field :run_at, :utc_datetime
    field :dirty, :boolean, default: true
    field :manual_at, :utc_datetime
    field :manual_last_at, :utc_datetime
    field :last_slot, :string
    field :last_slot_at, :utc_datetime
    field :trigger, :string
    field :period, :string
    field :attempts, :integer, default: 0
    field :refresh_wait_at, :utc_datetime
    field :lease_token, :binary, redact: true
    field :lease_until, :utc_datetime
    field :last_error, :string
  end
end
