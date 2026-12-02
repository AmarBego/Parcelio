defmodule ParcelioWeb.MobileDeviceHTML do
  use ParcelioWeb, :html

  import ParcelioWeb.HouseholdAccessHTML, only: [access_panel: 1]

  import ParcelioWeb.SettingsComponents, only: [settings_shell: 1]

  embed_templates "mobile_device_html/*"
end
