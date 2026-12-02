defmodule ParcelioWeb.SettingsComponents do
  use ParcelioWeb, :html

  alias Parcelio.Accounts.User

  def settings_page(action) do
    {title, path, parent} = page(action)
    %{title: title, path: path, parent: parent}
  end

  defp page(:overview), do: {"Settings", ~p"/settings", nil}
  defp page(:account), do: {"Account", ~p"/settings/account", :overview}
  defp page(:devices), do: {"Devices", ~p"/settings/devices", :overview}
  defp page(:appearance), do: {"Appearance", ~p"/settings/appearance", :overview}

  defp page(:notifications),
    do: {"Shipment notifications", ~p"/settings/notifications", :overview}

  defp page(:intelligence),
    do: {"Delivery Intelligence", ~p"/settings/delivery-intelligence", :overview}

  defp page(:household), do: {"Household members", ~p"/settings/household", :overview}
  defp page(:tracking), do: {"Tracking frequency", ~p"/settings/tracking", :overview}
  defp page(:maintenance), do: {"Backups", ~p"/settings/maintenance", :overview}

  defp page(:connection),
    do: {"AI provider", ~p"/settings/delivery-intelligence/connection", :intelligence}

  defp page(:advanced),
    do: {"Advanced settings", ~p"/settings/delivery-intelligence/advanced", :intelligence}

  defp page(:usage), do: {"API usage", ~p"/settings/delivery-intelligence/usage", :intelligence}

  defp page(:privacy),
    do: {"Privacy and consent", ~p"/settings/delivery-intelligence/privacy", :intelligence}

  defp page(:push_setup), do: {"Web Push setup", ~p"/settings/devices/setup", :devices}
  defp page(:android_sessions), do: {"Android sessions", ~p"/settings/devices/android", :devices}
  defp page(:password), do: {"Change password", ~p"/settings/account/password", :account}

  defp page(:single_sign_on),
    do: {"Single sign-on", ~p"/settings/account/single-sign-on", :account}

  def accent_choices do
    [
      {"Ocean", "#2580e2"},
      {"Pine", Layouts.default_accent()},
      {"Iris", "#6954cd"},
      {"Plum", "#a9538d"},
      {"Copper", "#b75c30"}
    ]
  end

  def accent_name(color),
    do:
      Enum.find_value(accent_choices(), "Custom", fn {name, hex} -> if hex == color, do: name end)

  attr :action, :atom, required: true
  attr :legacy_path?, :boolean, default: false
  attr :has_drafts?, :boolean, default: false
  slot :inner_block, required: true

  def settings_shell(assigns) do
    page = settings_page(assigns.action)
    controller? = assigns.action in [:single_sign_on, :android_sessions]
    parent = page.parent && settings_page(page.parent)

    assigns = assign(assigns, page: page, parent: parent, controller?: controller?)

    ~H"""
    <div
      id="settings-workspace"
      class="settings-layout"
      phx-hook={if(!@controller?, do: "SettingsPage")}
      data-page={@action}
      data-parent={@page.parent}
      data-legacy={to_string(@legacy_path?)}
      data-has-drafts={to_string(@has_drafts?)}
    >
      <header class="settings-heading">
        <.link
          :if={@parent}
          id="settings-back"
          class="settings-back"
          href={if(@controller?, do: @parent.path)}
          navigate={if(@action == :household, do: @parent.path)}
          patch={if(!@controller? && @action != :household, do: @parent.path)}
        >
          <.icon name="hero-chevron-left" class="size-4" /> {@parent.title}
        </.link>
        <h1 id="settings-title" tabindex="-1">{@page.title}</h1>
      </header>
      <div class="settings-content">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, default: nil
  attr :description, :string, default: nil
  attr :rows, :boolean, default: false
  slot :inner_block, required: true

  def settings_section(assigns) do
    ~H"""
    <section id={@id} class="settings-section" aria-labelledby={if(@title, do: "#{@id}-title")}>
      <h2 :if={@title} id={"#{@id}-title"}>{@title}</h2>
      <div class={["settings-card", !@rows && "settings-card-body"]}>
        {render_slot(@inner_block)}
      </div>
      <p :if={@description} class="settings-footnote">{@description}</p>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :page, :atom, required: true
  attr :title, :string, default: nil
  attr :description, :string, default: nil
  attr :icon, :string, default: nil
  slot :leading
  slot :value

  def settings_link(assigns) do
    destination = settings_page(assigns.page)

    link =
      case assigns.page do
        :household ->
          [navigate: destination.path]

        controller when controller in [:single_sign_on, :android_sessions] ->
          [href: destination.path]

        _ ->
          [patch: destination.path]
      end

    assigns = assign(assigns, link: link, label: assigns.title || destination.title)

    ~H"""
    <.link {@link} id={@id} class="settings-link" data-settings-page={@page}>
      <span :if={@icon} class="settings-link-icon" aria-hidden="true">
        <.icon name={@icon} class="size-5" />
      </span>
      {render_slot(@leading)}
      <span class="settings-link-copy">
        <span class="settings-label">{@label}</span>
        <span :if={@description} class="settings-description">{@description}</span>
      </span>
      <span :if={@value != []} class="settings-link-value">{render_slot(@value)}</span>
      <.icon name="hero-chevron-right" class="settings-link-chevron size-4" />
    </.link>
    """
  end

  attr :user, User, required: true

  def account_avatar(assigns) do
    ~H"""
    <span class="settings-avatar" aria-hidden="true">{User.initials(@user)}</span>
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
