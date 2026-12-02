defmodule Parcelio.Accounts.OIDC.Settings do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  alias Plug.Crypto.{KeyGenerator, MessageEncryptor}

  schema "oidc_settings" do
    field :enabled, :boolean, default: false
    field :label, :string
    field :issuer, :string
    field :client_id, :string
    field :secret_ciphertext, :string, redact: true
    field :revision, :string
  end

  def changeset(settings, attrs) do
    settings
    |> cast(attrs, [:enabled, :label, :issuer, :client_id])
    |> validate_required([:enabled, :label, :issuer, :client_id])
    |> validate_length(:label, max: 60)
    |> validate_length(:issuer, max: 2_048, count: :bytes)
    |> validate_length(:client_id, max: 255, count: :bytes)
    |> validate_change(:issuer, fn :issuer, issuer ->
      if https_url?(issuer) and is_nil(URI.parse(issuer).query),
        do: [],
        else: [issuer: "must be an HTTPS issuer URL without a query or fragment"]
    end)
  end

  def https_url?(value) when is_binary(value) and byte_size(value) <= 2_048 do
    case URI.new(value) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}}
      when is_binary(host) and host != "" ->
        true

      _ ->
        false
    end
  end

  def https_url?(_), do: false

  def seal(settings, secret) do
    with {:ok, key} <- encryption_key() do
      {:ok, "v1:" <> MessageEncryptor.encrypt(secret, credential_binding(settings), key, "")}
    end
  end

  def open(%__MODULE__{secret_ciphertext: "v1:" <> ciphertext} = settings) do
    with {:ok, key} <- encryption_key(),
         {:ok, secret} <-
           MessageEncryptor.decrypt(ciphertext, credential_binding(settings), key, "") do
      {:ok, secret}
    else
      _ -> {:error, :secret_unavailable}
    end
  end

  def open(_), do: {:error, :secret_unavailable}

  defp encryption_key do
    case ParcelioWeb.Endpoint.config(:secret_key_base) do
      secret when is_binary(secret) and byte_size(secret) >= 32 ->
        {:ok, KeyGenerator.generate(secret, "parcelio/oidc/client-secret/v1", length: 32)}

      _ ->
        {:error, :secret_unavailable}
    end
  end

  defp credential_binding(settings),
    do: :erlang.term_to_binary({settings.issuer, settings.client_id})
end
