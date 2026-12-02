const assert = require("node:assert/strict")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const { test } = require("node:test")
const vm = require("node:vm")

const source = readFileSync(join(__dirname, "../../assets/js/push_device.js"), "utf8")

function fixture({ brave = false, subscribe, register, ready, pushEvent } = {}) {
  const elements = {
    "#register-device": { addEventListener() {}, removeEventListener() {} },
    "#push-device-activation": { hidden: true },
    "#push-device-state": {},
    "#push-device-detail": {},
    "#push-device-name": { value: "Fixture browser" },
  }
  const requests = []
  const registration = {
    active: {},
    pushManager: {
      getSubscription: async () => null,
      subscribe: subscribe ?? (async () => ({
        toJSON: () => ({ endpoint: "https://push.example.test/subscription", keys: { p256dh: "key", auth: "auth" } }),
      })),
    },
  }
  const notification = { permission: "granted" }
  const window = { isSecureContext: true, Notification: notification, addEventListener() {}, removeEventListener() {} }
  const context = {
    Notification: notification,
    navigator: {
      brave: brave ? { isBrave() {} } : undefined,
      serviceWorker: { register: register ?? (async () => registration), ready: ready ?? Promise.resolve(registration) },
    },
    window,
    atob,
    setTimeout,
    clearTimeout,
  }
  const hook = vm.runInNewContext(source.replace(/^export /gm, "") + "\nPushDevice", context)
  const check = hook.checkSubscription
  hook.checkSubscription = function() {
    return this.checked = check.call(this)
  }
  hook.el = { querySelector: (id) => elements[id], isConnected: true, dataset: { key: "BA" } }
  hook.handleEvent = () => {}
  hook.pushEvent = async (event, payload) => {
    requests.push({ event, payload })
    return pushEvent ? pushEvent(event) : { registered: event === "register-device" }
  }
  hook.mounted()
  return { hook, elements, requests }
}

test("waits for an active worker before offering enrollment and subscribes during the click", async () => {
  let activateWorker
  let inClick = false
  const ready = new Promise((resolve) => { activateWorker = resolve })
  const { hook, elements, requests } = fixture({ register: async () => ({ active: null }), ready })
  await Promise.resolve()
  assert.equal(elements["#push-device-activation"].hidden, true)
  activateWorker({
    active: {},
    pushManager: {
      getSubscription: async () => null,
      subscribe: async (options) => {
        assert.equal(inClick, true, "subscribe must not wait for a permission prompt or service worker lookup")
        assert.equal(options.userVisibleOnly, true)
        assert.deepEqual([...options.applicationServerKey], [4])
        return { toJSON: () => ({ endpoint: "https://push.example.test/subscription", keys: {} }) }
      },
    },
  })
  await hook.checked
  assert.equal(elements["#push-device-activation"].hidden, false)

  inClick = true
  const activation = hook.activate()
  inClick = false
  await activation

  assert.equal(requests.at(-1).event, "register-device")
  assert.equal(requests.at(-1).payload.label, "Fixture browser")
  assert.equal(elements["#push-device-state"].textContent, "Notifications enabled")
  assert.equal(elements["#push-device-activation"].hidden, true)
})

test("browser permission does not hide Brave push-service failures", async () => {
  const { hook, elements, requests } = fixture({
    brave: true,
    subscribe: async () => { throw new DOMException("Provider failed", "AbortError") },
  })
  await hook.checked
  await hook.activate()
  assert.equal(elements["#push-device-state"].textContent, "Browser permission granted")
  assert.match(elements["#push-device-detail"].textContent, /Use Google services for push messaging/)
  assert.equal(elements["#push-device-activation"].hidden, false)
  assert.ok(requests.every(({ event }) => event !== "register-device"))
})

test("reports Parcelio registration rejection separately from push-service failure", async () => {
  const { hook, elements } = fixture({ pushEvent: async () => ({ registered: false }) })
  await hook.checked
  await hook.activate()
  assert.match(elements["#push-device-detail"].textContent, /server didn’t register/)
})

test("reports a worker that cannot start and recovers after retry", async () => {
  let attempts = 0
  const { hook, elements } = fixture({
    register: async () => {
      if (++attempts === 1) throw new Error("Worker unavailable")
      return { active: {}, pushManager: { getSubscription: async () => null } }
    },
  })
  await hook.checked
  assert.match(elements["#push-device-state"].textContent, /couldn’t start/)
  assert.equal(elements["#push-device-activation"].hidden, true)
  await hook.checkSubscription()
  assert.equal(elements["#push-device-activation"].hidden, false)
})
