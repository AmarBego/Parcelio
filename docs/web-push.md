# Browser notifications

After adding or following a parcel, choose **Notify me about deliveries and problems** to enable delivery, exception and recipient-action alerts. **Send a test to this device** checks the selected method. You can also enroll a device in **Settings → Devices**. Parcelio preserves existing notification choices. Change them under **Settings → Shipment notifications**.

## While Parcelio is open

Open Parcelio over HTTPS, click **Enable tab alerts**, and allow browser notifications. Leave a signed-in Parcelio tab or installed app window open, for example the shipment overview. It can be minimized. This option doesn’t need VAPID keys or a browser push service, so it works even if you leave Google push off in Brave.

Closing the last Parcelio tab or app window stops new tab alerts. Alerts can also pause while the browser suspends the tab, the computer sleeps, or the connection drops. An installed desktop PWA behaves the same way. Parcelio cannot keep it running in the system tray after you close its window.

## When no Parcelio tab is open

Use **Web Push** if you want alerts without keeping a Parcelio page open. Your browser and operating system control delivery, so the browser may still need to run in the background. Use one method per browser.

Chrome uses Google’s push service. Desktop Firefox uses Mozilla’s, Edge on Windows uses Microsoft’s, and Safari on Mac uses Apple’s. In Brave, open `brave://settings/privacy`, enable **Use Google services for push messaging**, and relaunch Brave. If you prefer to leave it off, use tab alerts or a browser with a different push service.

### Server setup for Web Push

Parcelio generates and stores its signing key in the instance database when you first use background Web Push. Restoring the database with the same deployment secret preserves subscriptions. Use the following steps only if you supply your own key pair.

1. Generate a VAPID key pair in the running Parcelio container.

   ```sh
   docker compose exec app /app/bin/parcelio eval '
     {public_key, private_key} = :crypto.generate_key(:ecdh, :prime256v1)
     IO.puts("VAPID_PUBLIC_KEY=#{WebPushEx.encode(public_key)}")
     IO.puts("VAPID_PRIVATE_KEY=#{WebPushEx.encode(private_key)}")
   '
   ```

2. Under `app.environment` in `compose.yaml`, set `VAPID_PUBLIC_KEY` and `VAPID_PRIVATE_KEY` to the generated values. Set `VAPID_SUBJECT` to a contact URI such as `mailto:admin@example.com`. With the repository’s templated Compose file, put these settings in `.env`.
3. Run `docker compose up -d --no-build --wait app` to apply the new environment. Keep the private key secret and preserve both keys with your deployment secrets so existing subscriptions keep working.
4. Open Parcelio over HTTPS. Go to **Settings → Devices → Enable Web Push** and allow notifications when prompted. On iPhone and iPad, add Parcelio to the Home Screen and open it from there before enabling notifications.

If you replaced the server’s VAPID key pair, remove the old browser registration under **Settings → Devices**, then enable notifications again with the new key.
