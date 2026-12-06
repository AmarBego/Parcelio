defmodule ParcelioWeb.OIDCHTML do
  use ParcelioWeb, :html

  import ParcelioWeb.HouseholdAccessHTML, only: [access_panel: 1]
  import ParcelioWeb.SettingsComponents, only: [settings_shell: 1, settings_section: 1]

  embed_templates "oidc_html/*"
end
