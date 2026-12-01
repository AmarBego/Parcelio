defmodule ParcelioWeb.MobileDeviceHTML do
  use ParcelioWeb, :html

  import ParcelioWeb.HouseholdAccessHTML, only: [access_panel: 1]

  embed_templates "mobile_device_html/*"
end
