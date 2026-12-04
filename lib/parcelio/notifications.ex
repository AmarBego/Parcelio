defmodule Parcelio.Notifications do
  @moduledoc "Notification preferences, device subscriptions, and durable Web Push deliveries."

  import Ecto.Query
  import Ecto.Changeset
  alias Parcelio.{DeliveryIntelligence, Repo, Tracking}
  alias Parcelio.DeliveryIntelligence.{Assessment, Context}
  alias Parcelio.Accounts.{MobileDevices, Scope, User}
  alias Parcelio.Notifications.{Delivery, Notification, Subscription}
  alias Parcelio.Tracking.{Engine, Follow, Parcel}

  @kinds [
    {"Delivery exceptions", "exception"},
    {"Recipient actions", "recipient_action"},
    {"Out for delivery", "out_for_delivery"},
    {"Delivered", "delivered"},
    {"Delivery estimate changes", "estimate"},
    {"New tracking scans", "events"},
    {"Delivery Intelligence", "delivery_intelligence"}
  ]
  @push_hosts ~w(fcm.googleapis.com updates.push.services.mozilla.com web.push.apple.com)
  @feed_limit 100
  @feed_max_age_hours 24

  def kinds, do: @kinds

  def public_key do
    Parcelio.Notifications.SigningKey.ensure_configured()

    with %{public_key: public, private_key: private, subject: subject}
         when is_binary(public) and is_binary(private) and is_binary(subject) <-
           Application.get_env(:web_push_ex, :vapid, []) |> Map.new(),
         {:ok, <<4, _::binary-size(64)>>} <- Base.url_decode64(public, padding: false),
         {:ok, <<_::binary-size(32)>>} <- Base.url_decode64(private, padding: false),
         true <- String.starts_with?(subject, ["mailto:", "https://"]) do
      public
    else
      _ -> nil
    end
  end

  def enabled?, do: is_binary(public_key())

  @doc "Read a bounded batch of recent, still-authorized alerts for this account."
  def alerts(%Scope{user: user}, nil) do
    cursor = Repo.one(from n in Notification, where: n.user_id == ^user.id, select: max(n.id))
    %{cursor: cursor || 0, alerts: []}
  end

  def alerts(%Scope{user: user}, cursor) when is_integer(cursor) and cursor >= 0 do
    cutoff = DateTime.add(Tracking.now(), -@feed_max_age_hours, :hour)

    rows =
      Repo.all(
        from n in Notification,
          join: recipient in assoc(n, :user),
          join: p in assoc(n, :parcel),
          left_join: f in Follow,
          on: f.parcel_id == p.id and f.user_id == recipient.id,
          where: n.user_id == ^user.id and recipient.status == :active,
          where: n.id > ^cursor and n.inserted_at >= ^cutoff and is_nil(p.archived_at),
          where:
            p.user_id == recipient.id or (p.visibility == :household and not is_nil(f.user_id)),
          order_by: [desc: n.id],
          limit: @feed_limit,
          select: {n, p, recipient, f.preferences}
      )

    newest =
      case rows do
        [{notification, _, _, _} | _] -> notification.id
        [] -> cursor
      end

    alerts =
      rows
      |> Enum.flat_map(fn {notification, parcel, recipient, follow_preferences} ->
        preferences =
          if parcel.user_id == recipient.id,
            do: parcel.notification_preferences,
            else: follow_preferences

        kinds =
          Enum.filter(notification.kinds["values"], &allowed_kind?(recipient, preferences, &1))

        with [_ | _] <- kinds,
             status when is_binary(status) <- notification_status(notification, parcel, kinds) do
          {title, body} = shipment_notification_text(parcel, status)
          [%{id: notification.id, parcel_id: parcel.id, title: title, body: body}]
        else
          _ -> []
        end
      end)
      |> Enum.uniq_by(& &1.parcel_id)
      |> Enum.reverse()

    %{cursor: newest, alerts: alerts}
  end

  def subscribe_browser(%Scope{user: user}),
    do: Phoenix.PubSub.subscribe(Parcelio.PubSub, browser_topic(user.id))

  def unsubscribe_browser(%Scope{user: user}),
    do: Phoenix.PubSub.unsubscribe(Parcelio.PubSub, browser_topic(user.id))

  @doc "Wake connected browsers after the notification transaction has committed."
  def wake_browsers(%Parcel{visibility: :private, user_id: id}), do: wake_browser(id)

  def wake_browsers(%Parcel{} = parcel) do
    Enum.each(recipients(parcel), fn {user, _preferences} -> wake_browser(user.id) end)
  end

  defp wake_browser(id),
    do: Phoenix.PubSub.broadcast(Parcelio.PubSub, browser_topic(id), :browser_alerts_available)

  defp browser_topic(id), do: "browser-alerts:#{id}"

  def list_devices(%Scope{user: user}) do
    Repo.all(
      from s in Subscription,
        join: u in assoc(s, :user),
        where: s.user_id == ^user.id and u.status == :active,
        order_by: [desc: s.id]
    )
  end

  def register_device(scope, attrs), do: register_subscription(scope, nil, attrs)

  def register_mobile_device(%Scope{} = scope, session_id, attrs) when is_integer(session_id) do
    if enabled?(),
      do: register_subscription(scope, session_id, attrs),
      else: {:error, :push_unavailable}
  end

  def mobile_registered?(%Scope{user: user}, session_id) do
    Repo.exists?(
      from d in Subscription, where: d.user_id == ^user.id and d.mobile_session_id == ^session_id
    )
  end

  def remove_mobile_device(%Scope{user: user}, session_id) do
    Repo.delete_all(
      from d in Subscription, where: d.user_id == ^user.id and d.mobile_session_id == ^session_id
    )

    :ok
  end

  defp register_subscription(
         %Scope{user: user} = scope,
         session_id,
         %{"endpoint" => endpoint, "keys" => keys} = attrs
       )
       when is_binary(endpoint) and is_map(keys) do
    with true <- allowed_endpoint?(endpoint),
         %{"p256dh" => p256dh, "auth" => auth} <- keys,
         true <- valid_keys?(p256dh, auth) do
      changes = %{
        endpoint: endpoint,
        label: if(session_id, do: "Parcelio for Android", else: label(attrs["label"])),
        p256dh: p256dh,
        auth: auth
      }

      Repo.transact(
        fn ->
          if active_device?(scope, session_id) do
            upsert_subscription(user.id, session_id, changes)
          else
            {:error, :forbidden}
          end
        end,
        mode: :immediate
      )
    else
      _ -> {:error, :invalid_subscription}
    end
  end

  defp register_subscription(_, _, _), do: {:error, :invalid_subscription}

  defp active_device?(scope, nil), do: match?(%User{}, Parcelio.Accounts.active_user(scope))
  defp active_device?(scope, session_id), do: MobileDevices.active_session?(scope, session_id)

  defp upsert_subscription(user_id, session_id, changes) do
    case Repo.get_by(Subscription, endpoint: changes.endpoint) do
      %Subscription{user_id: ^user_id, mobile_session_id: ^session_id} = existing ->
        existing |> change(changes) |> Repo.update()

      %Subscription{} ->
        {:error, :already_registered}

      nil ->
        existing = session_id && Repo.get_by(Subscription, mobile_session_id: session_id)

        if existing do
          existing |> change(changes) |> Repo.update()
        else
          %Subscription{user_id: user_id, mobile_session_id: session_id}
          |> struct!(changes)
          |> Repo.insert()
        end
    end
  end

  def remove_device(%Scope{user: user}, id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} ->
        device =
          Repo.one(
            from s in Subscription,
              join: u in assoc(s, :user),
              where: s.id == ^id and s.user_id == ^user.id and u.status == :active
          )

        case device do
          nil -> {:error, :not_found}
          device -> Repo.delete(device)
        end

      :error ->
        {:error, :not_found}
    end
  end

  def start_delivery_alerts(%Scope{user: user} = scope) do
    preferences = Map.new(~w(delivered exception recipient_action), &{&1, true})

    Repo.update_all(
      from(u in User,
        where: u.id == ^user.id and u.status == :active and u.notification_preferences == ^%{}
      ),
      set: [notification_preferences: preferences]
    )

    Parcelio.Accounts.active_user(scope)
  end

  def test_browser(scope, endpoint) when is_binary(endpoint) do
    with true <- ParcelioWeb.HouseholdRateLimit.allow?({:push_test, scope.user.id}),
         %Subscription{mobile_session_id: nil} = device <-
           Enum.find(list_devices(scope), &(&1.endpoint == endpoint)),
         true <- enabled?() and allowed_endpoint?(endpoint),
         {:ok, %{status: status}} when status in 200..299 <-
           post_message(device, %{
             title: "Parcelio",
             body: "Delivery alerts work on this device.",
             url: "/",
             tag: "parcelio-test"
           }) do
      :ok
    else
      _ -> :error
    end
  end

  def test_browser(_, _), do: :error

  def save_preferences(%Scope{} = scope, params) do
    case Parcelio.Accounts.active_user(scope) do
      %User{} = user ->
        preferences = Map.new(@kinds, fn {_label, key} -> {key, params[key] == "true"} end)
        user |> change(notification_preferences: preferences) |> Repo.update()

      nil ->
        {:error, :forbidden}
    end
  end

  def parcel_preferences(params) do
    Map.new(@kinds, fn {_label, key} -> {key, params[key]} end)
    |> Map.reject(fn {_key, value} -> value not in ["on", "off"] end)
  end

  def enqueue(_parcel, _snapshot, [], _now), do: :ok

  def enqueue(%Parcel{leg_of_id: parent} = leg, snapshot, kinds, now) when not is_nil(parent) do
    case Repo.get(Parcel, parent) do
      %Parcel{user_id: owner} = root when owner == leg.user_id ->
        enqueue(root, snapshot, kinds, now)

      _ ->
        :ok
    end
  end

  def enqueue(%Parcel{} = parcel, snapshot, kinds, now) do
    for {user, preferences} <- recipients(parcel) do
      queue(
        %Notification{
          user_id: user.id,
          parcel_id: parcel.id,
          snapshot_id: snapshot.id,
          inserted_at: now
        },
        user,
        preferences,
        kinds
      )
    end

    :ok
  end

  def enqueue_assessment(
        %Parcel{} = parcel,
        %Assessment{snapshot_id: snapshot_id} = assessment,
        now
      )
      when is_integer(snapshot_id) do
    key = Context.hash(Jason.encode!([assessment.estimate, assessment.verdict]))

    for {user, preferences} <- recipients(parcel) do
      queue(
        %Notification{
          user_id: user.id,
          parcel_id: parcel.id,
          snapshot_id: snapshot_id,
          assessment_id: assessment.id,
          assessment_key: key,
          inserted_at: now
        },
        user,
        preferences,
        ["delivery_intelligence"]
      )
    end

    :ok
  end

  def enqueue_assessment(_, _, _), do: :ok

  defp recipients(parcel) do
    Repo.all(
      from u in User,
        left_join: f in Follow,
        on: f.parcel_id == ^parcel.id and f.user_id == u.id,
        where:
          u.status == :active and
            (u.id == ^parcel.user_id or
               (^(parcel.visibility == :household) and not is_nil(f.user_id))),
        select: {u, f.preferences}
    )
    |> Enum.map(fn
      {%User{id: id} = user, _} when id == parcel.user_id ->
        {user, parcel.notification_preferences}

      {user, preferences} ->
        {user, preferences}
    end)
  end

  defp allowed_kind?(user, preferences, kind) do
    case preferences[kind] do
      "on" -> true
      "off" -> false
      _ -> user.notification_preferences[kind] == true
    end
  end

  defp queue(notification, user, preferences, kinds) do
    allowed = Enum.filter(kinds, &allowed_kind?(user, preferences, &1))

    if allowed != [] do
      sessions = MobileDevices.active_session_ids(Scope.for_user(user))
      devices = push_recipients(user, sessions)

      record = %{notification | kinds: %{"values" => allowed}}

      case Repo.insert!(record, on_conflict: :nothing) do
        %Notification{id: id} when not is_nil(id) and devices != [] ->
          Repo.insert_all(
            Delivery,
            Enum.map(devices, &%{notification_id: id, subscription_id: &1})
          )

        _ ->
          :ok
      end
    end
  end

  defp push_recipients(user, sessions) do
    if enabled?() do
      Repo.all(
        from d in Subscription,
          where: d.user_id == ^user.id,
          where: is_nil(d.mobile_session_id) or d.mobile_session_id in subquery(sessions),
          select: d.id
      )
    else
      []
    end
  end

  def cancel_pending(parcel_id, user_id) do
    from(n in Notification, where: n.parcel_id == ^parcel_id and n.user_id == ^user_id)
    |> cancel_deliveries()
  end

  def cancel_follower_pending(parcel) do
    from(n in Notification, where: n.parcel_id == ^parcel.id and n.user_id != ^parcel.user_id)
    |> cancel_deliveries()
  end

  def cancel_account_pending(user_id) do
    from(n in Notification, where: n.user_id == ^user_id)
    |> cancel_deliveries()
  end

  defp cancel_deliveries(query) do
    ids = select(query, [n], n.id)

    Repo.delete_all(
      from d in Delivery, where: d.notification_id in subquery(ids) and is_nil(d.sent_at)
    )
  end

  # Claim before calling the push service. An interrupted or ambiguous send
  # must not display the same notification again after a restart.
  def deliver_next do
    case claim_delivery() do
      {:ok, %Delivery{} = delivery} ->
        send_delivery(delivery)
        :delivered

      _ ->
        :idle
    end
  end

  defp claim_delivery do
    Repo.transact(
      fn ->
        query =
          from d in Delivery,
            join: notification in assoc(d, :notification),
            join: parcel in Parcel,
            on: notification.parcel_id == parcel.id,
            where: is_nil(d.attempted_at) and is_nil(parcel.archived_at),
            order_by: d.id,
            limit: 1

        case Repo.one(query) do
          nil ->
            {:ok, nil}

          delivery ->
            delivery
            |> change(attempted_at: Tracking.now())
            |> Repo.update()
        end
      end,
      mode: :immediate
    )
  end

  defp send_delivery(delivery) do
    with %Delivery{
           subscription: %Subscription{} = device,
           notification: %Notification{} = notification
         } <-
           Repo.get(Delivery, delivery.id) |> Repo.preload([:subscription, :notification]),
         true <- notification.user_id == device.user_id,
         true <- allowed_endpoint?(device.endpoint),
         %User{status: :active} = recipient <- Repo.get(User, notification.user_id),
         true <- active_device?(Scope.for_user(recipient), device.mobile_session_id),
         %Parcel{archived_at: nil} = parcel <-
           Tracking.get(Scope.for_user(recipient), notification.parcel_id),
         preferences when is_map(preferences) <- recipient_preferences(recipient, parcel),
         kinds when kinds != [] <-
           Enum.filter(notification.kinds["values"], &allowed_kind?(recipient, preferences, &1)),
         status when is_binary(status) <- notification_status(notification, parcel, kinds),
         true <- still_deliverable?(delivery.id) do
      {title, body} =
        if device.mobile_session_id,
          do: shipment_notification_text(parcel, status),
          else: {"Parcelio", status}

      case post(device, notification, title, body) do
        {:ok, %{status: status}} when status in 200..299 ->
          from(d in Delivery, where: d.id == ^delivery.id)
          |> Repo.update_all(set: [sent_at: Tracking.now()])

        {:ok, %{status: status}} when status in [404, 410] ->
          Repo.delete(device, stale_error_field: :id)

        _ ->
          :ok
      end
    end
  end

  defp still_deliverable?(id) do
    Repo.exists?(
      from d in Delivery,
        join: n in assoc(d, :notification),
        join: s in assoc(d, :subscription),
        join: u in assoc(n, :user),
        join: p in assoc(n, :parcel),
        left_join: f in Follow,
        on: f.parcel_id == p.id and f.user_id == u.id,
        where: d.id == ^id and is_nil(d.sent_at) and u.status == :active and s.user_id == u.id,
        where: is_nil(p.archived_at),
        where: p.user_id == u.id or (p.visibility == :household and not is_nil(f.user_id))
    )
  end

  defp recipient_preferences(%User{id: id}, %Parcel{user_id: id} = parcel),
    do: parcel.notification_preferences

  defp recipient_preferences(user, parcel) do
    case Tracking.following(Scope.for_user(user), parcel) do
      %Follow{preferences: preferences} -> preferences
      nil -> nil
    end
  end

  defp post(device, notification, title, body) do
    post_message(device, %{
      title: title,
      body: body,
      url: "/parcels/#{notification.parcel_id}",
      tag: "parcelio-#{notification.id}"
    })
  end

  def send_reminder(scope, subscription, message) do
    with %Subscription{} = device <-
           Repo.get_by(Subscription, id: subscription.id, user_id: scope.user.id),
         true <-
           active_device?(scope, device.mobile_session_id) and allowed_endpoint?(device.endpoint) and
             enabled?() do
      case post_message(device, message) do
        {:ok, %{status: status}} when status in 200..299 ->
          :ok

        {:ok, %{status: status}} when status in [404, 410] ->
          Repo.delete(device, stale_error_field: :id)
          :gone

        _ ->
          :retry
      end
    else
      _ -> :gone
    end
  end

  defp post_message(device, message) do
    subscription = %WebPushEx.Subscription{
      endpoint: URI.parse(device.endpoint),
      keys: %{p256dh: device.p256dh, auth: device.auth}
    }

    payload = Jason.encode!(message)
    request = WebPushEx.request(subscription, payload)

    Req.post(request.endpoint,
      body: request.body,
      headers: request.headers,
      redirect: false,
      retry: false,
      receive_timeout: 8_000,
      connect_options: [timeout: 3_000]
    )
  end

  defp notification_status(%Notification{assessment_id: nil}, _parcel, kinds) do
    case kinds do
      [kind] ->
        Enum.find_value(@kinds, "A shipment has an update.", fn
          {label, ^kind} -> label
          _ -> nil
        end)

      _ ->
        "A shipment has new tracking updates."
    end
  end

  defp notification_status(notification, parcel, _) do
    with %Assessment{} = assessment <- DeliveryIntelligence.latest(parcel.id),
         true <- assessment.id == notification.assessment_id,
         config = DeliveryIntelligence.configuration(parcel.user_id),
         true <- config.mode != :disabled,
         now = Tracking.now(),
         true <-
           DeliveryIntelligence.fresh?(
             assessment,
             parcel,
             DeliveryIntelligence.facts(parcel, config, now),
             now
           ) do
      "A shipment has a new delivery assessment."
    else
      _ -> nil
    end
  end

  defp shipment_notification_text(parcel, status) do
    carrier =
      parcel.carrier_name || Engine.carrier_name(parcel.carrier || parcel.carrier_override)

    labels =
      [parcel.name, parcel.merchant, carrier]
      |> Enum.map(&notification_label/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq_by(&String.downcase/1)

    case labels do
      [title | details] -> {title, Enum.join([status | details], " · ")}
      [] -> {"Parcelio", status}
    end
  end

  defp notification_label(nil), do: ""

  defp notification_label(value) do
    label = value |> String.replace(~r/\s+/u, " ") |> String.trim()
    if byte_size(label) <= 96, do: label, else: String.byte_slice(label, 0, 93) <> "…"
  end

  defp allowed_endpoint?(endpoint) when byte_size(endpoint) in 1..2048 do
    case URI.new(endpoint) do
      {:ok,
       %URI{scheme: "https", host: host, port: 443, userinfo: nil, fragment: nil, path: path}}
      when is_binary(host) and is_binary(path) and path != "/" ->
        hosts = @push_hosts ++ Application.get_env(:parcelio, :push_hosts, [])
        host in hosts or String.ends_with?(host, ".notify.windows.com")

      _ ->
        false
    end
  end

  defp allowed_endpoint?(_), do: false

  defp valid_keys?(p256dh, auth) when is_binary(p256dh) and is_binary(auth) do
    with {:ok, <<4, _::binary-size(64)>> = public} <- Base.url_decode64(p256dh, padding: false),
         {:ok, <<_::binary-size(16)>>} <- Base.url_decode64(auth, padding: false) do
      {_, private} = :crypto.generate_key(:ecdh, :prime256v1)
      is_binary(:crypto.compute_key(:ecdh, public, private, :prime256v1))
    else
      _ -> false
    end
  rescue
    ErlangError -> false
  end

  defp valid_keys?(_, _), do: false

  defp label(value) when is_binary(value) do
    case String.trim(value) do
      "" -> "Browser"
      label -> String.slice(label, 0, 80)
    end
  end

  defp label(_), do: "Browser"
end
