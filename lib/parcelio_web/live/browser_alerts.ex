defmodule ParcelioWeb.BrowserAlerts do
  @moduledoc false

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, push_event: 3]

  alias Parcelio.Notifications

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket) do
      {:cont,
       socket
       |> assign(:browser_alert_cursor, nil)
       |> attach_hook(:browser_alert_listen, :handle_event, &listen/3)
       |> attach_hook(:browser_alert_deliver, :handle_info, &deliver/2)}
    else
      {:cont, socket}
    end
  end

  defp listen("browser-alerts:listen", %{"enabled" => true}, socket) do
    case socket.assigns.browser_alert_cursor do
      nil ->
        scope = socket.assigns.current_scope
        :ok = Notifications.subscribe_browser(scope)
        %{cursor: cursor} = Notifications.alerts(scope, nil)
        {:halt, assign(socket, :browser_alert_cursor, cursor)}

      _ ->
        {:halt, socket}
    end
  end

  defp listen("browser-alerts:listen", _params, socket) do
    if socket.assigns.browser_alert_cursor != nil do
      Notifications.unsubscribe_browser(socket.assigns.current_scope)
    end

    {:halt, assign(socket, :browser_alert_cursor, nil)}
  end

  defp listen(_event, _params, socket), do: {:cont, socket}

  defp deliver(:browser_alerts_available, socket) do
    case socket.assigns.browser_alert_cursor do
      nil ->
        {:halt, socket}

      cursor ->
        %{cursor: latest, alerts: alerts} =
          Notifications.alerts(socket.assigns.current_scope, cursor)

        socket = assign(socket, :browser_alert_cursor, latest)

        {:halt,
         if(alerts == [],
           do: socket,
           else: push_event(socket, "browser-alerts", %{alerts: alerts})
         )}
    end
  end

  defp deliver(_message, socket), do: {:cont, socket}
end
