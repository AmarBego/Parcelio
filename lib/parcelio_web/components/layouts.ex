defmodule ParcelioWeb.Layouts do
  use ParcelioWeb, :html

  embed_templates "layouts/*"

  def default_accent, do: "#268761"

  defp accent_style(conn) do
    user = conn.assigns[:current_scope] && conn.assigns.current_scope.user

    accent =
      case user do
        %{accent_color: color} when is_binary(color) -> color
        %{display_name: nil} -> "#" <> (Plug.Conn.get_cookies(conn)["parcelio_accent"] || "")
        _ -> nil
      end

    if is_binary(accent) and Regex.match?(~r/\A#[0-9a-fA-F]{6}\z/, accent) do
      color = String.downcase(accent)
      if color != default_accent(), do: "--accent: #{color}"
    end
  end

  attr :flash, :map, required: true
  attr :current_scope, :map, default: nil
  attr :section, :atom, default: :active
  attr :modal, :boolean, default: false
  slot :inner_block, required: true
  slot :dialog

  def app(assigns) do
    ~H"""
    <%= if @current_scope do %>
      <div
        id="browser-alerts"
        phx-hook="BrowserAlerts"
        phx-update="ignore"
        data-account-id={@current_scope.user.id}
        hidden
      >
      </div>
      <div class="app-shell" inert={@modal}>
        <a href="#main-content" class="skip-link">Skip to content</a>
        <aside class="sidebar">
          <.brand />
          <nav aria-label="Shipments" class="side-nav">
            <.nav_item section={@section} tab={:active} path={~p"/"} icon="hero-inbox">
              Overview
            </.nav_item>
            <.nav_item
              section={@section}
              tab={:delivered}
              path={~p"/delivered"}
              icon="hero-check-circle"
            >
              Delivered
            </.nav_item>
            <.nav_item section={@section} tab={:archived} path={~p"/archived"} icon="hero-archive-box">
              Archive
            </.nav_item>
          </nav>
          <nav class="side-bottom" aria-label="Preferences">
            <.nav_item
              section={@section}
              tab={:settings}
              path={~p"/settings"}
              icon="hero-cog-6-tooth"
            >
              Settings
            </.nav_item>
            <.nav_item
              section={@section}
              tab={:account}
              path={~p"/settings/account"}
              icon="hero-user-circle"
            >
              Account
            </.nav_item>
          </nav>
        </aside>
        <header class="mobile-header">
          <.brand />
        </header>
        <main class="workspace" id="main-content" tabindex="-1">{render_slot(@inner_block)}</main>
        <nav class="mobile-nav" aria-label="Main navigation">
          <.nav_item section={@section} tab={:active} path={~p"/"} icon="hero-inbox">
            Overview
          </.nav_item>
          <.nav_item
            section={@section}
            tab={:delivered}
            path={~p"/delivered"}
            icon="hero-check-circle"
          >
            Delivered
          </.nav_item>
          <.nav_item section={@section} tab={:archived} path={~p"/archived"} icon="hero-archive-box">
            Archive
          </.nav_item>
          <.nav_item
            section={if(@section == :account, do: :settings, else: @section)}
            tab={:settings}
            path={~p"/settings"}
            icon="hero-cog-6-tooth"
          >
            Settings
          </.nav_item>
        </nav>
      </div>
    <% else %>
      <main class="login-shell">{render_slot(@inner_block)}</main>
    <% end %>
    {render_slot(@dialog)}
    <.flash_group flash={@flash} />
    """
  end

  def brand(assigns) do
    ~H"""
    <.link href={~p"/"} class="brand" aria-label="Parcelio home">
      <span class="brand-mark"><.icon name="hero-cube" class="size-[23px]" /></span>
      <span>parcelio<span class="brand-period">.</span></span>
    </.link>
    """
  end

  attr :section, :atom, required: true
  attr :tab, :atom, required: true
  attr :path, :string, required: true
  attr :icon, :string, required: true
  attr :modal, :boolean, default: false
  slot :inner_block, required: true
  slot :dialog

  defp nav_item(assigns) do
    ~H"""
    <.link
      navigate={@path}
      class={["nav-item", @section == @tab && "is-current"]}
      aria-current={if(@section == @tab, do: "page")}
    >
      <.icon name={@icon} class="size-5" />
      <span>{render_slot(@inner_block)}</span>
    </.link>
    """
  end

  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end
end
