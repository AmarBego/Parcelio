defmodule Parcelio.DeliveryIntelligence.SharedProvider do
  @moduledoc "Singleton delivery provider configuration, independent of household membership."

  import Ecto.Query
  import Ecto.Changeset
  alias Parcelio.Repo
  alias Parcelio.DeliveryIntelligence.Settings

  @source "household_delivery_provider"
  @provider_fields ~w(model effort daily_limit monthly_limit max_input_bytes max_output_tokens input_price cached_price output_price)a
  @connection_fields ~w(provider provider_selected compatible_url key_ciphertext claude_key_ciphertext
    compatible_key_ciphertext verified_at connection_error test_at test_lease_until test_user_id retry_at)a

  def fields, do: @provider_fields
  def query, do: from(s in {@source, Settings}, where: s.user_id == 0)

  def get do
    Repo.one(query()) || Ecto.put_meta(%Settings{user_id: 0}, source: @source)
  end

  def merge(profile, provider) do
    fields = Map.take(Map.from_struct(provider), @provider_fields ++ @connection_fields)
    consent_field = Settings.consent_field(provider.provider)

    consent =
      profile.consent_target == Settings.target(provider) and Map.fetch!(profile, consent_field)

    profile
    |> struct!(fields)
    |> Map.replace!(:provider_revision, provider.revision)
    |> Map.replace!(consent_field, consent)
  end

  def save(changeset, settings) do
    if settings.inserted_at, do: Repo.update(changeset), else: Repo.insert(changeset)
  end

  def bump(changeset, settings, attrs \\ []) do
    change(
      changeset,
      Keyword.merge(
        [
          revision: settings.revision + 1,
          verified_at: nil,
          connection_error: nil,
          retry_at: nil,
          test_at: nil,
          test_lease_until: nil,
          test_user_id: nil
        ],
        attrs
      )
    )
    |> save(settings)
  end

  def status_update(config, changes) do
    from(s in query(), where: s.revision == ^config.provider_revision)
    |> Repo.update_all(set: changes)
  end
end
