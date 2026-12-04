function applicationServerKey(value) {
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/")
  return Uint8Array.from(atob(base64), (character) => character.charCodeAt(0))
}

let workerRegistration

export function registerParcelioWorker() {
  workerRegistration ??= navigator.serviceWorker.register("/sw.js").catch((error) => {
    workerRegistration = undefined
    throw error
  })
  return workerRegistration
}

export async function activeParcelioWorker() {
  const registration = await registerParcelioWorker()
  if (registration.active) return registration

  let timer
  try {
    return await Promise.race([
      navigator.serviceWorker.ready,
      new Promise((resolve) => { timer = setTimeout(() => resolve(null), 5000) }),
    ])
  } finally {
    clearTimeout(timer)
  }
}

function browserSupportsPush() {
  return window.isSecureContext && "serviceWorker" in navigator &&
    "Notification" in window
}

function onAppleMobile() {
  return /iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
}

function subscriptionError(error) {
  switch (error?.name) {
    case "AbortError":
    case "NetworkError":
    case "NotAllowedError":
      return navigator.brave?.isBrave
        ? "In Brave, open brave://settings/privacy, enable “Use Google services for push messaging,” and relaunch Brave. Or use another browser."
        : "The browser couldn’t connect to its push service. Try a regular browser window and check your network."
    case "InvalidAccessError":
      return "The server’s Web Push public key is invalid. Ask your administrator to check the VAPID configuration."
    case "InvalidStateError":
      return "Reload this page. If the server’s Web Push key changed, remove this browser from Devices with push alerts, then enable notifications again."
    default:
      return "The browser couldn’t create a push subscription. Reload this page and try again."
  }
}

export const PushDevice = {
  mounted() {
    this.button = this.el.querySelector("#register-device")
    this.activation = this.el.querySelector("#push-device-activation")
    this.state = this.el.querySelector("#push-device-state")
    this.detail = this.el.querySelector("#push-device-detail")
    this.testButton = this.el.querySelector("#test-this-browser")
    if (this.testButton) this.testButton.onclick = async () => {
      const subscription = await this.registration?.pushManager.getSubscription()
      if (!subscription) return
      this.testButton.disabled = true
      try {
        const { ok } = await this.pushEvent("alerts:test", { endpoint: subscription.endpoint })
        this.detail.textContent = ok ? "Test sent. Check notifications on this device." : "Couldn’t send the test. Try again."
      } finally { this.testButton.disabled = false }
    }
    this.check = 0
    this.enrolling = false

    this.activate = async () => {
      if (!this.registration || this.enrolling || !this.el.dataset.key) return
      this.check++
      this.enrolling = true
      this.button.disabled = true
      try {
        let subscription
        try {
          // Subscribe directly from the click. Waiting on the worker or a separate permission
          // prompt here can lose the user gesture required by the browser.
          subscription = await this.registration.pushManager.subscribe({
            userVisibleOnly: true,
            applicationServerKey: applicationServerKey(this.el.dataset.key),
          })
        } catch (error) {
          this.showPermission(Notification.permission, false, subscriptionError(error))
          return
        }

        if (!this.el.isConnected) return
        const label = this.el.querySelector("#push-device-name").value
        const { registered } = await this.pushEvent("register-device", { ...subscription.toJSON(), label })
        this.showPermission(Notification.permission, registered,
          "The browser subscribed, but the server didn’t register this device. Check the message above.")
      } catch {
        this.showPermission(Notification.permission, false,
          "The browser subscribed, but Parcelio couldn’t save the registration. Reconnect and try again.")
      } finally {
        this.enrolling = false
        this.button.disabled = false
      }
    }
    this.button.addEventListener("click", this.activate)
    this.refresh = () => this.checkSubscription()
    window.addEventListener("focus", this.refresh)
    this.handleEvent("device-removed", async () => {
      try {
        const local = await this.registration?.pushManager.getSubscription()
        await local?.unsubscribe()
      } catch {}
      this.showPermission(Notification.permission, false)
    })
    this.checkSubscription()
  },

  async checkSubscription() {
    if (this.enrolling) return
    const check = ++this.check
    const current = () => this.el.isConnected && this.check === check
    if (!browserSupportsPush()) {
      const detail = onAppleMobile()
        ? "On iPhone or iPad, add Parcelio to the Home Screen and open the installed app."
        : "Use a browser with Web Push support and open Parcelio over HTTPS."
      this.showState("This browser cannot receive push notifications here.", detail)
      return
    }

    let registration
    try {
      registration = await activeParcelioWorker()
    } catch {}
    if (!current()) return

    if (!registration) {
      this.registration = null
      this.showState("Parcelio couldn’t start browser notifications.", "Reload the page and try again.")
      return
    }
    if (!registration.pushManager) {
      this.registration = null
      this.showState("This browser cannot receive push notifications here.",
        onAppleMobile() ? "Open Parcelio from your Home Screen." : "Use a browser with Web Push support.")
      return
    }
    this.registration = registration

    try {
      const subscription = await registration.pushManager.getSubscription()
      if (!current()) return
      const { registered } = await this.pushEvent("identify-device", { endpoint: subscription?.endpoint ?? null })
      if (current()) this.showPermission(Notification.permission, registered)
    } catch {
      if (current()) this.showPermission(Notification.permission, false)
    }
  },

  showPermission(permission, registered, detail) {
    if (this.testButton) this.testButton.hidden = !(registered && permission === "granted")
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
      this.showState("Browser permission hasn’t been granted", detail || "Your browser will ask for permission when you enable notifications.", true)
    }
  },

  showState(state, detail, canEnable = false) {
    this.state.textContent = state
    this.detail.textContent = detail
    this.activation.hidden = !(canEnable && this.el.dataset.key && this.registration)
  },

  reconnected() {
    this.checkSubscription()
  },

  destroyed() {
    this.button.removeEventListener("click", this.activate)
    window.removeEventListener("focus", this.refresh)
  },
}
