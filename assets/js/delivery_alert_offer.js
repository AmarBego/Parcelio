import { activeParcelioWorker } from "./push_device"

export const DeliveryAlertOffer = {
  async mounted() {
    const el = this.el
    const dismissed = "parcelio:alert-offer:" + el.dataset.accountId
    const enable = el.querySelector("[data-alert-enable]")
    const dismiss = el.querySelector("[data-alert-dismiss]")
    const test = el.querySelector("[data-alert-test]")
    const message = el.querySelector("[data-alert-message]")
    if (!window.isSecureContext || !("Notification" in window) || Notification.permission === "denied") return
    try {
      if (localStorage.getItem(dismissed)) return
      const worker = await activeParcelioWorker()
      if (!worker || !el.isConnected) return
      const key = el.dataset.key
      const push = !!(key && worker.pushManager)
      let subscription
      if (!push) {
        enable.textContent = "Enable tab alerts"
        message.textContent = "Get delivery and problem alerts while this tab is open."
      }
      dismiss.onclick = () => { localStorage.setItem(dismissed, "later"); el.hidden = true }
      enable.onclick = async () => {
        enable.disabled = true
        try {
          if (push) {
            const bytes = Uint8Array.from(atob(key.replace(/-/g, "+").replace(/_/g, "/")), ch => ch.charCodeAt(0))
            subscription = await worker.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: bytes })
            const { ok } = await this.pushEvent("alerts:start", { subscription: subscription.toJSON() })
            if (!ok) throw new Error()
          } else {
            if (await Notification.requestPermission() !== "granted") throw new Error()
            await this.pushEvent("alerts:tab-start", {})
            localStorage.setItem("parcelio:browser-alerts:" + el.dataset.accountId, "on")
            window.dispatchEvent(new Event("parcelio:browser-alerts"))
          }
          enable.hidden = true
          test.hidden = false
          dismiss.textContent = "Done"
          test.focus()
          localStorage.setItem(dismissed, "enabled")
          message.textContent = push ? "Delivery alerts enabled." : "Delivery alerts enabled while this tab is open."
        } catch { message.textContent = "Couldn’t enable alerts. Check this site’s notification permissions." }
        finally { enable.disabled = false }
      }
      test.onclick = async () => {
        test.disabled = true
        try {
          if (push) {
            const { ok } = await this.pushEvent("alerts:test", { endpoint: subscription.endpoint })
            if (!ok) throw new Error()
          } else await worker.showNotification("Parcelio", { body: "Tab alerts work on this device.", tag: "parcelio-test" })
          message.textContent = "Test sent. Check this device’s notifications."
        } catch { message.textContent = "Couldn’t send the test." }
        finally { test.disabled = false }
      }
      el.hidden = false
    } catch { el.hidden = true }
  },
}
