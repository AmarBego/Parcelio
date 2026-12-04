<div align="center">

<img src="priv/static/images/parcelio-192.png" alt="Parcelio" width="96">

# Parcelio

<p>
  <a href="https://github.com/AmarBego/Parcelio/releases/download/v0.6.0/parcelio-android-v0.6.0.apk">
    <img src="docs/badges/android.svg" alt="Android APK v0.6.0">
  </a>
  <a href="https://github.com/AmarBego/Parcelio/releases/tag/v0.6.0">
    <img src="docs/badges/server.svg" alt="Server v0.6.0">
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

- Parcel tracking across thousands of carriers, with delivery estimates and detailed tracking history.
- Automatic updates that become more frequent as delivery approaches, within carrier limits.
- Household accounts by invitation. Parcels are private by default and can be shared with other members.
- Browser notifications for deliveries, delays, tracking updates and changes to delivery estimates, with per-parcel preferences.
- Local delivery assessments and optional AI assistance using your own API key, with individual consent and spending limits. Neither is required for tracking.
- Optional OpenID Connect sign-in alongside local accounts.
- Automatic verified backups and protected database migrations.

Carrier support depends on the upstream tracking engine. Tracking detail varies by carrier, and integrations can break when carrier websites change.

<br clear="right">

## Mobile

You can install Parcelio from your browser as a PWA or use the native [Android app](parcelio_app/README.md). Both connect to your own instance. For browser alerts, [keep Parcelio open or enable Web Push](docs/web-push.md).

## Self-host

**Expose Parcelio through HTTPS.** An ordinary TLS reverse proxy can serve the application’s login directly. A private network or an identity gateway such as Cloudflare Access adds another access check. Keep the origin private and configure the trusted proxy address before starting the container. [Proxy and authentication setup](docs/self-hosting.md#connect-your-proxy-or-tunnel)

Parcelio runs in a single container with SQLite and the bundled tracking engine. Images are available for Linux AMD64 and ARM64, including Raspberry Pis running a 64-bit OS and compatible NAS devices.

Save this as `compose.yaml`. Set your HTTPS hostname and replace `PLEASE_CHANGE_ME` with the output of `openssl rand -hex 48`.

```yaml
services:
  app:
    image: ghcr.io/amarbego/parcelio:v0.6.0
    restart: unless-stopped
    ports:
      - "127.0.0.1:4000:4000"
    environment:
      PARCELIO_TRUSTED_PROXIES: 127.0.0.1,::1 # Include the IP of your proxy as seen by Parcelio.
      PHX_HOST: parcelio.example.com
      SECRET_KEY_BASE: PLEASE_CHANGE_ME
    volumes:
      - parcelio_data:/data
      - parcelio_backups:/backups

volumes:
  parcelio_data:
  parcelio_backups:
```

```sh
docker compose up -d
```

Configure your HTTPS proxy. For a proxy running on the Docker host, use `http://127.0.0.1:4000`.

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

The image also ships Universal Parcel Scraper as a separate program. Its core uses PolyForm Noncommercial 1.0.0, and its carrier catalog and tracking-number patterns use `AGPL-3.0-only`. The default deployment is subject to the scraper’s noncommercial-use restriction. The image retains the upstream license files and notices. [Scraper source and terms](https://github.com/plhery/universal-parcel-scraper/tree/v0.1509.8) · [Upstream notices](https://github.com/plhery/universal-parcel-scraper/blob/v0.1509.8/NOTICE)
