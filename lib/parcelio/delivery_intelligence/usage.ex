defmodule Parcelio.DeliveryIntelligence.Usage do
  @moduledoc "Installation-wide request ledger and conservative cost reservations."

  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]
  alias Parcelio.{DeliveryIntelligence, Repo}
  alias Parcelio.Accounts.User
  alias Parcelio.Tracking.Parcel
  alias Parcelio.DeliveryIntelligence.{Job, Settings}
  alias Parcelio.Tracking.Time, as: ParcelTime

  schema "delivery_api_requests" do
    belongs_to :user, Parcelio.Accounts.User
    field :kind, :string
    field :provider, :string, default: "openai"
    field :dispatch_key, :string
    field :model, :string
    field :effort, :string
    field :pricing, :map
    field :reserved_nanos, :integer
    field :cost_nanos, :integer
    field :input_tokens, :integer
    field :cached_tokens, :integer
    field :output_tokens, :integer
    field :reasoning_tokens, :integer
    field :response_id, :string
    field :error, :string
    field :finished_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def reserve(config, kind, body, now, dispatch_key \\ nil, claim \\ nil) do
    Repo.transact(
      fn ->
        with :ok <- authorized(config, kind, claim) do
          reserve_current(config, kind, body, now, dispatch_key)
        end
      end,
      mode: :immediate
    )
  end

  def authorized(config, kind, claim) do
    current = DeliveryIntelligence.configuration(config.user_id)

    with %User{status: :active} = user <- Repo.get(User, config.user_id),
         true <-
           config.revision == current.revision and
             config.provider_revision == current.provider_revision,
         true <- kind != "connection_test" or user.role == :administrator,
         true <- current_claim?(user.id, claim) do
      available(current, kind, DateTime.utc_now(:second))
    else
      _ -> {:error, :configuration_changed}
    end
  end

  defp current_claim?(_user_id, nil), do: true

  defp current_claim?(user_id, {parcel_id, token}) do
    Repo.exists?(
      from p in Parcel,
        join: j in Job,
        on: j.parcel_id == p.id,
        where: p.id == ^parcel_id and p.user_id == ^user_id and j.lease_token == ^token,
        where: is_nil(p.archived_at) and is_nil(p.delivered_at)
    )
  end

  @usage_fields ~w(kind reserved_nanos cost_nanos input_tokens cached_tokens output_tokens reasoning_tokens finished_at error inserted_at)a

  def retain_totals(user_id) do
    rows = from r in __MODULE__, where: r.user_id == ^user_id, select: map(r, ^@usage_fields)
    Repo.insert_all("removed_account_api_usage", rows)
    :ok
  end

  defp reserve_current(config, kind, body, now, dispatch_key) do
    with :ok <- available(config, kind, now),
         pricing when is_map(pricing) <- Settings.pricing(config) do
      # Serialized request bytes bound text tokens conservatively. Framing and
      # uncached input use a further margin, and every output token is reserved.
      input = div((byte_size(body) + 512) * 5 + 3, 4)
      reserved = cost(pricing, input, 0, config.max_output_tokens)
      limits = totals(config, now)

      cond do
        dispatch_key && Repo.exists?(from r in __MODULE__, where: r.dispatch_key == ^dispatch_key) ->
          {:error, :request_already_dispatched}

        limits.daily >= config.daily_limit ->
          {:error, :daily_limit}

        limits.monthly_nanos + reserved > Settings.scaled(config.monthly_limit, 1_000_000_000) ->
          {:error, :monthly_limit}

        limits.in_flight? ->
          {:error, :request_running}

        true ->
          Repo.insert(%__MODULE__{
            user_id: config.user_id,
            kind: kind,
            provider: Atom.to_string(config.provider),
            dispatch_key: dispatch_key,
            model: config.model,
            effort: if(config.provider == :openai, do: config.effort, else: "none"),
            pricing: pricing,
            reserved_nanos: reserved,
            inserted_at: now
          })
      end
    else
      nil -> {:error, :pricing_missing}
      error -> error
    end
  end

  def available(config, kind, now) do
    cond do
      Settings.key_required?(config) and not Settings.key_configured?(config) ->
        {:error, :key_missing}

      not config.provider_selected ->
        {:error, :external_disabled}

      kind == "assessment" and (config.mode != :ai or not Settings.consent?(config)) ->
        {:error, :external_disabled}

      config.retry_at && DateTime.after?(config.retry_at, now) ->
        {:error, :api_wait}

      kind == "assessment" and is_nil(config.verified_at) ->
        {:error, :connection_required}

      true ->
        :ok
    end
  end

  def finish(request, state, usage, now) do
    error =
      case state do
        {:ok, _} -> nil
        {:error, reason} -> Atom.to_string(reason)
      end

    input = usage[:input_tokens]
    output = usage[:output_tokens]
    cached = usage[:cached_tokens]

    amount =
      cond do
        is_integer(input) and is_integer(output) ->
          cost(request.pricing, input, cached || 0, output) +
            cache_write_surcharge(request.pricing, usage, max(0, input - (cached || 0)))

        error in ~w(invalid_credentials api_billing unsupported_configuration api_rate_limit invalid_endpoint configuration_changed external_disabled key_missing) ->
          0

        true ->
          nil
      end

    billed_usage = Map.drop(usage, [:cache_write_tokens, :long_cache_write_tokens])

    request
    |> change(Map.merge(billed_usage, %{finished_at: now, error: error, cost_nanos: amount}))
    |> Repo.update!(allow_stale: true)
  end

  # Anthropic bills cache writes at 1.25× (5 min) or 2× (1 h) the base input rate.
  defp cache_write_surcharge(pricing, usage, available) do
    written = min(usage[:cache_write_tokens] || 0, available)
    long = min(usage[:long_cache_write_tokens] || 0, written)
    div(pricing["input"] * (written + 3 * long) + 3_999, 4_000)
  end

  def cost(pricing, input, cached, output) do
    cached = min(input, cached)

    sum =
      (input - cached) * pricing["input"] + cached * pricing["cached"] +
        output * pricing["output"]

    div(sum + 999, 1_000)
  end

  def stats(config, now) do
    data = totals(config, now)

    last_success =
      Repo.one(
        from r in __MODULE__,
          where: is_nil(r.error) and not is_nil(r.finished_at),
          select: max(r.finished_at)
      )

    recent_errors =
      Repo.all(
        from r in __MODULE__,
          where: not is_nil(r.error),
          select: {r.error, r.inserted_at},
          order_by: [desc: r.id],
          limit: 3
      )

    Map.merge(data, %{last_success: last_success, recent_errors: recent_errors})
  end

  defp totals(_config, now) do
    local = DateTime.shift_zone!(now, ParcelTime.display_zone())
    today = DateTime.to_date(local)
    month = Date.beginning_of_month(today)
    day_start = boundary(today, local.time_zone)
    month_start = boundary(month, local.time_zone)
    recent = DateTime.add(now, -120, :second)
    fields = @usage_fields
    active = from r in __MODULE__, select: map(r, ^fields)
    archived = from r in {"removed_account_api_usage", __MODULE__}, select: map(r, ^fields)
    ledger = union_all(active, ^archived)
    query = from(r in subquery(ledger))

    daily = Repo.aggregate(from(r in query, where: r.inserted_at >= ^day_start), :count)

    in_flight? =
      Repo.exists?(from r in query, where: is_nil(r.finished_at) and r.inserted_at >= ^recent)

    values =
      Repo.one(
        from r in query,
          where: r.inserted_at >= ^month_start,
          select: %{
            monthly: count(r.inserted_at),
            monthly_nanos: coalesce(sum(coalesce(r.cost_nanos, r.reserved_nanos)), 0),
            estimated_nanos: coalesce(sum(r.cost_nanos), 0),
            input_tokens: coalesce(sum(r.input_tokens), 0),
            cached_tokens: coalesce(sum(r.cached_tokens), 0),
            output_tokens: coalesce(sum(r.output_tokens), 0),
            reasoning_tokens: coalesce(sum(r.reasoning_tokens), 0)
          }
      )

    monthly_successes =
      Repo.aggregate(
        from(r in query,
          where:
            r.inserted_at >= ^month_start and r.kind == "assessment" and
              is_nil(r.error) and not is_nil(r.finished_at)
        ),
        :count
      )

    Map.merge(values, %{daily: daily, in_flight?: in_flight?, successes: monthly_successes})
  end

  defp boundary(date, zone),
    do:
      date
      |> NaiveDateTime.new!(~T[00:00:00])
      |> ParcelTime.at_local_time(zone)
      |> DateTime.shift_zone!("Etc/UTC")
end
