defmodule Parcelio.Tracking.ReturnReceipt do
  use Ecto.Schema

  @primary_key {:parcel_id, :id, autogenerate: false}
  schema "return_receipts" do
    belongs_to :owner, Parcelio.Accounts.User
    field :jpeg, :binary, redact: true
  end
end
