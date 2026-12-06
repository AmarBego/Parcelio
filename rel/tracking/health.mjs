import { request } from "node:http"

const socket = process.env.PARCELIO_TRACKING_SOCKET || "/run/parcelio/tracking.sock"
const check = request({ socketPath: socket, path: "/health", timeout: 2_000 }, response => {
  response.resume()
  response.once("end", () => process.exit(response.statusCode === 200 ? 0 : 1))
})

check.once("timeout", () => check.destroy(new Error("health check timed out")))
check.once("error", () => process.exit(1))
check.end()
