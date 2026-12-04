const assert = require("node:assert/strict")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const { test } = require("node:test")
const vm = require("node:vm")

const source = readFileSync(join(__dirname, "../../assets/js/browser_alerts.js"), "utf8")
  .replace(/^import .*$/m, "")
  .replace(/^export /gm, "")

function fixture(permission = "granted") {
  const localStorage = new Map()
  const window = new EventTarget()
  window.isSecureContext = true
  const notification = {
    permission,
    async requestPermission() { return this.permission },
  }
  window.Notification = notification
  const shown = []
  const worker = { showNotification: async (title, options) => shown.push({ title, ...options }) }
  const elements = {
    "#toggle-browser-alerts": new EventTarget(),
    "#browser-alert-status": {},
  }
  const requests = []
  const handlers = new Map()
  const { BrowserAlerts, BrowserAlertSettings } = vm.runInNewContext(
    source + "\n;({ BrowserAlerts, BrowserAlertSettings })",
    {
      window,
      navigator: { serviceWorker: {} },
      Notification: notification,
      activeParcelioWorker: async () => worker,
      Event,
      localStorage: {
        getItem: (key) => localStorage.get(key),
        setItem: (key, value) => localStorage.set(key, value),
        removeItem: (key) => localStorage.delete(key),
      },
    },
  )
  const marker = { dataset: { accountId: "123" }, isConnected: true }
  const alerts = Object.assign(BrowserAlerts, {
    el: marker,
    pushEvent: async (event, data) => requests.push({ event, enabled: data.enabled }),
    handleEvent: (name, handler) => handlers.set(name, handler),
  })
  const settings = Object.assign(BrowserAlertSettings, {
    el: { ...marker, querySelector: (id) => elements[id] },
    pushEvent: async (event) => requests.push({ event }),
  })
  alerts.mounted()
  settings.mounted()
  return { alerts, settings, requests, shown, handlers, notification, localStorage }
}

const update = { alerts: [{ id: 7, parcel_id: 42, title: "Hiking boots", body: "Delivered · Swiss Post" }] }

test("tab alerts are opt-in and display an OS notification without the Push API", async () => {
  const { settings, requests, shown, handlers } = fixture()
  const deliver = handlers.get("browser-alerts")
  await deliver(update)
  assert.deepEqual(shown, [])
  assert.deepEqual(requests, [])

  await settings.toggle()
  assert.deepEqual(requests, [{ event: "alerts:tab-start" }, { event: "browser-alerts:listen", enabled: true }])
  await deliver(update)
  assert.equal(shown[0].title, "Hiking boots")
  assert.equal(shown[0].body, "Delivered · Swiss Post")
  assert.equal(shown[0].tag, "parcelio-7")
  assert.equal(shown[0].renotify, false)
  assert.equal(shown[0].data.url, "/parcels/42")

  await settings.toggle()
  assert.deepEqual(requests.at(-1), { event: "browser-alerts:listen", enabled: false })
  await deliver(update)
  assert.equal(shown.length, 1)
})

test("denied or revoked browser permission stops alert delivery", async () => {
  const { settings, notification, requests, shown, handlers, localStorage } = fixture("denied")
  await settings.toggle()
  assert.equal(localStorage.size, 0)
  assert.deepEqual(requests, [])

  notification.permission = "granted"
  await settings.toggle()
  notification.permission = "denied"
  await handlers.get("browser-alerts")(update)
  assert.equal(shown.length, 0)
})

test("receiving tabs rejoin after a disconnect and stop on sign-out", async () => {
  const { alerts, settings, requests, shown, handlers } = fixture()
  await settings.toggle()
  alerts.reconnected()
  assert.equal(requests.filter(({ enabled }) => enabled).length, 2)

  alerts.el.isConnected = false
  alerts.destroyed()
  await handlers.get("browser-alerts")(update)
  assert.equal(shown.length, 0)
})

test("a private reception reminder opens the overview and respects the tab opt-in", async () => {
  const { settings, handlers, shown } = fixture()
  const reminder = { body: "A parcel for Alex needs someone to receive it.", tag: "parcelio-reminder-7" }
  await handlers.get("household-reminder")(reminder)
  assert.equal(shown.length, 0)
  await settings.toggle()
  await handlers.get("household-reminder")(reminder)
  assert.equal(shown[0].data.url, "/")
  assert.equal(shown[0].body, reminder.body)
})
