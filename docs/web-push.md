# Browser notifications

Parcelio offers two kinds of browser alerts.

| Method | Works when Parcelio is closed? | Server setup |
| --- | --- | --- |
| Tab alerts | No | None |
| Web Push | Usually | Automatic |

Choose one method per browser. Notification preferences are shared across your devices and can be changed under **Settings → Shipment notifications**.

## Tab alerts

Choose **Enable tab alerts** and allow notifications when the browser asks.

Keep a signed-in Parcelio tab or installed app window open. It can be minimized. Alerts stop when the last Parcelio window closes, the browser suspends the tab, the computer sleeps, or the connection drops.

Tab alerts do not use Google, Apple, Microsoft, or Mozilla push services.

## Web Push

Choose **Enable Web Push** under **Settings → Devices** and allow notifications.

Parcelio creates and stores its signing key the first time Web Push is used. There is normally nothing to configure on the server.

The browser and operating system still control delivery. Chrome uses Google’s push service, Firefox uses Mozilla’s, Edge uses Microsoft’s, and Safari uses Apple’s. Brave needs **Use Google services for push messaging** enabled in `brave://settings/privacy`; otherwise use tab alerts.

On iPhone and iPad, add Parcelio to the Home Screen, open it from there, and then enable Web Push.

Use **Send a test to this device** after setup.

## Bring your own VAPID key

Most installations should use Parcelio’s automatic key. If you need to supply one, generate it inside the app container:

```sh
docker compose exec app /app/bin/parcelio eval '
  {public_key, private_key} = :crypto.generate_key(:ecdh, :prime256v1)
  IO.puts("VAPID_PUBLIC_KEY=#{WebPushEx.encode(public_key)}")
  IO.puts("VAPID_PRIVATE_KEY=#{WebPushEx.encode(private_key)}")
'
```

Add these values under `app.environment` in `compose.yaml` or `.env`:

```text
VAPID_PUBLIC_KEY=...
VAPID_PRIVATE_KEY=...
VAPID_SUBJECT=mailto:admin@example.com
```

Apply the change:

```sh
docker compose up -d --no-build --wait app
```

Keep the private key secret and back up both keys. Replacing them invalidates existing browser registrations. Remove the existing registration under **Settings → Devices**, then enable Web Push again.
