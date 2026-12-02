/* Private pages stay on the network. Only the offline response is local. */
self.addEventListener("install", () => self.skipWaiting())
self.addEventListener("activate", (event) =>
  event.waitUntil(self.clients.claim()),
)

self.addEventListener("fetch", (event) => {
  const { request } = event
  if (request.mode !== "navigate" || request.method !== "GET") return
  const url = new URL(request.url)
  // Cloudflare owns this namespace, including consent pages that may hand off to Android.
  if (
    url.origin !== self.location.origin ||
    url.pathname === "/cdn-cgi" ||
    url.pathname.startsWith("/cdn-cgi/")
  ) return

  event.respondWith(
    fetch(request).catch(
      () =>
        new Response(
          `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="color-scheme" content="dark"><meta name="theme-color" content="#1c1d1f">
      <title>Parcelio is offline</title><body style="font:1rem system-ui;background:#1c1d1f;color:oklch(97% 0.003 90);padding:8vw">
      <h1>Parcelio is offline</h1><p>Reconnect to view your shipments.</p><a href="/" style="color:#6bb5ff">Try again</a></body></html>`,
          {
            status: 503,
            headers: {
              "Content-Type": "text/html; charset=utf-8",
              "Cache-Control": "no-store",
            },
          },
        ),
    ),
  )
})

self.addEventListener("push", (event) => {
  let update = {}
  try {
    update = event.data?.json() || {}
  } catch {}
  event.waitUntil(
    self.registration.showNotification(update.title || "Parcelio", {
      body: update.body || "A shipment has new tracking updates.",
      tag: update.tag || "parcelio",
      icon: "/images/parcelio-192.png",
      data: { url: update.url },
    }),
  )
})

self.addEventListener("notificationclick", (event) => {
  event.notification.close()
  const path = event.notification.data?.url
  const url = new URL(
    /^\/parcels\/\d+$/.test(path) ? path : "/",
    self.location.origin,
  ).href
  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({
        type: "window",
        includeUncontrolled: true,
      })
      const existing = windows.find((client) => client.url === url)
      return existing ? existing.focus() : self.clients.openWindow(url)
    })(),
  )
})
