defmodule ParcelioWeb.UserLive.Welcome do
  use ParcelioWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section id="household-onboarding" class="settings-panel household-welcome">
        <h1>Welcome to your Parcelio.</h1>
        <p>
          Everything is ready. Add your first parcel, invite someone from your household, or explore your preferences.
        </p>
        <div class="household-actions">
          <.link navigate={~p"/parcels/new"} class="button button-primary">Add your first parcel</.link>
          <.link
            :if={@current_scope.user.role == :administrator}
            navigate={~p"/settings/household"}
            class="button"
          >Invite a household member</.link>
          <.link navigate={~p"/settings"} class="button">Explore settings</.link>
        </div>
        <.link navigate={~p"/"}>Skip to overview</.link>
      </section>
    </Layouts.app>
    """
  end
end
