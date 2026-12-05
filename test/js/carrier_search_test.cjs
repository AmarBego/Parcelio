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

test("common typos match without inventing results for unrelated or empty input", async () => {
  const { indexCarriers, findCarriers } = await search
  const index = await indexCarriers(rows)
  for (const typo of ["swis post", "swsis post", "swisss post", "swiss posy"]) {
    assert.equal(findCarriers(index, typo)[0]?.id, "swiss-post", typo)
  }
  assert.equal(findCarriers(index, "fdx")[0]?.id, "fedex")
  assert.equal(findCarriers(index, "swpst")[0]?.id, "swiss-post")
  for (const query of ["  ", "!!!", "nowhere near a carrier"]) {
    assert.deepEqual(findCarriers(index, query), [])
  }
})

test("keeps at most eight results and promotes an exact match late in a large directory", async () => {
  const { indexCarriers, findCarriers } = await search
  const many = Array.from({ length: 4000 }, (_, i) => ["express-" + i, "Express " + i, ["Express delivery"]])
  many.push(["express", "Express", []])
  const matches = findCarriers(await indexCarriers(many), "express")
  assert.equal(matches.length, 8)
  assert.equal(matches[0].id, "express")
  assert.equal(new Set(matches.map(item => item.id)).size, 8)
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
