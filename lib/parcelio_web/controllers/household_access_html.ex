defmodule ParcelioWeb.HouseholdAccessHTML do
  use ParcelioWeb, :html

  embed_templates "household_access_html/*"

  attr :heading, :string, required: true
  slot :inner_block, required: true

  def access_panel(assigns) do
    ~H"""
    <section class="login-panel">
      <div class="login-art" aria-hidden="true">
        <div class="art-grid"></div>
        <div class="art-orbit art-orbit-lg"></div>
        <div class="art-orbit art-orbit-sm"></div>
        <div class="art-box"><.icon name="hero-cube" class="size-32" /></div>
      </div>
      <div class="login-content">
        <Layouts.brand />
        <h1>{@heading}</h1>
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end
end
