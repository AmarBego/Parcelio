import "phoenix_html"
import { Socket } from "phoenix"
import { LiveSocket } from "phoenix_live_view"
import topbar from "../vendor/topbar"
import { DeliveryAlertOffer } from "./delivery_alert_offer"
import { PushDevice, registerParcelioWorker } from "./push_device"
import { BrowserAlerts, BrowserAlertSettings } from "./browser_alerts"
import { AccentPicker } from "./accent_picker"
import { DeliveryCredential } from "./delivery_credential"
import { SettingsPage } from "./settings_page"
import { exchangeHouseholdLink, HouseholdControls } from "./household"
import { ShipmentInbox, ParcelRecord, ParcelDialog } from "./parcels"
import { CarrierPicker } from "./carrier_picker"

const csrfToken = document.querySelector("meta[name='csrf-token']").content
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: { DeliveryAlertOffer, PushDevice, BrowserAlerts, BrowserAlertSettings, AccentPicker, DeliveryCredential, SettingsPage, HouseholdControls, ShipmentInbox, ParcelRecord, ParcelDialog, CarrierPicker },
})

topbar.config({ shadowColor: "rgba(0, 0, 0, .3)" })
window.addEventListener("phx:page-loading-start", () => {
  const color = getComputedStyle(document.documentElement).getPropertyValue("--accent-highlight")
  topbar.config({ barColors: { 0: color } })
  topbar.show(300)
})
window.addEventListener("phx:page-loading-stop", () => topbar.hide())
liveSocket.connect()
exchangeHouseholdLink()
window.addEventListener("hashchange", exchangeHouseholdLink)

if (window.isSecureContext && "serviceWorker" in navigator) {
  registerParcelioWorker().catch(() => {})
}
