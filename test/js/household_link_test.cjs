const assert = require("node:assert/strict")
const { webcrypto } = require("node:crypto")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const { test } = require("node:test")
const vm = require("node:vm")

const source = readFileSync(join(__dirname, "../../assets/js/household.js"), "utf8")
const code = Buffer.alloc(32, 7).toString("base64url")

async function fixture(hash) {
  const algorithm = { name: "RSA-OAEP", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }
  const keys = await webcrypto.subtle.generateKey(algorithm, true, ["encrypt", "decrypt"])
  const spki = await webcrypto.subtle.exportKey("spki", keys.publicKey)
  const sealed = { value: "" }
  const form = {
    dataset: { publicKey: Buffer.from(spki).toString("base64") },
    elements: { namedItem(name) { assert.equal(name, "sealed_key"); return sealed } },
    requestSubmit() { this.submitted = true },
  }
  const entry = {}, input = { value: "" }, message = {}, replaced = []
  const elements = { "household-link-exchange": form, "household-link-message": message,
    "household-code-entry": entry, "household-code-input": input }
  const start = vm.runInNewContext(source.replace(/^export /gm, "") + "\nexchangeHouseholdLink", {
    document: { getElementById: id => elements[id], addEventListener() {} },
    location: { hash, pathname: "/access/invite" },
    history: { replaceState: (...args) => replaced.push(args) },
    crypto: webcrypto, TextEncoder, Uint8Array, atob, btoa,
  })
  async function openedCode() {
    const params = { name: "RSA-OAEP", label: new TextEncoder().encode("parcelio/household-link/v1") }
    const plaintext = await webcrypto.subtle.decrypt(params, keys.privateKey, Buffer.from(sealed.value, "base64"))
    return new TextDecoder().decode(plaintext)
  }
  return { start, form, entry, input, message, replaced, openedCode }
}

test("a shared address waits for a valid code and submits only the sealed value", async () => {
  const { start, form, entry, input, message, replaced, openedCode } = await fixture("")
  await start()
  assert.equal(form.submitted, undefined)
  const event = { preventDefault() {} }
  input.value = "incomplete"
  await entry.onsubmit(event)
  assert.equal(form.submitted, undefined)
  assert.match(message.textContent, /complete one-time code/)
  input.value = "  " + code + " "
  await entry.onsubmit(event)
  assert.equal(form.submitted, true)
  assert.equal(await openedCode(), code)
  assert.deepEqual(replaced, [])
})

test("a legacy link clears its fragment and submits the sealed code", async () => {
  const { start, form, replaced, openedCode } = await fixture("#" + code)
  await start()
  assert.deepEqual(replaced, [[null, "", "/access/invite"]])
  assert.equal(form.submitted, true)
  assert.equal(await openedCode(), code)
})
