defmodule Parcelio.Notifications.SigningKey do
  use Ecto.Schema
  alias Parcelio.Repo
  alias Plug.Crypto.{KeyGenerator, MessageEncryptor}

  schema "web_push_keys" do
    field :public_key, :string
    field :sealed_key, :string, redact: true
  end

  def ensure_configured do
    configured = Application.get_env(:web_push_ex, :vapid, [])

    if Application.get_env(:parcelio, :automatic_web_push, true) and
         Enum.all?([:public_key, :private_key], &(configured[&1] in [nil, ""])) do
      with {:ok, row} <- stored_key(),
           {:ok, private} <-
             MessageEncryptor.decrypt(row.sealed_key, row.public_key, encryption_key(), "") do
        subject =
          case configured[:subject] do
            contact when is_binary(contact) and contact != "" -> contact
            _ -> ParcelioWeb.Endpoint.url()
          end

        Application.put_env(:web_push_ex, :vapid,
          public_key: row.public_key,
          private_key: private,
          subject: subject
        )
      end
    end
  end

  defp stored_key do
    Repo.transact(
      fn ->
        case Repo.get(__MODULE__, 1) do
          nil ->
            {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
            public = WebPushEx.encode(public)

            sealed =
              MessageEncryptor.encrypt(WebPushEx.encode(private), public, encryption_key(), "")

            Repo.insert(%__MODULE__{id: 1, public_key: public, sealed_key: sealed})

          row ->
            {:ok, row}
        end
      end,
      mode: :immediate
    )
  end

  defp encryption_key do
    KeyGenerator.generate(
      ParcelioWeb.Endpoint.config(:secret_key_base),
      "parcelio/push-signing-key/v1",
      length: 32
    )
  end
end
