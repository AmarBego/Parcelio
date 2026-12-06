<div align="center">

<img src="priv/static/images/parcelio-192.png" alt="Parcelio" width="96">

# Parcelio

<p>
  <a href="https://github.com/AmarBego/Parcelio/releases/download/v0.9.0/parcelio-android-v0.9.0.apk">
    <img src="docs/badges/android.svg" alt="Android APK v0.9.0">
  </a>
  <a href="https://github.com/AmarBego/Parcelio/releases/tag/v0.9.4">
    <img src="docs/badges/server.svg" alt="Server v0.9.4">
  </a>
</p>

Track deliveries, share parcels with your household, and get notified when things change.

**Parcelio is self-hosted. There is no official hosted instance.**

</div>

<p align="center">
  <img src="docs/shipments.png" alt="Parcelio shipment overview with fictional parcels" width="800">
</p>

## What it does

- Tracks parcels across thousands of carriers, including estimates and scan history.
- Keeps private parcels private while letting you share selected parcels with your household.
- Highlights deliveries that need attention, are ready for pickup, or are due today.
- Sends browser and Android alerts for deliveries, delays, updates, and changed estimates.
- Handles split orders, carrier handoffs, returns, missing deliveries, and orders that have not shipped yet.
- Stores pickup codes offline on Android and lets household members claim a collection.
- Offers local delivery assessments and optional AI help using your own API key.
- Supports local passwords, optional OpenID Connect, and optional Cloudflare Access sign-in.

Carrier detail varies, and carrier websites sometimes change without notice.

## Mobile

Parcelio works as an installable web app and as a native Android app. Both connect to your own server.

The Android app can scan the connection QR code shown by the web app. It also accepts tracking links, delivery messages, and return receipts from Android’s share menu. See [Android setup](parcelio_app/README.md).

For browser alerts, see [Browser notifications](docs/web-push.md).

## Quick start

You need Docker Compose and an HTTPS reverse proxy or tunnel. Save this as `compose.yaml` and replace the hostname. Parcelio generates and keeps its deployment secret automatically.

```yaml
services:
  app:
    image: ghcr.io/amarbego/parcelio:v0.9.4
    restart: unless-stopped
    ports:
      - "127.0.0.1:4000:4000"
    environment:
      PHX_HOST: parcelio.example.com
      SCRAPER_URL: http://scraper:8080
    volumes:
      - parcelio_data:/data
      - parcelio_backups:/backups
      - parcelio_config:/config
    read_only: true
    tmpfs: [/tmp]
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    networks:
      - default
      - scraper_private

  scraper:
    image: ghcr.io/plhery/universal-parcel-scraper:0.1509.8@sha256:cce7728432ab12b411bf8dffe203f7eb51b4def2313bd7eb481beaeb8dc8ecf3
    restart: unless-stopped
    environment:
      SCRAPER_PROVIDERS: ""
    read_only: true
    tmpfs:
      - /tmp:size=64m,mode=1777
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    pids_limit: 128
    mem_limit: 512m
    networks:
      - scraper_private
      - scraper_egress

volumes:
  parcelio_data:
  parcelio_backups:
  parcelio_config:

networks:
  scraper_private:
    internal: true
  scraper_egress:
```

Start the stack:

```sh
docker compose up -d
```

Point your proxy or tunnel at `http://app:4000`. If the proxy runs on the Docker host, use `http://127.0.0.1:4000`.

Create the first administrator account:

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Open the printed address and enter the separately printed code within 30 minutes. You can invite other household members from Settings after signing in.

For Cloudflare Tunnel, Portainer, trusted proxy settings, and troubleshooting, read the [self-hosting guide](docs/self-hosting.md).

## Keep it safe

- Keep port 4000 private. Only your HTTPS proxy or tunnel should reach it.
- Back up the `parcelio_config` volume separately. It holds the secret needed to restore encrypted settings.
- Check **Settings → Backups** and keep a verified copy off the server.
- Use the same Compose project and volumes when upgrading.

The [maintenance guide](docs/maintenance.md) covers upgrades, backups, and restores. If Parcelio will not start, use the short [recovery runbook](docs/recovery.md).

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for local setup, tests, and Android builds.

Parcelio uses Elixir, Phoenix LiveView, SQLite, Kotlin, and Jetpack Compose. Carrier lookups use [Universal Parcel Scraper](https://github.com/plhery/universal-parcel-scraper).

Report security problems privately as described in [SECURITY.md](SECURITY.md).

## License

Parcelio is licensed under AGPL-3.0-only. See [LICENSE](LICENSE).

The default Compose stack also runs Universal Parcel Scraper. Its core uses PolyForm Noncommercial 1.0.0, while its carrier catalog and tracking patterns use AGPL-3.0-only. This means the default stack is restricted to noncommercial use by the scraper’s license. See the [upstream terms](https://github.com/plhery/universal-parcel-scraper/tree/v0.1509.8).
