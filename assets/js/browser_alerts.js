import { activeParcelioWorker } from "./push_device"

const changed = "parcelio:browser-alerts"
const keyFor = (element) => `parcelio:browser-alerts:${element.dataset.accountId}`

function supported() {
  return window.isSecureContext && "Notification" in window && "serviceWorker" in navigator
}

function optedIn(element) {
  try {
    return localStorage.getItem(keyFor(element)) === "on"
  } catch {
    return false
  }
}

function enabled(element) {
  return supported() && Notification.permission === "granted" && optedIn(element)
}

function observe(refresh) {
  window.addEventListener(changed, refresh)
  window.addEventListener("storage", refresh)
  window.addEventListener("focus", refresh)
  return () => {
    window.removeEventListener(changed, refresh)
    window.removeEventListener("storage", refresh)
    window.removeEventListener("focus", refresh)
  }
}

export const BrowserAlerts = {
  mounted() {
    this.listening = false
    this.refresh = () => {
      const desired = enabled(this.el)
      if (this.listening === desired) return
      this.listening = desired
      this.pushEvent("browser-alerts:listen", { enabled: desired }).catch(() => {
        if (this.listening === desired) this.listening = undefined
      })
    }

    this.stopObserving = observe(this.refresh)
    this.handleEvent("household-reminder", async alert => {
      if (!enabled(this.el)) return
      const worker = await activeParcelioWorker()
      if (worker && this.el.isConnected && enabled(this.el)) await worker.showNotification("Parcelio", {
        body: alert.body, tag: alert.tag, data: { url: "/" },
      })
    })
    this.handleEvent("browser-alerts", async ({ alerts }) => {
      if (!enabled(this.el)) return
      try {
        const registration = await activeParcelioWorker()
        if (!registration || !this.el.isConnected || !enabled(this.el)) return
        await Promise.all(alerts.map((alert) => registration.showNotification(alert.title, {
          body: alert.body,
          icon: "/images/parcelio-192.png",
          // The same tag replaces copies from other tabs or Web Push without alerting again.
          tag: `parcelio-${alert.id}`,
          renotify: false,
          data: { url: `/parcels/${alert.parcel_id}` },
        })))
      } catch {
        // Browsers can suspend this tab or revoke permission between receipt and display.
      }
    })
    this.refresh()
  },

  reconnected() {
    this.listening = undefined
    this.refresh()
  },

  destroyed() {
    this.stopObserving()
  },
}

export const BrowserAlertSettings = {
  mounted() {
    this.button = this.el.querySelector("#toggle-browser-alerts")
    this.status = this.el.querySelector("#browser-alert-status")
    this.refresh = () => {
      const saved = optedIn(this.el)
      const available = supported()
      this.button.hidden = !saved && (!available || Notification.permission === "denied")
      this.button.textContent = saved ? "Turn off tab alerts" : "Enable tab alerts"
      this.status.textContent = !available
        ? "Open Parcelio over HTTPS in a browser that supports notifications."
        : Notification.permission === "denied"
          ? "Allow notifications in this site’s browser permissions, then try again."
          : saved ? "On while Parcelio is open in this browser." : "Receive alerts while Parcelio is open."
    }

    this.toggle = async () => {
      this.button.disabled = true
      try {
        if (optedIn(this.el)) {
          localStorage.removeItem(keyFor(this.el))
        } else {
          if (Notification.permission !== "granted" && await Notification.requestPermission() !== "granted") {
            this.refresh()
            return
          }
          if (!await activeParcelioWorker()) throw new Error("Notifications unavailable")
          if (!this.el.isConnected) return
          await this.pushEvent("alerts:tab-start", {})
          localStorage.setItem(keyFor(this.el), "on")
        }
        window.dispatchEvent(new Event(changed))
      } catch {
        this.status.textContent = "Couldn’t change tab alerts. Reload this page and try again."
      } finally {
        this.button.disabled = false
      }
    }
    this.button.addEventListener("click", this.toggle)
    this.stopObserving = observe(this.refresh)
    this.refresh()
  },

  destroyed() {
    this.button.removeEventListener("click", this.toggle)
    this.stopObserving()
  },
}
