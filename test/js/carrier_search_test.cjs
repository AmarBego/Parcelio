const assert = require("node:assert/strict")
const { test } = require("node:test")
const search = import("../../assets/js/carrier_search.mjs")

const rows = [
  ["swiss-post", "Swiss Post", ["La Poste Suisse", "Die Post"]],
  ["swiss-post-cargo", "Swiss Post Cargo", []],
  ["dhl", "DHL", ["Deutsche Post"]],
  ["royal-mail", "Royal Mail", []],
  ["fedex", "FedEx", []],
  ["ceska-posta", "Česká pošta", []],
  ["shanghai", "上海快递", []],
]

test("ranks exact carrier IDs, local aliases, accented names and word prefixes", async () => {
  const { indexCarriers, findCarriers } = await search
  const index = await indexCarriers(rows)
  for (const [query, first] of [
    ["D.H.L.", "dhl"], ["swiss-post", "swiss-post"], ["swisspost", "swiss-post"],
    ["die post", "swiss-post"], ["Deutsche", "dhl"], ["ceska posta", "ceska-posta"],
    ["mail roy", "royal-mail"], ["上海", "shanghai"],
  ]) {
    assert.equal(findCarriers(index, query)[0]?.id, first, query)
  }
})

test("common typos match and an empty search browses the full directory", async () => {
  const { indexCarriers, findCarriers } = await search
  const index = await indexCarriers(rows)
  for (const typo of ["swis post", "swsis post", "swisss post", "swiss posy"]) {
    assert.equal(findCarriers(index, typo)[0]?.id, "swiss-post", typo)
  }
  assert.equal(findCarriers(index, "fdx")[0]?.id, "fedex")
  assert.equal(findCarriers(index, "swpst")[0]?.id, "swiss-post")
  assert.equal(findCarriers(index, "  "), index)
  for (const query of ["!!!", "nowhere near a carrier"]) {
    assert.deepEqual(findCarriers(index, query), [])
  }
})

test("retains every matching carrier across pages and promotes an exact match late in the directory", async () => {
  const { indexCarriers, findCarriers } = await search
  const many = Array.from({ length: 4000 }, (_, i) => ["express-" + i, "Express " + i, ["Express delivery"]])
  many.push(["express", "Express", []])
  const matches = findCarriers(await indexCarriers(many), "express")
  assert.equal(matches.length, many.length)
  assert.equal(matches[0].id, "express")
  assert.deepEqual(new Set(matches.map(item => item.id)), new Set(many.map(([id]) => id)))
})

test("concurrent pickers share one download, retry a failure, and reuse the index", async t => {
  const { cachedCarriers, loadCarriers } = await search
  const clock = t.mock.method(Date, "now", () => 1000)
  const fetch = t.mock.method(globalThis, "fetch", async () => ({ ok: false }))
  const first = loadCarriers("/test-directory")
  assert.equal(loadCarriers("/test-directory"), first)
  await assert.rejects(first)
  fetch.mock.mockImplementation(async () => ({ ok: true, json: async () => rows }))
  const retried = await loadCarriers("/test-directory")
  assert.equal(await loadCarriers("/test-directory"), retried)
  assert.equal(cachedCarriers("/test-directory"), retried)
  assert.equal(fetch.mock.callCount(), 2)
  clock.mock.mockImplementation(() => 301001)
  assert.equal(cachedCarriers("/test-directory"), undefined)
  assert.notEqual(await loadCarriers("/test-directory"), retried)
  assert.equal(fetch.mock.callCount(), 3)
})

test("the picker browses unused carriers and pages through matches even when the query equals the selection", async t => {
  const { CarrierPicker } = await import("../../assets/js/carrier_picker.js")
  const { loadCarriers } = await search
  const rows = [["express", "Express", []], ...Array.from({ length: 17 }, (_, i) =>
    ["express-" + i, "Express " + i, []])]
  const fetch = t.mock.method(globalThis, "fetch", async () => ({ ok: true, json: async () => rows }))
  const url = "/picker-directory"
  await loadCarriers(url)

  const picker = {
    ...CarrierPicker,
    el: { dataset: { directory: url } },
    input: { value: "", setAttribute() {}, focus() {} },
    popup: {}, pages: {}, range: {}, status: {}, previous: {}, next: {},
    sequence: 0, id: "express", label: "Express",
    renderMatches(items) { this.items = items },
  }
  picker.search()
  assert.deepEqual(picker.items.map(item => item.id), ["", ...rows.slice(0, 8).map(row => row[0])])

  picker.input.value = picker.label
  picker.search()
  const ids = picker.items.map(item => item.id)
  for (let page = 1; page < Math.ceil(rows.length / 8); page++) {
    assert.equal(picker.next.disabled, false)
    picker.turnPage(1)
    assert.ok(picker.items.length <= 8)
    ids.push(...picker.items.map(item => item.id))
  }
  assert.equal(picker.next.disabled, true)
  assert.deepEqual(ids, rows.map(row => row[0]))
  assert.equal(fetch.mock.callCount(), 1)
})
