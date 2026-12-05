const limit = 8
const cacheMs = 5 * 60 * 1000
const tierSize = 1000
const typoTier = 4
let cache

function terms(value) {
  const text = value.normalize("NFKD").toLowerCase().replace(/\p{M}/gu, "")
    .replace(/[^\p{L}\p{N}]+/gu, " ").trim()
  return { text, compact: text.replace(/ /g, ""), words: text.split(" ") }
}

export async function indexCarriers(rows) {
  const index = []
  let started = performance.now()
  for (const [id, name, aliases] of rows) {
    const seen = new Set()
    const keys = []
    for (const [position, value] of [name, id, ...aliases].entries()) {
      const key = terms(value)
      if (!key.text || seen.has(key.text)) continue
      seen.add(key.text)
      keys.push({ ...key, alias: position > 1 })
    }
    index.push({ id, name, keys })
    // Let slower phones paint and handle input while building the index.
    if (index.length % 64 === 0 && performance.now() - started >= 6) {
      await new Promise(resolve => setTimeout(resolve, 0))
      started = performance.now()
    }
  }
  return index
}

function freshCache(url) {
  return cache?.url === url && Date.now() < cache.until ? cache : null
}

export function cachedCarriers(url) {
  return freshCache(url)?.index
}

export function loadCarriers(url) {
  const fresh = freshCache(url)
  if (fresh) return fresh.request
  const entry = { url, until: Date.now() + cacheMs }
  entry.request = fetch(url, { mode: "same-origin", redirect: "error" }).then(response => {
    if (!response.ok) throw new Error("Carrier directory unavailable")
    return response.json()
  }).then(indexCarriers).then(index => {
    entry.index = index
    return index
  })
  cache = entry
  entry.request.catch(() => { if (cache === entry) cache = null })
  return entry.request
}

// One insertion, deletion, substitution or adjacent transposition. Stop at the
// first difference rather than allocating an edit-distance matrix per alias.
function oneEdit(a, b) {
  if (Math.abs(a.length - b.length) > 1) return false
  let i = 0
  while (i < a.length && i < b.length && a[i] === b[i]) i++
  if (a.length < b.length) return a.slice(i) === b.slice(i + 1)
  if (a.length > b.length) return a.slice(i + 1) === b.slice(i)
  return a.slice(i + 1) === b.slice(i + 1) ||
    (a[i] === b[i + 1] && a[i + 1] === b[i] && a.slice(i + 2) === b.slice(i + 2))
}

function abbreviation(letters, name) {
  if (name[0] !== letters[0] || name.length > letters.length * 2) return false
  let next = 0
  for (const char of name) {
    if (char !== letters[next]) continue
    next++
    if (next === letters.length) return true
  }
  return false
}

function match(key, query, rankLimit) {
  if (key.compact === query.compact) return 0
  if (key.compact.startsWith(query.compact)) return 1
  if (query.words.every(word => key.words.some(part => part.startsWith(word)))) return 2
  if (query.compact.length > 1 && key.compact.includes(query.compact)) return 3
  if (rankLimit < typoTier * tierSize || query.compact.length < 3) return Infinity
  if (oneEdit(query.compact, key.compact)) return typoTier
  const closeWords = query.words.every(word =>
    key.words.some(part => part.startsWith(word) || (word.length >= 3 && oneEdit(word, part))))
  if (closeWords) return typoTier
  if (rankLimit >= 5 * tierSize && abbreviation(query.compact, key.compact)) return 5
  return Infinity
}

export function findCarriers(index, value) {
  const query = terms(value.slice(0, 80))
  if (!query.text) return []
  const best = []
  for (const carrier of index) {
    const cutoff = best.length === limit ? best[limit - 1].rank : Infinity
    let rank = Infinity
    for (const key of carrier.keys) {
      const quality = match(key, query, Math.min(rank, cutoff))
      const distance = Math.min(99, Math.abs(key.compact.length - query.compact.length))
      rank = Math.min(rank, quality * tierSize + (key.alias ? 100 : 0) + distance)
      if (rank === 0) break
    }
    if (rank >= cutoff) continue
    const at = best.findIndex(hit => hit.rank > rank)
    best.splice(at === -1 ? best.length : at, 0, { carrier, rank })
    if (best.length > limit) best.pop()
  }
  return best.map(hit => hit.carrier)
}
