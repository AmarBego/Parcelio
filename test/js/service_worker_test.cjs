const assert = require("node:assert/strict")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const { test } = require("node:test")
const vm = require("node:vm")

const origin = "https://parcelio.example.test"
const source = readFileSync(join(__dirname, "../../priv/static/sw.js"), "utf8")

function worker(fetch) {
  const handlers = new Map()
  vm.runInNewContext(source, {
    self: {
      location: { origin },
      addEventListener: (name, handler) => handlers.set(name, handler),
    },
    Response,
    URL,
    fetch,
  })

  return (url, method = "GET", mode = "navigate") => {
    let response
    handlers.get("fetch")({
      request: { url: new URL(url, origin).href, method, mode },
      respondWith: (value) => { response = value },
    })
    return response
  }
}

test("leaves Cloudflare consent and other edge routes to the browser", () => {
  const request = worker(() => assert.fail("Cloudflare's edge route was intercepted"))
  const consent = "/cdn-cgi/access/oauth/consent?oauth_session_nonce=fixture"

  assert.equal(request(consent), undefined)
  assert.equal(request(consent, "POST"), undefined)
  assert.equal(request("/cdn-cgi"), undefined)
  assert.equal(request("/cdn-cgi/challenge-platform/"), undefined)
})

test("leaves form submissions, cross-origin navigations and non-navigation requests alone", () => {
  const request = worker(() => assert.fail("This fetch should go straight to the network"))

  assert.equal(request("/mobile/authorize", "POST"), undefined)
  assert.equal(request("https://idp.example.test/login"), undefined)
  assert.equal(request("/api/v1/session", "GET", "same-origin"), undefined)
})

test("shows the offline screen only when a handled navigation cannot reach the network", async () => {
  const request = worker(() => Promise.reject(new TypeError("network unavailable")))
  const response = await request("/parcels/1")

  assert.equal(response.status, 503)
  assert.equal(response.headers.get("Cache-Control"), "no-store")
  assert.match(await response.text(), /Parcelio is offline/)
})

test("passes a real server response through without replacing it", async () => {
  const failure = new Response("Access denied", { status: 403 })
  const request = worker(() => Promise.resolve(failure))

  assert.equal(await request("/"), failure)
})
