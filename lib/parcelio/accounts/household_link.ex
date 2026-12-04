defmodule Parcelio.Accounts.HouseholdLink do
  use Ecto.Schema

  schema "household_links" do
    field :kind, Ecto.Enum, values: [:setup, :invitation, :recovery]
    field :digest, :binary, redact: true
    field :email, :string
    field :expires_at, :utc_datetime
    belongs_to :issuer, Parcelio.Accounts.User
    field :issuer_generation, :integer
    belongs_to :user, Parcelio.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
