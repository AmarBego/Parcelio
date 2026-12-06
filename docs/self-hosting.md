# Self-host Parcelio

## Install with Docker Compose

Start with the Compose file in the [README](../README.md#quick-start). It supports Linux AMD64 and ARM64. Raspberry Pi installations need a 64-bit operating system.

Keep a separate copy of `SECRET_KEY_BASE`. You need the same value to restore backups and decrypt saved provider credentials.

## Connect your proxy or tunnel

Parcelio listens on plain HTTP inside Docker. Your proxy or tunnel must provide public HTTPS.

Keep port 4000 on loopback or a private Docker network. Do not expose it directly to the internet.

### Cloudflare Tunnel in Docker

Attach `cloudflared` to the same Docker network as the Parcelio app and use this tunnel destination:

```text
http://app:4000
```

Replace `app` if your Parcelio service has another name.

When the connector is named `cloudflared`, Parcelio discovers its current Docker address automatically. Remove old `PARCELIO_TRUSTED_PROXIES` values unless you intentionally use a different connector name.

### Another Docker proxy

Add the proxy service name to `PARCELIO_TRUSTED_PROXIES`:

```yaml
environment:
  PARCELIO_TRUSTED_PROXIES: "127.0.0.1,::1,caddy"
```

The proxy must share a private network with Parcelio. Reserve that service name for the proxy.

### Proxy on the Docker host

Forward to `http://127.0.0.1:4000`. Keep the published port bound to loopback.

If Parcelio sees the connection as coming from Docker’s bridge gateway, add that exact gateway address to `PARCELIO_TRUSTED_PROXIES`.

### Proxy requirements

Your proxy must:

- replace `X-Forwarded-Proto` with the original visitor scheme;
- set `X-Forwarded-For` to the verified client address;
- support WebSocket upgrades;
- be the only service allowed to reach the Parcelio origin.

An explicit `PARCELIO_TRUSTED_PROXIES` value replaces the defaults. It accepts exact IPv4 or IPv6 addresses and Docker service names on directly attached private networks.

If Parcelio cannot verify the proxy, read the app container logs. They show the connecting peer and whether the problem is the trusted proxy list or forwarded scheme. In Portainer, run this in the Parcelio container console:

```sh
printenv PARCELIO_TRUSTED_PROXIES
```

No output is normal when you use the image defaults.

### Using Cloudflare Access

Create one self-hosted Access application for the entire Parcelio hostname. It must cover ordinary pages, `/api`, `/live`, and OAuth callbacks.

For a policy limited to two GitHub accounts:

- include the two exact identities;
- require GitHub as the login method;
- check that another policy or a more specific path application does not allow broader access.

Separate **Include** rules are alternatives, not cumulative requirements.

On the tunnel route, enable **Protect with Access** and select the same Access application. Parcelio still uses its own account and device authentication behind Access.

Android needs Managed OAuth for this same application. Follow the [Android Cloudflare setup](../parcelio_app/README.md#cloudflare-access).

#### iPhone: GitHub says the cookie is too large

If Safari shows **400 — Request Header or Cookie Too Large**, first check the hostname in the address bar.

If it is `github.com`:

1. Open a Private tab.
2. Sign in to GitHub with the allowed account.
3. Open Parcelio in that same tab.

If that works, remove only the `github.com` entry from Safari’s website data. This signs Safari out of GitHub. On newer iOS versions, Safari settings are under **Settings → Apps → Safari**.

If a fresh Private tab fails on the Access or Parcelio hostname, record the hostname, time, and request ID from the error page.

## Create the administrator account

After the app is healthy, run:

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Open the printed address and enter the separately printed code within 30 minutes.

Invite household members from **Settings → Members and invitations**. The normal share action sends one private link. The invitation expires after 24 hours and works once.

If a gateway or old browser damages the link, use **Use a backup code**. Send the plain join address and code separately. Replacing an invitation invalidates the previous one.

## Portainer

Create a stack in **Stacks → Add stack → Web editor** and paste the same Compose file. Set the hostname and secret before deployment.

To create the first administrator, open `/bin/sh` in the app container and run:

```sh
/app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Keep the same stack name when updating so Portainer reuses the existing volumes.

## Browser sessions

The session-hardening migration signs every browser out once. Older cookies cannot be grouped safely into browser sessions.

After that migration:

- each browser login lasts no more than 30 days;
- signing out revokes earlier cookies from the same browser login;
- existing invitations and recovery links must be reissued.

Links issued by an administrator stop working if that administrator loses the role, changes or recovers their password, or is disabled.

## After installation

- Set up [browser notifications](web-push.md) if you want alerts.
- Set up [OpenID Connect](single-sign-on.md) only if you need it.
- Keep a verified backup off the host. See [Maintenance](maintenance.md).

## Build from source

Copy [`.env.example`](../.env.example) to `.env`, leave `PARCELIO_IMAGE` empty, and run:

```sh
docker compose up -d --build --wait
```
