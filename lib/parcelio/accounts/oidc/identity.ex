defmodule Parcelio.Accounts.OIDC.Identity do
  @moduledoc false
  use Ecto.Schema

  schema "oidc_identities" do
    belongs_to :user, Parcelio.Accounts.User
    field :issuer, :string
    field :subject, :string, redact: true
  end
end
