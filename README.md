<div align="center">

<img src="priv/static/images/parcelio-192.png" alt="Parcelio" width="96">

# Parcelio

Track deliveries, share parcels with your household, and get browser alerts.

**Self-hosted only. There’s no official hosted instance.**

</div>

<p align="center">
  <a href="docs/shipments.png">
    <img src="docs/shipments.png" alt="Parcelio shipment overview with fictional parcels, including one assessed as likely delayed" width="800">
  </a>
</p>

## Features

<a href="docs/shipment-detail.png">
  <img src="docs/shipment-detail.png" alt="Trail shoes parcel detail with a likely delay and three fictional tracking scans" width="40%" align="right">
</a>

- **Track parcels** across thousands of carriers with delivery estimates, tracking history, and automatic updates.
- **Share with your household** by invitation. Parcels are private by default. Share selected deliveries so others can follow them.
- **Get browser alerts** for your parcels and the deliveries you follow. Install Parcelio from your browser to use it like an app.
- **Assess delivery estimates** using local checks or optional AI assistance with your own API key. Parcel tracking requires neither.

Carrier tracking depends on upstream integrations. Availability and tracking detail vary by carrier, and integrations may temporarily break when carrier websites change.

<br clear="right">

## Self-host

**Keep Parcelio behind an access gate.** Give your household access through a private network or an authenticated HTTPS proxy. Parcelio still has its own sign-in.

The same Compose file works on Linux AMD64 and ARM64, including Raspberry Pis running a 64-bit OS and ARM64 NAS devices with Docker.

Save this as `compose.yaml`. Set your HTTPS hostname and replace `PLEASE_CHANGE_ME` with the output of `openssl rand -hex 48`.

```yaml
services:
  app:
    image: ghcr.io/amarbego/parcelio:v0.1.1
    restart: unless-stopped
    ports:
      - "127.0.0.1:4000:4000"
    environment:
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

Once Parcelio is running, create your administrator setup link:

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Open the generated link within 30 minutes to create your account. You can then invite household members from Settings.

The [self-hosting guide](docs/self-hosting.md) covers Cloudflare Access, Tailscale, reverse proxies, Portainer, and browser notifications.

## Maintenance

- **Backups.** Parcelio creates verified online backups. Administrators can check and adjust them under **Settings → Maintenance**. Keep an off-host copy and a separate copy of your deployment secrets. [Backup and recovery guide](docs/maintenance.md)
- **Recover an account.** Generate a password reset link from the member menu. To recover an administrator from the app container, run `/app/bin/parcelio eval 'Parcelio.Release.recover_admin("admin@example.com")'`.
- **Upgrade.** Releases create a protected recovery point before applying pending migrations. [Upgrade and failed-start recovery](docs/maintenance.md#upgrade)

## Local development

Requires Elixir, Erlang/OTP, Docker Compose, and `just`. Run `just dev`, then `just setup-admin` in another terminal for a fresh database. Run `mix precommit` to check your changes.

Built with Elixir, Phoenix LiveView, and SQLite. Carrier lookups use [Universal Parcel Scraper](https://github.com/plhery/universal-parcel-scraper).

## License

Parcelio’s own code is licensed under the GNU Affero General Public License v3.0 only (`AGPL-3.0-only`). [License text](LICENSE)

The image also ships Universal Parcel Scraper as a separate program. Its core uses PolyForm Noncommercial 1.0.0, and its carrier catalog and tracking-number patterns use `AGPL-3.0-only`. The default deployment is subject to the scraper’s noncommercial-use restriction. The image retains the upstream license files and notices. [Scraper source and terms](https://github.com/plhery/universal-parcel-scraper/tree/v0.1509.8) · [Upstream notices](https://github.com/plhery/universal-parcel-scraper/blob/v0.1509.8/NOTICE)
