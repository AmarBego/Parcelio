defmodule Parcelio.Tracking.Parcel do
  use Ecto.Schema
  import Ecto.Changeset

  schema "parcels" do
    belongs_to :user, Parcelio.Accounts.User
    belongs_to :pickup_by, Parcelio.Accounts.User
    field :visibility, Ecto.Enum, values: [:private, :household], default: :private
    field :order_group, :string
    field :order_progress, :string, virtual: true
    field :leg_of_id, :id
    field :return_of_id, :id
    field :handed_over_on, :date
    field :tracking_number, :string
    field :tracking_key, :string
    field :name, :string
    field :merchant, :string
    field :notes, :string
    field :tags, :string
    field :postcode, :string, redact: true
    field :phone_digits, :string, redact: true
    field :carrier_override, :string
    field :carrier, :string
    field :carrier_name, :string
    field :carrier_url, :string
    field :stage, :string
    field :status, :string
    field :status_text, :string
    field :metadata, :map, default: %{}
    field :carrier_candidates, :map, default: %{}
    field :notification_preferences, :map, default: %{}
    field :missing_since, :utc_datetime
    field :delivered_at, :utc_datetime
    field :archived_at, :utc_datetime
    field :last_synced_at, :utc_datetime
    field :last_attempt_at, :utc_datetime
    field :last_error, :string
    field :polling_interval_seconds, :integer
    field :refresh_requested, :boolean, default: false
    field :next_refresh_at, :utc_datetime
    field :refresh_after, :utc_datetime
    field :lease_until, :utc_datetime
    field :lease_token, :binary, redact: true
    field :failures, :integer, default: 0
    timestamps(type: :utc_datetime)
  end

  @editable ~w(name merchant notes tags carrier_override postcode phone_digits visibility)a

  def changeset(parcel, attrs) do
    fields = if parcel.id, do: @editable, else: [:tracking_number | @editable]

    parcel
    |> cast(attrs, fields)
    |> update_change(:tracking_number, &normalize_number/1)
    |> update_change(:name, &String.trim/1)
    |> update_change(:merchant, &String.trim/1)
    |> update_change(:postcode, &String.trim/1)
    |> update_change(:phone_digits, &String.trim/1)
    |> update_change(:tags, &normalize_tags/1)
    |> validate_required([:tracking_number, :visibility])
    |> validate_length(:tracking_number, min: 4, max: 100)
    |> validate_format(:tracking_number, ~r|^[A-Z0-9][A-Z0-9 ./_-]*[A-Z0-9]$|,
      message: "use letters, digits and tracking number separators"
    )
    |> validate_length(:name, max: 120)
    |> validate_length(:merchant, max: 120)
    |> validate_length(:notes, max: 4_000)
    |> validate_length(:tags, max: 300)
    |> validate_format(:carrier_override, ~r/^[a-z0-9][a-z0-9-]{0,79}$/)
    |> validate_length(:postcode, max: 20)
    |> validate_format(:phone_digits, ~r/^\d{2,8}$/, message: "enter 2 to 8 digits")
    |> put_number_key()
    |> unique_constraint(:tracking_number,
      name: :parcels_user_id_tracking_key_index,
      message: "is already in your shipments"
    )
  end

  def ready_for_pickup?(parcel) do
    is_nil(parcel.archived_at) and parcel.status != "delivered" and
      (parcel.stage || parcel.status) == "ready_for_pickup"
  end

  def tag_list(nil), do: []
  def tag_list(tags), do: String.split(tags, ", ", trim: true)

  defp normalize_number(value), do: value |> String.trim() |> String.upcase()

  defp put_number_key(changeset) do
    case get_change(changeset, :tracking_number) do
      number when is_binary(number) ->
        put_change(changeset, :tracking_key, String.replace(number, ~r/[^A-Z0-9]/, ""))

      _ ->
        changeset
    end
  end

  defp normalize_tags(value) do
    value
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq_by(&String.downcase/1)
    |> Enum.join(", ")
  end
end
