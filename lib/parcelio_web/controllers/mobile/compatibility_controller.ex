defmodule ParcelioWeb.Mobile.CompatibilityController do
  use ParcelioWeb, :controller

  @api_versions [1]
  @features %{
    android_push: 1,
    android_alert_polling: 1,
    shared_pickup: 1,
    parcel_lookup: 1,
    split_orders: 1,
    return_receipts: 1,
    household_follow_ups: 1
  }

  # These are Android versionCode values, not Parcelio server release numbers.
  # Leave unset unless a change specifically requires or benefits from a newer APK.
  @minimum_android_build nil
  @recommended_android_build nil

  def show(conn, _params) do
    json(conn, %{
      server_version: to_string(Application.spec(:parcelio, :vsn)),
      api_versions: @api_versions,
      features: @features,
      minimum_android_build: @minimum_android_build,
      recommended_android_build: @recommended_android_build
    })
  end
end
