defmodule Parcelio.DeliveryIntelligence.Settings do
  @moduledoc "Account preferences, provider consent, and encrypted API credentials."

  use Ecto.Schema
  import Ecto.Changeset
  alias Parcelio.DeliveryIntelligence.{Context, HTTPS}
  alias Plug.Crypto.{KeyGenerator, MessageEncryptor}

  @primary_key {:user_id, :id, autogenerate: false}
  schema "delivery_intelligence_settings" do
    field :mode, Ecto.Enum, values: [:disabled, :local, :ai], default: :disabled
    field :provider, Ecto.Enum, values: [:openai, :claude, :compatible], default: :openai
    field :provider_selected, :boolean, default: false
    field :compatible_url, :string
    field :key_ciphertext, :string, redact: true
    field :claude_key_ciphertext, :string, redact: true
    field :compatible_key_ciphertext, :string, redact: true
    field :model, :string, default: "gpt-6-luna"
    field :effort, :string, default: "low"
    field :consent_target, :string
    field :provider_revision, :integer, virtual: true
    field :test_user_id, :integer
    field :consent, :boolean, default: false
    field :claude_consent, :boolean, default: false
    field :compatible_consent, :boolean, default: false
    field :timezone, :string, default: "Europe/Zurich"
    field :morning_enabled, :boolean, default: true
    field :evening_enabled, :boolean, default: true
    field :morning_time, :time, default: ~T[07:00:00]
    field :evening_time, :time, default: ~T[23:00:00]
    field :daily_limit, :integer, default: 50
    field :monthly_limit, :decimal, default: Decimal.new("1.00")
    field :max_input_bytes, :integer, default: 8_192
    field :max_output_tokens, :integer, default: 768
    field :input_price, :decimal
    field :cached_price, :decimal
    field :output_price, :decimal
    field :manual_enabled, :boolean, default: true
    field :revision, :integer, default: 0
    field :schedule_since, :utc_datetime
    field :verified_at, :utc_datetime
    field :connection_error, :string
    field :test_at, :utc_datetime
    field :test_lease_until, :utc_datetime
    field :retry_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @efforts ~w(none low medium high xhigh max)
  @fields ~w(mode model effort timezone morning_enabled evening_enabled morning_time
    evening_time daily_limit monthly_limit max_input_bytes max_output_tokens input_price
    cached_price output_price manual_enabled)a
  @openai_rates %{
    "gpt-6-luna" => %{"input" => 100_000, "cached" => 10_000, "output" => 500_000},
    "gpt-6-sol" => %{"input" => 2_000_000, "cached" => 200_000, "output" => 10_000_000}
  }
  @claude_rates %{
    "claude-haiku-5-5" => %{"input" => 100_000, "cached" => 10_000, "output" => 500_000},
    "claude-haiku-4-5-20251001" => %{
      "input" => 1_000_000,
      "cached" => 100_000,
      "output" => 5_000_000
    },
    "claude-sonnet-4-6" => %{"input" => 3_000_000, "cached" => 300_000, "output" => 15_000_000}
  }

  def models(provider \\ :openai), do: provider |> rates() |> Map.keys() |> Enum.sort()
  def default_model(:claude), do: "claude-haiku-5-5"
  def default_model(_), do: "gpt-6-luna"
  def efforts, do: @efforts

  def provider_label(:openai), do: "OpenAI"
  def provider_label(:claude), do: "Claude"
  def provider_label(:compatible), do: "OpenAI-compatible endpoint"

  def consent_field(:openai), do: :consent
  def consent_field(:claude), do: :claude_consent
  def consent_field(:compatible), do: :compatible_consent
  def consent?(settings), do: Map.fetch!(settings, consent_field(settings.provider))

  def key_field(:openai), do: :key_ciphertext
  def key_field(:claude), do: :claude_key_ciphertext
  def key_field(:compatible), do: :compatible_key_ciphertext
  def key_configured?(settings), do: key_configured?(settings, settings.provider)

  def key_configured?(settings, provider),
    do: is_binary(Map.fetch!(settings, key_field(provider)))

  def key_required?(settings), do: settings.provider != :compatible

  def target(settings) do
    endpoint = if settings.provider == :compatible, do: settings.compatible_url
    Context.hash(:erlang.term_to_binary({settings.provider, endpoint}))
  end

  def redact(settings) do
    %{settings | key_ciphertext: nil, claude_key_ciphertext: nil, compatible_key_ciphertext: nil}
  end

  def connection_changeset(settings, attrs) do
    changeset = cast(settings, attrs, [:provider])

    changeset =
      if attrs["provider"] == "", do: put_change(changeset, :provider, nil), else: changeset

    changeset = validate_required(changeset, [:provider])

    if get_field(changeset, :provider) == :compatible do
      changeset
      |> cast(attrs, [:compatible_url, :model])
      |> validate_required([:compatible_url, :model])
      |> validate_model()
      |> validate_length(:compatible_url, max: 512)
      |> validate_change(:compatible_url, fn field, value ->
        case HTTPS.compatible_base(value) do
          {:ok, _} -> []
          _ -> [{field, "enter a valid HTTPS or local HTTP API base URL"}]
        end
      end)
      |> normalize_base_url()
    else
      changeset
    end
  end

  defp normalize_base_url(changeset) do
    case fetch_change(changeset, :compatible_url) do
      {:ok, value} ->
        case HTTPS.compatible_base(value) do
          {:ok, base} -> put_change(changeset, :compatible_url, base)
          _ -> changeset
        end

      :error ->
        changeset
    end
  end

  def changeset(settings, attrs) do
    consent = consent_field(settings.provider)

    settings
    |> cast(attrs, [consent | @fields])
    |> validate_required([consent | @fields -- [:input_price, :cached_price, :output_price]])
    |> validate_model()
    |> validate_inclusion(:effort, @efforts)
    |> validate_length(:timezone, max: 80)
    |> validate_change(:timezone, fn field, value ->
      case DateTime.shift_zone(~U[2026-01-01 00:00:00Z], value) do
        {:ok, _} -> []
        _ -> [{field, "must be an IANA time zone"}]
      end
    end)
    |> validate_number(:daily_limit, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000)
    |> validate_number(:monthly_limit, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000)
    |> validate_number(:max_input_bytes,
      greater_than_or_equal_to: 4_096,
      less_than_or_equal_to: 32_768
    )
    |> validate_number(:max_output_tokens,
      greater_than_or_equal_to: 128,
      less_than_or_equal_to: 2_048
    )
    |> validate_number(:input_price, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000)
    |> validate_number(:cached_price, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000)
    |> validate_number(:output_price, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000)
    |> validate_price_set()
    |> validate_external()
  end

  defp validate_model(changeset),
    do: validate_format(changeset, :model, ~r/\A[a-zA-Z0-9][a-zA-Z0-9._:\/-]{0,119}\z/)

  defp validate_price_set(changeset) do
    prices = Enum.map([:input_price, :cached_price, :output_price], &get_field(changeset, &1))

    if Enum.any?(prices, &is_nil/1) and Enum.any?(prices, &match?(%Decimal{}, &1)),
      do:
        add_error(
          changeset,
          :input_price,
          "enter all three prices or clear them to use model defaults"
        ),
      else: changeset
  end

  defp validate_external(changeset) do
    cond do
      get_field(changeset, :mode) != :ai ->
        changeset

      not get_field(changeset, :provider_selected) ->
        add_error(changeset, :mode, "choose an AI provider first")

      true ->
        changeset |> require_consent() |> require_pricing()
    end
  end

  defp require_consent(changeset) do
    field = consent_field(changeset.data.provider)

    if get_field(changeset, field),
      do: changeset,
      else: add_error(changeset, field, "is required for AI-assisted assessments")
  end

  defp require_pricing(changeset) do
    if pricing(apply_changes(changeset)),
      do: changeset,
      else: add_error(changeset, :input_price, "enter all three prices for a custom model")
  end

  defp rates(:openai), do: @openai_rates
  defp rates(:claude), do: @claude_rates
  defp rates(:compatible), do: %{}

  def pricing(%{
        input_price: %Decimal{} = input,
        cached_price: %Decimal{} = cached,
        output_price: %Decimal{} = output
      }) do
    %{
      "input" => scaled(input, 1_000_000),
      "cached" => scaled(cached, 1_000_000),
      "output" => scaled(output, 1_000_000)
    }
  end

  def pricing(%{model: model, provider: provider} = settings) do
    if Enum.all?([settings.input_price, settings.cached_price, settings.output_price], &is_nil/1),
      do: Map.get(rates(provider), model)
  end

  def scaled(decimal, factor),
    do: decimal |> Decimal.mult(factor) |> Decimal.round(0, :ceiling) |> Decimal.to_integer()

  @doc "The account is bound into the authenticated data as well as the settings row."
  def seal(user_id, key, provider \\ :openai)

  def seal(user_id, key, provider) when is_binary(key) do
    key = String.trim(key)

    with true <- valid_key?(key, provider),
         {:ok, secret} <- encryption_material() do
      {:ok, "v1:" <> MessageEncryptor.encrypt(key, aad(user_id, provider), secret, "")}
    else
      false -> {:error, :invalid_key_format}
      {:error, _} = error -> error
    end
  end

  def seal(_, _, _), do: {:error, :invalid_key_format}

  defp valid_key?(key, :compatible),
    do: byte_size(key) in 1..512 and Regex.match?(~r/\A[\x21-\x7e]+\z/, key)

  defp valid_key?(key, _),
    do: byte_size(key) in 16..512 and Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, key)

  def open(%__MODULE__{} = settings) do
    case Map.fetch!(settings, key_field(settings.provider)) do
      nil when settings.provider == :compatible -> {:ok, nil}
      nil -> {:error, :key_missing}
      "v1:" <> cipher -> decrypt(settings, cipher)
      _ -> {:error, :credential_unreadable}
    end
  end

  defp decrypt(settings, cipher) do
    with {:ok, secret} <- encryption_material(),
         {:ok, key} <-
           MessageEncryptor.decrypt(
             cipher,
             aad(credential_owner(settings), settings.provider),
             secret,
             ""
           ) do
      {:ok, key}
    else
      _ -> {:error, :credential_unreadable}
    end
  end

  defp encryption_material do
    case ParcelioWeb.Endpoint.config(:secret_key_base) do
      secret when is_binary(secret) and byte_size(secret) >= 32 ->
        {:ok,
         KeyGenerator.generate(secret, "parcelio/delivery-intelligence/openai/v1", length: 32)}

      _ ->
        {:error, :credential_unreadable}
    end
  end

  defp credential_owner(%{provider_revision: revision}) when is_integer(revision), do: 0
  defp credential_owner(settings), do: settings.user_id

  defp aad(0, :openai), do: "parcelio/delivery-intelligence/v1/household"
  defp aad(user_id, :openai), do: "parcelio/delivery-intelligence/v1/account/#{user_id}"
  defp aad(user_id, provider), do: "#{aad(user_id, :openai)}/#{provider}"
end
