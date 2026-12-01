# Web Push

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
4. Open Parcelio over HTTPS. Go to **Settings → Devices → Enable notifications on this device** and allow notifications when prompted. On iPhone and iPad, add Parcelio to the Home Screen and open it from there before enabling notifications.
