# Self-host Parcelio

## Install with Docker Compose

Use the [README’s Compose example](../README.md#self-host) with Docker on Linux AMD64 or ARM64. On a Raspberry Pi, use a 64-bit OS. For an ARM NAS, check that its Docker environment supports ARM64 images. Docker selects the variant for your host from the same version tag. [Docker multi-platform images](https://docs.docker.com/build/building/multi-platform/)

Save the example as `compose.yaml` and run `docker compose up -d` from that directory. Keep a separate copy of `SECRET_KEY_BASE` for disaster recovery.

## Connect your proxy or tunnel

Keep Parcelio’s port on loopback or an isolated container network. An ordinary HTTPS reverse proxy can expose Parcelio’s own login. To restrict who reaches that login, add an identity gateway or keep the hostname on a private network. [Cloudflare Tunnel with Access](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/self-hosted-public-app/) · [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) · [OAuth2 Proxy with Nginx](https://oauth2-proxy.github.io/oauth2-proxy/7.13.x/configuration/integrations/nginx/)

- **Cloudflare Tunnel in Docker.** Attach your connector to Parcelio’s private Docker network. Point the tunnel at `http://app:4000`, substituting Parcelio’s service name on that network. When the connector’s service name or network alias is `cloudflared`, the official image discovers its address. You can remove an old `PARCELIO_TRUSTED_PROXIES` override from the Parcelio service and its stack environment. Docker can then reassign the connector’s IP on restart. [Docker Compose networking](https://docs.docker.com/compose/how-tos/networking/)
- **Other Docker proxies.** Set the connector’s service name in the Parcelio service’s `environment` block, for example `PARCELIO_TRUSTED_PROXIES: "127.0.0.1,::1,caddy"`. This also works for a tunnel with a different service name. Use a network you administer and reserve that name for your proxy.
- **Proxy on the Docker host.** Forward to `http://127.0.0.1:4000`. If Docker presents the host connection to Parcelio as the bridge gateway, include that exact IP in `PARCELIO_TRUSTED_PROXIES`. Keep the published port bound to loopback.

An explicit list replaces the defaults. It accepts exact IPv4 and IPv6 addresses and Docker service names on directly attached private networks. Outside the official container, the default is IPv4 and IPv6 loopback. Configure your proxy to overwrite `X-Forwarded-Proto` with the visitor’s scheme, supply the verified client address in `X-Forwarded-For`, and allow WebSocket upgrades. Restrict access to the origin to your proxy. [Cloudflare request headers](https://developers.cloudflare.com/fundamentals/reference/http-headers/#x-forwarded-proto)

If Parcelio reports that it could not verify its HTTPS proxy, check the Parcelio container logs. They show the connecting peer and whether to check the trusted connector name or the forwarded scheme. In Portainer, run `printenv PARCELIO_TRUSTED_PROXIES` in the **Parcelio** container console to check for a stack override. A blank console with no output is expected when using the image defaults. After signing in to your gateway, open `/api/compatibility` on your HTTPS hostname to confirm the browser reaches Parcelio.

### Using Cloudflare Access

Set the self-hosted Access application to cover the entire Parcelio hostname, including `/api`, `/live` and the OAuth callback. In a two-person GitHub policy, include the two exact identities and require GitHub as the login method. Separate Include rules are alternatives. Review other policies and more-specific path applications for exceptions. [Cloudflare Access policies](https://developers.cloudflare.com/cloudflare-one/access-controls/policies/)

A tunnel on Parcelio’s private Docker network can forward to the app service name on port 4000. Enable **Protect with Access** on the tunnel route and select the expected Access application audience. Parcelio’s own login and device authentication run after the gateway. For Android, configure Managed OAuth for the same application across the mobile API. [Cloudflare origin settings](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/origin-parameters/#access) · [Android Access registration](../parcelio_app/README.md#cloudflare-access)

If an iPhone shows **400 — Request Header or Cookie Too Large**, check the hostname in Safari’s address bar. For `github.com`, open a Private tab, sign in to GitHub directly with the allowed account, then open Parcelio in that same tab. If that works, remove just the `github.com` entry under **Settings → Safari → Advanced → Website Data** for regular browsing. On newer iOS versions, Safari settings are under **Settings → Apps**. Removing that entry signs the browser out of GitHub. If the 400 appears on the Access or Parcelio hostname even in a fresh Private tab, record the hostname, time and any request ID so the administrator can match the failure to the gateway or origin logs. [Cloudflare’s GitHub login guide](https://developers.cloudflare.com/cloudflare-one/integrations/identity-providers/github/) · [Safari’s per-site data controls](https://9to5mac.com/2022/11/11/how-to-clear-cache-iphone-ipad/)

## Create the administrator account

After the app is healthy, run this from the directory containing `compose.yaml`.

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.setup()'
```

Open the printed address and enter the separately printed one-time code within 30 minutes. Keep the code private. Password resets also use a separate address and code.

Invite someone from **Settings → Members and invitations → Invite member**. Share the private invitation link. Opening it takes the recipient to account creation, and completing registration uses it. The link and its backup code expire together after 24 hours. **Use a backup code** in the invitation dialog lets you copy a plain join address and a code to deliver separately.

If a gateway sign-in drops part of the link, paste the original invitation from your messages into the join form, or enter the backup code. If the admin has already closed the invitation dialog, **Replace invitation** provides a fresh link and backup code and invalidates the old pair.

The link splits the invitation between the query and the fragment. Either piece alone is insufficient. A gateway sign-in page can receive both the return URL and an inherited fragment. To keep invitation material off that page, send the plain join address and supply the code separately. [HTTP fragment handling on redirects](https://www.rfc-editor.org/rfc/rfc9110.html#section-17.11)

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
