const assert = require("node:assert/strict")
const { webcrypto } = require("node:crypto")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const { test } = require("node:test")
const vm = require("node:vm")

const source = readFileSync(join(__dirname, "../../assets/js/household.js"), "utf8")
const secret = Buffer.from(Array.from({ length: 32 }, (_, i) => 255 - i))
const code = secret.toString("base64url")
const first = secret.subarray(0, 16).toString("hex")
const last = secret.subarray(16).toString("hex")
const path = "/household/link/invitation"

async function fixture(suffix, kind = "invitation") {
  const algorithm = { name: "RSA-OAEP", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }
  const keys = await webcrypto.subtle.generateKey(algorithm, true, ["encrypt", "decrypt"])
  const spki = await webcrypto.subtle.exportKey("spki", keys.publicKey)
  const sealed = { value: "" }
  const form = {
    dataset: { publicKey: Buffer.from(spki).toString("base64"), kind },
    elements: { namedItem(name) { assert.equal(name, "sealed_key"); return sealed } },
    submit() { this.submitted = true },
  }
  const entry = { hidden: false }, input = { value: "" }, message = {}, replaced = []
  const elements = { "household-link-exchange": form, "household-link-message": message,
    "household-code-entry": entry, "household-code-input": input }
  const start = vm.runInNewContext(source.replace(/^export /gm, "") + "\nexchangeHouseholdLink", {
    document: { getElementById: id => elements[id], addEventListener() {} },
    location: new URL("/household/link/" + kind + suffix, "https://parcelio.example"),
    history: { replaceState: (...args) => replaced.push(args) },
    crypto: webcrypto, TextEncoder, Uint8Array, URL, atob, btoa,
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
  assert.match(message.textContent, /backup code/)
  input.value = "  " + code + " "
  await entry.onsubmit(event)
  assert.equal(form.submitted, true)
  assert.equal(await openedCode(), code)
  assert.deepEqual(replaced, [])
})

test("a legacy link clears its fragment and submits the sealed code", async () => {
  const { start, form, replaced, openedCode } = await fixture("#" + code)
  await start()
  assert.deepEqual(replaced, [[null, "", path]])
  assert.equal(form.submitted, true)
  assert.equal(await openedCode(), code)
})

test("a complete invitation opens automatically and scrubs both parts before posting", async () => {
  const { start, form, entry, replaced, openedCode } = await fixture("?code_part=" + first + "#" + last)
  form.submit = function () {
    assert.deepEqual(replaced, [[null, "", path]])
    this.submitted = true
  }
  await start()
  assert.equal(entry.hidden, true)
  assert.equal(form.submitted, true)
  assert.equal(await openedCode(), code)
})

test("a stripped or malformed invitation offers manual entry without submitting a partial code", async () => {
  for (const suffix of ["?code_part=" + first, "#" + last, "?code_part=oops#" + last, "?code_part=" + first + "#cut"]) {
    const { start, form, entry, input, message, replaced, openedCode } = await fixture(suffix)
    await start()
    assert.equal(form.submitted, undefined)
    assert.equal(entry.hidden, false)
    assert.deepEqual(replaced, [[null, "", path]])
    assert.match(message.textContent, /backup code/i)
    input.value = code
    await entry.onsubmit({ preventDefault() {} })
    assert.equal(await openedCode(), code)
  }
})

test("the backup field accepts a pasted original link only for this server's invitation route", async () => {
  const { start, form, entry, input, replaced, openedCode } = await fixture("")
  await start()
  const parts = "?code_part=" + first + "#" + last
  for (const address of ["https://elsewhere.example" + path, "https://parcelio.example/household/link/recovery"]) {
    input.value = address + parts
    await entry.onsubmit({ preventDefault() {} })
    assert.equal(form.submitted, undefined)
  }
  input.value = "https://parcelio.example" + path + parts
  await entry.onsubmit({ preventDefault() {} })
  assert.equal(form.submitted, true)
  assert.equal(await openedCode(), code)
  assert.deepEqual(replaced, [])
})

test("the split invitation format works only on the invitation route", async () => {
  const { start, form, entry } = await fixture("?code_part=" + first + "#" + last, "recovery")
  await start()
  assert.equal(form.submitted, undefined)
  assert.equal(entry.hidden, false)
})

test("a browser encryption failure brings back the code field", async () => {
  const { start, form, entry, message } = await fixture("?code_part=" + first + "#" + last)
  form.dataset.publicKey = ""
  await start()
  assert.equal(form.submitted, undefined)
  assert.equal(entry.hidden, false)
  assert.match(message.textContent, /HTTPS/)
})

async function shareInvitation(navigator) {
  const link = { value: "https://parcelio.example" + path + "?code_part=" + first + "#" + last,
    focus() {}, select() { this.selected = true } }
  const feedback = {}
  const elements = { "household-link-value": link, "household-copy-feedback": feedback }
  let click
  vm.runInNewContext(source.replace(/^export /gm, ""), {
    document: {
      getElementById: id => elements[id],
      addEventListener: (type, handler) => { if (type === "click") click = handler },
    },
    navigator,
  })
  await click({ target: { closest: selector => selector === "#share-household-invitation" } })
  return { link, feedback }
}

test("native sharing sends exactly one URL", async () => {
  let payload
  const { link } = await shareInvitation({ share: async data => { payload = data } })
  assert.deepEqual(Object.keys(payload), ["url"])
  assert.equal(payload.url, link.value)
})

test("copying after a failed share uses the same URL and cancelling leaves the clipboard alone", async () => {
  const copied = []
  const clipboard = { writeText: async value => { copied.push(value) } }
  const { link } = await shareInvitation({ share: async () => { throw Error() }, clipboard })
  await shareInvitation({ clipboard })
  await shareInvitation({ share: async () => { throw Object.assign(Error(), { name: "AbortError" }) }, clipboard })
  assert.deepEqual(copied, [link.value, link.value])
})

test("a browser without sharing or clipboard access selects the whole link", async () => {
  const { link, feedback } = await shareInvitation({})
  assert.equal(link.selected, true)
  assert.match(feedback.textContent, /selected invitation link/)
})
