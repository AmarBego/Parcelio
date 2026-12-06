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

**Self-hosted only. There’s no official hosted instance.**

</div>

<p align="center">
  <a href="docs/shipments.png">
    <img src="docs/shipments.png" alt="Parcelio shipment overview with fictional parcels" width="800">
  </a>
</p>

## Features

<a href="docs/shipment-detail.png">
  <img src="docs/shipment-detail.png" alt="Parcel detail showing a likely delay and tracking history" width="40%" align="right">
</a>

- Track parcels across thousands of carriers, with delivery estimates and scan history. Tracking updates become more frequent as delivery approaches, within carrier limits.
- See what’s ready for pickup, what needs action, and what’s expected today. When a delivery estimate is missed or uncertain, the parcel detail shows the warning above the carrier’s estimate and latest scan.
- Invite household members with one private link and choose which parcels to share. Parcels are private by default.
- Get directions to the collection point and reveal the pickup code when available. On a shared parcel, choose **I’ll pick it up** so everyone knows who’s going.
- Share a tracking link or selected text from another Android app to open an editable parcel draft. Check whether a number matches a saved parcel, or select the boxes to track together.
- Get browser and Android notifications for deliveries, delays, tracking updates, and revised estimates, with preferences for each parcel.
- Local delivery assessments and optional AI assistance using your own API key, with individual consent and spending limits. Neither is required for tracking.
- Optional OpenID Connect sign-in alongside local accounts.
- Automatic verified backups and protected database migrations.

**New in v0.9.0**

- Save an order before it ships, attach its tracking number later, and get a reminder if the shop misses its dispatch date.
- Group boxes from one purchase or link two carriers handling one parcel. Report a missing delivery and keep it in **Needs attention** until you find it.
- Ask one person to receive a surprise, send a dated delivery update in chat, or remind the person collecting a parcel before the locker deadline.
- Track a return through to the refund. On Android, attach a drop-off receipt or keep the photo on your phone. Save an expiring pickup code for use without reception.
- Join from one private invitation, pair Android with a QR code, and test delivery alerts from the app. A host can optionally enable linked Cloudflare Access sign-in. [Feature locations](docs/ux-findings.md)

Carrier support depends on the upstream tracking engine. Tracking detail varies by carrier, and integrations can break when carrier websites change.

<br clear="right">

## Mobile

You can install Parcelio from your browser as a PWA or use the native Android app. Both connect to your own instance. For browser alerts, keep Parcelio open or enable Web Push. [Browser notifications](docs/web-push.md)

Android remembers your server address. If the server connection, optional Cloudflare Access sign-in, or device approval fails, the app identifies the step and lets you retry it. [Android app and setup](parcelio_app/README.md#connect)

## Self-host

**Expose Parcelio through HTTPS.** An ordinary TLS reverse proxy can serve Parcelio’s login directly. If you use Cloudflare Tunnel, put the `cloudflared` connector on Parcelio’s private Docker network. Parcelio follows its container address automatically. [Proxy and authentication setup](docs/self-hosting.md#connect-your-proxy-or-tunnel)

Parcelio runs as an application container with SQLite plus an isolated carrier-scraper container. The scraper receives no account secrets or data volumes; when configured, it receives only its own bearer token. Images are available for Linux AMD64 and ARM64, including Raspberry Pis running a 64-bit OS and compatible NAS devices.

Save this as `compose.yaml`. Set your HTTPS hostname and replace `PLEASE_CHANGE_ME` with the output of `openssl rand -hex 48`.

```yaml
services:
  app:
    image: ghcr.io/amarbego/parcelio:v0.9.4
    restart: unless-stopped
    ports:
      - "127.0.0.1:4000:4000"
    environment:
      PHX_HOST: parcelio.example.com
      SECRET_KEY_BASE: PLEASE_CHANGE_ME
      SCRAPER_URL: http://scraper:8080
    volumes:
      - parcelio_data:/data
      - parcelio_backups:/backups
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

networks:
  scraper_private:
    internal: true
  scraper_egress:
```

```sh
docker compose up -d
```

Point your tunnel at `http://app:4000`, or substitute Parcelio’s service name on the shared network. For a proxy running directly on the Docker host, use the [host proxy instructions](docs/self-hosting.md#connect-your-proxy-or-tunnel).

Once Parcelio is running, generate your administrator setup link:

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Open the address, sign in to your gateway if configured, then enter the separately printed code within 30 minutes. You can then invite household members from Settings.

The [self-hosting guide](docs/self-hosting.md) covers Cloudflare Access, Tailscale, reverse proxies, Portainer and browser notifications. See the [OpenID Connect guide](docs/single-sign-on.md) if you use an identity provider.

## Maintenance

- **Backups.** Parcelio creates verified online backups. You can manage them under **Settings → Backups**. Keep an off-host copy and a separate copy of your deployment secrets. [Backup and recovery guide](docs/maintenance.md)
- **Account recovery.** Generate a password reset link from the member menu. To recover an administrator from the app container, run `/app/bin/parcelio eval 'Parcelio.Release.recover_admin("admin@example.com")'`.
- **Upgrades.** Parcelio creates a protected recovery point before applying pending migrations. [Upgrade and failed-start recovery](docs/maintenance.md#upgrade)

If Parcelio cannot start, see the [disaster recovery runbook](docs/recovery.md).

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for development requirements, local setup, Android builds and testing.

Built with Elixir, Phoenix LiveView and SQLite. The Android client uses Kotlin and Jetpack Compose. Carrier lookups use [Universal Parcel Scraper](https://github.com/plhery/universal-parcel-scraper).

Please report security vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## License

Parcelio’s own code is licensed under the GNU Affero General Public License v3.0 only (`AGPL-3.0-only`). [License text](LICENSE)

The default Compose deployment runs Universal Parcel Scraper as an isolated service. Its core uses PolyForm Noncommercial 1.0.0, and its carrier catalog and tracking-number patterns use `AGPL-3.0-only`. The default deployment is subject to the scraper’s noncommercial-use restriction. [Scraper source and terms](https://github.com/plhery/universal-parcel-scraper/tree/v0.1509.8) · [Upstream notices](https://github.com/plhery/universal-parcel-scraper/blob/v0.1509.8/NOTICE)
