defmodule Parcelio.Accounts.HouseholdState do
  use Ecto.Schema

  schema "household_state" do
    field :polling_mode, Ecto.Enum, values: [:adaptive, :fixed]
    field :initialized_at, :utc_datetime
    field :admin_selection_pending, :boolean, default: false
  end
end
