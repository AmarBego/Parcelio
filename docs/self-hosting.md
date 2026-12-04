# Self-host Parcelio

## Install with Docker Compose

Use the [README’s Compose example](../README.md#self-host) with Docker on Linux AMD64 or ARM64. On a Raspberry Pi, use a 64-bit OS. For an ARM NAS, check that its Docker environment supports ARM64 images. Docker selects the variant for your host from the same version tag. [Docker multi-platform images](https://docs.docker.com/build/building/multi-platform/)

Save the example as `compose.yaml` and run `docker compose up -d` from that directory. Keep a separate copy of `SECRET_KEY_BASE` for disaster recovery.

## Connect your proxy or tunnel

Keep Parcelio’s port on loopback or an isolated container network. An ordinary HTTPS reverse proxy can expose Parcelio’s own login. To restrict who reaches that login, add an identity gateway or keep the hostname on a private network. [Cloudflare Tunnel with Access](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/self-hosted-public-app/) · [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) · [OAuth2 Proxy with Nginx](https://oauth2-proxy.github.io/oauth2-proxy/7.13.x/configuration/integrations/nginx/)

- A proxy or tunnel on the Docker host forwards to `http://127.0.0.1:4000`. To use a different host port, change the first `4000` in the `ports` mapping.
- A containerized proxy or tunnel can join Parcelio’s `<project>_default` network and forward to `http://app:4000`. If both services use an existing shared network, use the app’s service name or network alias. [Docker Compose networking](https://docs.docker.com/compose/how-tos/networking/#connecting-multiple-compose-projects)

Set `PARCELIO_TRUSTED_PROXIES` to the comma-separated IP addresses of your immediate reverse proxies as seen by Parcelio. The default trusts IPv4 and IPv6 loopback. For Docker port forwarding, include the bridge gateway if it is the immediate peer. For a tunnel container, assign its connector a stable network address and include that address. Do this before upgrading to avoid HTTPS redirect loops. Configure the proxy to overwrite `X-Forwarded-Proto` with `https` and supply the verified client address in `X-Forwarded-For`. Allow WebSocket upgrades. Restrict connections to the origin to that proxy.

### Using Cloudflare Access

Set the self-hosted Access application to cover the entire Parcelio hostname, including `/api`, `/live` and the OAuth callback. In a two-person GitHub policy, include the two exact identities and require GitHub as the login method. Separate Include rules are alternatives. Review other policies and more-specific path applications for exceptions. [Cloudflare Access policies](https://developers.cloudflare.com/cloudflare-one/access-controls/policies/)

A tunnel on Parcelio’s private Docker network can forward to the app service name on port 4000. Enable **Protect with Access** on the tunnel route and select the expected Access application audience. Parcelio’s own login and device authentication run after the gateway. For Android, configure Managed OAuth for the same application across the mobile API. [Cloudflare origin settings](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/origin-parameters/#access) · [Android Access registration](../parcelio_app/README.md#cloudflare-access)

## Create the administrator account

After the app is healthy, run this from the directory containing `compose.yaml`.

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Open the printed address and enter the separately printed one-time code within 30 minutes. Keep the code private. Invitations and password resets also provide an address and a separate code. Once your household can reach the site, invite them from **Settings → Members and invitations → Invite member**.

## Portainer

On a Docker Standalone environment, go to **Stacks → Add stack → Web editor**. Paste the same Compose example with your image, hostname, and secret, then deploy the stack. [Portainer stack setup](https://docs.portainer.io/user/docker/stacks/add#option-1-web-editor)

Open the app container’s `/bin/sh` console and run `/app/bin/parcelio eval 'Parcelio.Release.setup()'`. Keep the stack name when updating so it reuses its volumes.

## Browser sessions

The session-hardening migration signs existing browsers out once because older cookies have no recorded relationship to one another. Each browser can then renew its session for up to 30 days from sign-in. Signing out revokes that browser’s session, including earlier cookies from the same login.

Existing invitations and recovery links also expire on this upgrade. Create a fresh link if someone is still waiting. Links issued by an administrator expire when that administrator loses the role, changes or recovers their password, or is disabled. Host-console recovery remains available.

## After installation

- Enable browser alerts if you want them. [Web Push setup](web-push.md)
- Optionally let household members use your identity provider without changing their Parcelio accounts. [OpenID Connect setup](single-sign-on.md)
- Keep a verified backup off-host, and use the same Compose project and volumes when upgrading. [Maintenance guide](maintenance.md)

## Build from source

To install before a published image is available, use a checkout and configure `.env` from the [example](../.env.example). Leave `PARCELIO_IMAGE` empty and run `docker compose up -d --build --wait`.
