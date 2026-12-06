import { chmod, rm } from "node:fs/promises"
import { createTracker } from "/app/dist/facade/index.js"
import { createTrackingServer } from "/app/dist/server/index.js"

const env = process.env
const socket = env.PARCELIO_TRACKING_SOCKET || "/run/parcelio/tracking.sock"
const count = name => {
  if (env[name] === undefined || env[name] === "") return undefined
  const value = Number(env[name])
  if (!Number.isInteger(value) || value < 1) throw new TypeError(`Invalid ${name}`)
  return value
}

const providers = (env.SCRAPER_PROVIDERS || "")
  .split(",")
  .map(value => value.trim())
  .filter(Boolean)

const trackerOptions = {
  providers,
  chromiumPath: env.TRACKING_CHROMIUM_PATH,
  userAgent: env.SCRAPER_USER_AGENT?.trim() || undefined,
  env,
}

const tracker = createTracker(trackerOptions)
const server = createTrackingServer({
  ...trackerOptions,
  tracker,
  token: env.SCRAPER_TOKEN,
  rateLimit: count("SCRAPER_RATE_LIMIT"),
  maxConcurrent: count("SCRAPER_MAX_CONCURRENT"),
  cacheMs: count("SCRAPER_CACHE_MS"),
  failureCacheMs: count("SCRAPER_FAILURE_CACHE_MS"),
  log: record => console.error(JSON.stringify(record)),
})

await rm(socket, { force: true })
await new Promise((resolve, reject) => {
  server.once("error", reject)
  server.listen(socket, resolve)
})
await chmod(socket, 0o666)
console.error(`Parcelio tracking engine listening on ${socket}`)

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.once(signal, () => server.close(() => rm(socket, { force: true })))
}
