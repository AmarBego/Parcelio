function applicationServerKey(value) {
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/")
  return Uint8Array.from(atob(base64), (character) => character.charCodeAt(0))
}

function browserSupportsPush() {
  return window.isSecureContext && "serviceWorker" in navigator &&
    "PushManager" in window && "Notification" in window
}

function onAppleMobile() {
  return /iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
}

export const PushDevice = {
  mounted() {
    this.button = this.el.querySelector("#register-device")
    this.activation = this.el.querySelector("#push-device-activation")
    this.state = this.el.querySelector("#push-device-state")
    this.detail = this.el.querySelector("#push-device-detail")

    this.activate = async () => {
      this.button.disabled = true
      try {
        const permission = Notification.permission === "granted"
          ? "granted"
          : await Notification.requestPermission()
        if (permission !== "granted") {
          this.showPermission(permission, false)
          return
        }

        const registration = await navigator.serviceWorker.getRegistration("/")
        if (!registration?.active) {
          this.showPermission(permission, false, "Parcelio is still getting ready. Try again in a moment.")
          return
        }
        const subscription =
          (await registration.pushManager.getSubscription()) ||
          (await registration.pushManager.subscribe({
            userVisibleOnly: true,
            applicationServerKey: applicationServerKey(this.el.dataset.key),
          }))
        const label = this.el.querySelector("#push-device-name").value
        const { registered } = await this.pushEvent("register-device", { ...subscription.toJSON(), label })
        this.showPermission(permission, registered)
      } catch {
        this.showPermission(Notification.permission, false, "The browser couldn’t enable push notifications. Try again.")
      } finally {
        this.button.disabled = false
      }
    }
    this.button.addEventListener("click", this.activate)
    this.refresh = () => this.checkSubscription()
    window.addEventListener("focus", this.refresh)
    this.handleEvent("device-removed", async () => {
      try {
        const registration = await navigator.serviceWorker.getRegistration("/")
        const local = await registration?.pushManager.getSubscription()
        await local?.unsubscribe()
      } catch {}
      this.showPermission(Notification.permission, false)
    })
    this.checkSubscription()
  },

  async checkSubscription() {
    if (!browserSupportsPush()) {
      const detail = onAppleMobile()
        ? "On iPhone or iPad, add Parcelio to the Home Screen and open the installed app."
        : "Use a browser with Web Push support and open Parcelio over HTTPS."
      this.showState("This browser cannot receive push notifications here.", detail)
      return
    }

    try {
      const registration = await navigator.serviceWorker.getRegistration("/")
      const subscription = await registration?.pushManager.getSubscription()
      if (!this.el.isConnected) return

      const { registered } = await this.pushEvent("identify-device", { endpoint: subscription?.endpoint ?? null })
      this.showPermission(Notification.permission, registered)
    } catch {
      this.showPermission(Notification.permission, false)
    }
  },

  showPermission(permission, registered, detail) {
    if (permission === "denied") {
      this.showState("Notifications are blocked by your browser.",
        "Open this site’s permissions from the address bar and allow notifications. In the installed iPhone or iPad app, check Settings → Notifications.")
    } else if (registered && permission === "granted" && this.el.dataset.key) {
      this.showState("Notifications enabled", "This browser has permission and is registered to your account.")
    } else if (registered && permission === "granted") {
      this.showState("This device is registered", "Browser permission is granted. Delivery requires Web Push on the server.")
    } else if (permission === "granted") {
      this.showState("Browser permission granted", detail || "Register this device to start receiving updates.", true)
    } else {
      this.showState("Browser permission hasn’t been requested", "Your browser will ask for permission when you enable notifications.", true)
    }
  },

  showState(state, detail, canEnable = false) {
    this.state.textContent = state
    this.detail.textContent = detail
    this.activation.hidden = !(canEnable && this.el.dataset.key)
  },

  reconnected() {
    this.checkSubscription()
  },

  destroyed() {
    this.button.removeEventListener("click", this.activate)
    window.removeEventListener("focus", this.refresh)
  },
}
