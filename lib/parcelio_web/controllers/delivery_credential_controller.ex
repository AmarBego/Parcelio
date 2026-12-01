defmodule ParcelioWeb.DeliveryCredentialController do
  use ParcelioWeb, :controller

  alias Parcelio.DeliveryIntelligence
  alias Parcelio.DeliveryIntelligence.Settings
  alias Parcelio.Accounts.Scope

  @form_key {__MODULE__, :form_key}
  @oaep rsa_padding: :rsa_pkcs1_oaep_padding,
        rsa_oaep_md: :sha256,
        rsa_mgf1_md: :sha256

  # Bandit request-start telemetry can contain the unread socket buffer. Seal the input
  # with a boot-scoped public key in the browser, before it enters that HTTP request.
  def form_public_key do
    case :persistent_term.get(@form_key, nil) do
      {_, public} ->
        public

      nil ->
        :global.trans({@form_key, self()}, fn ->
          case :persistent_term.get(@form_key, nil) do
            {_, public} -> public
            nil -> generate_form_key()
          end
        end)
    end
  end

  defp generate_form_key do
    private = :public_key.generate_key({:rsa, 3_072, 65_537})
    public_key = {:RSAPublicKey, elem(private, 2), elem(private, 3)}
    {_, der, _} = :public_key.pem_entry_encode(:SubjectPublicKeyInfo, public_key)
    public = Base.encode64(der)
    :persistent_term.put(@form_key, {private, public})
    public
  end

  def form_label(%Scope{user: user} = scope) do
    form_label(scope, Settings.target(DeliveryIntelligence.configuration(user.id)))
  end

  def form_label(%Scope{user: user}, target) do
    :crypto.hash(:sha256, "parcelio/delivery-key-form/v2/#{user.id}/#{target}")
    |> Base.url_encode64()
  end

  def save(conn, %{"credential" => %{"sealed_key" => sealed} = params}) do
    scope = conn.assigns.current_scope
    config = DeliveryIntelligence.configuration(scope.user.id)
    origin = Settings.target(config)

    with {:ok, attrs} <- credential_attrs(params, origin),
         {:ok, selected} <-
           Ecto.Changeset.apply_action(Settings.connection_changeset(config, attrs), :validate),
         target = Settings.target(selected),
         {:ok, key} <- open_form_key(sealed, form_label(scope, target)),
         {:ok, _} <- DeliveryIntelligence.save_key_and_test(scope, key, attrs, origin, target) do
      respond_to_save(
        conn,
        :info,
        "#{Settings.provider_label(selected.provider)} API key saved. Connection test queued."
      )
    else
      {:error, %Ecto.Changeset{}} ->
        respond_to_save(conn, :error, "Enter a valid API base URL and model.")

      {:error, reason} ->
        respond_to_save(conn, :error, DeliveryIntelligence.message(reason))
    end
  end

  def save(conn, _),
    do: respond_to_save(conn, :error, DeliveryIntelligence.message(:invalid_key_format))

  defp credential_attrs(%{"provider" => _, "origin" => origin} = attrs, origin) do
    {:ok, Map.take(attrs, ~w(provider compatible_url model))}
  end

  defp credential_attrs(%{"provider" => _}, _origin),
    do: {:error, :configuration_changed}

  defp credential_attrs(_params, _origin), do: {:ok, %{}}

  def open_form_key(sealed, label) when is_binary(sealed) and byte_size(sealed) == 512 do
    with {:ok, <<cipher::binary-size(384)>>} <- Base.decode64(sealed),
         {private, _} <- :persistent_term.get(@form_key, nil) do
      {:ok, :public_key.decrypt_private(cipher, private, [rsa_oaep_label: label] ++ @oaep)}
    else
      _ -> {:error, :key_form_expired}
    end
  rescue
    _ -> {:error, :key_form_expired}
  end

  def open_form_key(_, _), do: {:error, :invalid_key_format}

  def delete(conn, params) do
    case DeliveryIntelligence.remove_key(conn.assigns.current_scope, params["target"]) do
      {:ok, _} -> respond(conn, :info, "API key removed.")
      _ -> respond(conn, :error, "The API key could not be removed.")
    end
  end

  defp respond_to_save(conn, kind, message) do
    if "XMLHttpRequest" in get_req_header(conn, "x-requested-with") do
      conn
      |> put_status(if(kind == :info, do: :ok, else: :unprocessable_content))
      |> json(%{message: message})
    else
      respond(conn, kind, message)
    end
  end

  defp respond(conn, kind, message) do
    conn
    |> put_flash(kind, message)
    |> redirect(to: ~p"/settings/delivery-intelligence/connection")
  end
end
