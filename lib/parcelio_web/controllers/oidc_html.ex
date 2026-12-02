defmodule ParcelioWeb.OIDCHTML do
  use ParcelioWeb, :html

  import ParcelioWeb.SettingsComponents, only: [settings_section: 1]

  embed_templates "oidc_html/*"
end
