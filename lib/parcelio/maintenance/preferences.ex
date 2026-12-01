defmodule Parcelio.Maintenance.Preferences do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :integer, autogenerate: false}
  schema "maintenance_preferences" do
    field :automatic, :boolean, default: true
    field :at, :time, default: ~T[03:00:00]
    field :timezone, :string, default: "Europe/Zurich"
    field :daily, :integer, default: 7
    field :weekly, :integer, default: 4
    field :monthly, :integer, default: 3
  end

  def changeset(preferences, attrs) do
    preferences
    |> cast(attrs, [:automatic, :at, :timezone, :daily, :weekly, :monthly])
    |> validate_required([:automatic, :at, :timezone, :daily, :weekly, :monthly])
    |> validate_change(:timezone, fn :timezone, zone ->
      case DateTime.shift_zone(~U[2026-01-01 00:00:00Z], zone) do
        {:ok, _} -> []
        {:error, _} -> [timezone: "enter an IANA time zone, such as Europe/Zurich"]
      end
    end)
    |> validate_number(:daily, greater_than_or_equal_to: 1, less_than_or_equal_to: 30)
    |> validate_number(:weekly, greater_than_or_equal_to: 0, less_than_or_equal_to: 12)
    |> validate_number(:monthly, greater_than_or_equal_to: 0, less_than_or_equal_to: 12)
  end
end
