defmodule ParcelioWeb.SettingsComponents do
  use ParcelioWeb, :html

  def destinations do
    [
      %{id: :overview, title: "Overview", path: ~p"/settings", icon: "hero-cog-6-tooth"},
      %{
        id: :appearance,
        title: "Appearance",
        path: ~p"/settings/appearance",
        icon: "hero-swatch",
        summary: "Accent color",
        description: "Choose a color for buttons, links, and selected controls."
      },
      %{
        id: :tracking,
        title: "Tracking",
        path: ~p"/settings/tracking",
        icon: "hero-arrow-path",
        summary: "Parcel update frequency",
        description: "Choose how often Parcelio checks active parcels for updates."
      },
      %{
        id: :intelligence,
        title: "Delivery Intelligence",
        path: ~p"/settings/delivery-intelligence",
        icon: "hero-truck",
        summary: "Delivery estimate assessments",
        description: "Choose how Parcelio assesses the carrier’s delivery estimate."
      },
      %{
        id: :notifications,
        title: "Notifications",
        path: ~p"/settings/notifications",
        icon: "hero-bell",
        summary: "Alerts you receive",
        description:
          "Choose which updates you want to hear about. Individual parcels can override these preferences."
      },
      %{
        id: :devices,
        title: "Devices",
        path: ~p"/settings/devices",
        icon: "hero-device-phone-mobile",
        summary: "Browsers that receive push",
        description: "Manage the browsers and devices that receive Parcelio notifications."
      },
      %{
        id: :household,
        title: "Household",
        path: ~p"/settings/household",
        icon: "hero-user-group",
        summary: "Members and invitations",
        description: "See who’s in your household."
      },
      %{
        id: :maintenance,
        title: "Maintenance",
        path: ~p"/settings/maintenance",
        icon: "hero-archive-box",
        summary: "Backups and recovery",
        description: "Check recovery points and configure automatic backups."
      },
      %{
        id: :account,
        title: "Account",
        path: ~p"/settings/account",
        icon: "hero-user-circle",
        summary: "Sign-in and security",
        description: "Manage your sign-in details and password."
      }
    ]
  end

  def destinations(true), do: destinations()
  def destinations(false), do: Enum.reject(destinations(), &(&1.id in [:tracking, :maintenance]))

  def settings_page(:overview) do
    %{
      title: "Settings",
      description: "Manage your Parcelio preferences and account.",
      parent: nil
    }
  end

  def settings_page(:connection) do
    subpage(
      :intelligence,
      "AI connection",
      "Choose an AI provider and verify its connection."
    )
  end

  def settings_page(:advanced) do
    subpage(
      :intelligence,
      "Advanced settings",
      "Configure assessment options, the model, and usage limits."
    )
  end

  def settings_page(:usage) do
    subpage(
      :intelligence,
      "API usage",
      "Review provider requests, tokens, and estimated spending."
    )
  end

  def settings_page(:privacy) do
    subpage(
      :intelligence,
      "Privacy and consent",
      "Review what Parcelio sends to your provider and manage your consent."
    )
  end

  def settings_page(:push_setup) do
    subpage(:devices, "Web Push setup", "Configure push notifications on your Parcelio server.")
  end

  def settings_page(:password) do
    subpage(
      :account,
      "Change password",
      "Changing your password signs you out of your other sessions."
    )
  end

  def settings_page(id) do
    destinations()
    |> Enum.find(&(&1.id == id))
    |> Map.put(:parent, nil)
  end

  defp subpage(parent, title, description),
    do: %{
      title: title,
      description: description,
      parent: Enum.find(destinations(), &(&1.id == parent))
    }

  attr :action, :atom, required: true
  attr :administrator?, :boolean, default: false
  attr :legacy_path?, :boolean, default: false
  attr :has_drafts?, :boolean, default: false
  slot :inner_block, required: true

  def settings_shell(assigns) do
    page = settings_page(assigns.action)

    assigns =
      assign(assigns, page: page, active: (page.parent && page.parent.id) || assigns.action)

    ~H"""
    <div
      id="settings-workspace"
      class="settings-layout"
      phx-hook="SettingsPage"
      data-page={@action}
      data-legacy={to_string(@legacy_path?)}
      data-has-drafts={to_string(@has_drafts?)}
    >
      <nav class="settings-nav" aria-label="Settings">
        <.link
          :for={item <- destinations(@administrator?)}
          navigate={if(@action == :household or item.id == :household, do: item.path)}
          patch={if(@action != :household and item.id != :household, do: item.path)}
          id={"settings-nav-#{item.id}"}
          class={["settings-nav-link", @active == item.id && "is-current"]}
          aria-current={
            if(@active == item.id, do: if(@action == item.id, do: "page", else: "location"))
          }
        >
          <.icon name={item.icon} class="size-[18px]" />{item.title}
        </.link>
      </nav>
      <div class="settings-content">
        <.link :if={@page.parent} patch={@page.parent.path} class="settings-back" id="settings-back">
          <.icon name="hero-arrow-left" class="size-4" />{@page.parent.title}
        </.link>
        <.link
          :if={!@page.parent && @action != :overview}
          navigate={if(@action == :household, do: ~p"/settings")}
          patch={if(@action != :household, do: ~p"/settings")}
          class="settings-back settings-back-mobile"
          id="settings-back"
        >
          <.icon name="hero-arrow-left" class="size-4" /> Settings
        </.link>
        <header class="settings-heading">
          <h1 id="settings-title" tabindex="-1">{@page.title}</h1>
          <p>{@page.description}</p>
        </header>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :id, :string, required: true
  slot :inner_block, required: true

  def settings_section(assigns) do
    ~H"""
    <section class="settings-section" aria-labelledby={"#{@id}-title"} id={@id}>
      <header class="settings-section-heading">
        <h2 id={"#{@id}-title"}>{@title}</h2>
        <p :if={@description}>{@description}</p>
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :path, :string, required: true
  attr :navigate?, :boolean, default: false
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :icon, :string, default: nil
  slot :value

  def settings_link(assigns) do
    ~H"""
    <.link
      navigate={if(@navigate?, do: @path)}
      patch={if(!@navigate?, do: @path)}
      id={@id}
      class={["settings-link", @icon && "settings-link-with-icon"]}
    >
      <span :if={@icon} class="settings-link-icon">
        <.icon name={@icon} class="size-5" />
      </span>
      <span class="settings-link-copy">
        <span class="settings-label">{@title}</span>
        <span :if={@description} class="settings-description">{@description}</span>
      </span>
      <span :if={@value != []} class="settings-link-value">
        {render_slot(@value)}
      </span>
      <.icon name="hero-chevron-right" class="settings-link-chevron size-4" />
    </.link>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :options, :list, required: true
  attr :label, :string, required: true

  def settings_choices(assigns) do
    ~H"""
    <fieldset class="settings-choices">
      <legend class="sr-only">{@label}</legend>
      <label :for={{value, label, detail} <- @options} class="settings-choice">
        <input
          id={"#{@field.id}-#{value}"}
          type="radio"
          name={@field.name}
          value={value}
          checked={to_string(@field.value) == value}
          aria-labelledby={"#{@field.id}-#{value}-label"}
          aria-describedby={"#{@field.id}-#{value}-detail"}
        />
        <span>
          <span id={"#{@field.id}-#{value}-label"} class="settings-label">{label}</span>
          <span id={"#{@field.id}-#{value}-detail"} class="settings-description">{detail}</span>
        </span>
      </label>
    </fieldset>
    """
  end

  attr :id, :string, required: true
  attr :dirty?, :boolean, required: true
  attr :label, :string, default: "Save changes"

  def settings_actions(assigns) do
    ~H"""
    <div class="settings-actions">
      <span class="settings-draft" aria-live="polite">{if(@dirty?, do: "Unsaved changes")}</span>
      <button
        :if={@dirty?}
        id={"#{@id}-discard"}
        class="button settings-quiet-button"
        type="button"
        phx-click="discard-settings"
      >
        Discard
      </button>
      <button
        id={"#{@id}-save"}
        type="submit"
        class="button button-primary"
        disabled={!@dirty?}
        phx-disable-with="Saving…"
      >
        {@label}
      </button>
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  def schedule_setting(assigns) do
    ~H"""
    <div class="settings-schedule-row">
      <.input
        field={@field}
        type="checkbox"
        label={@label}
        aria-describedby="assessment-timezone"
      />
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :status, :any, required: true
  attr :id, :string, required: true

  def connection_state(assigns) do
    {label, tone} = assigns.status
    assigns = assign(assigns, label: label, tone: tone)

    ~H"""
    <span id={@id} class={["settings-status", "settings-status-#{@tone}"]} role="status">
      <.icon
        :if={@tone != :neutral}
        name={if(@tone == :success, do: "hero-check-circle", else: "hero-exclamation-circle")}
        class="size-4 shrink-0"
      />
      {@label}
    </span>
    """
  end

  def mode_label(mode) when mode in [:ai, "ai"], do: "AI-assisted"
  def mode_label(mode) when mode in [:local, "local"], do: "Local"
  def mode_label(_mode), do: "Disabled"
end
