defmodule ParcelioWeb.UserLive.Welcome do
  use ParcelioWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section id="household-onboarding" class="settings-layout household-welcome">
        <header class="settings-heading">
          <h1>Welcome to Parcelio.</h1>
        </header>
        <div class="settings-surface">
          <div class="settings-card settings-card-body">
            <p>Start with a tracking number, or save an order while you wait for it to ship.</p>
            <.link id="welcome-add-parcel" navigate={~p"/parcels/new"} class="button button-primary">
              <.icon name="hero-plus" class="size-4" /> Add your first parcel
            </.link>
          </div>
          <div class="settings-card">
            <.link
              :if={@current_scope.user.role == :administrator}
              id="welcome-household"
              navigate={~p"/settings/household"}
              class="settings-link"
            >
              <span class="settings-link-icon"><.icon name="hero-user-plus" class="size-5" /></span>
              <span class="settings-link-copy settings-label">Invite a household member</span>
              <.icon name="hero-chevron-right" class="size-4 settings-link-chevron" />
            </.link>
            <.link navigate={~p"/settings"} class="settings-link">
              <span class="settings-link-icon"><.icon name="hero-cog-6-tooth" class="size-5" /></span>
              <span class="settings-link-copy settings-label">Explore settings</span>
              <.icon name="hero-chevron-right" class="size-4 settings-link-chevron" />
            </.link>
          </div>
        </div>
        <.link id="welcome-overview" navigate={~p"/"} class="text-action">Go to overview
        <.icon name="hero-arrow-right" class="size-4" /></.link>
      </section>
    </Layouts.app>
    """
  end
end
