# Single sign-on

Parcelio supports one OpenID Connect provider. It signs in existing household members; it does not create accounts or decide who can see a parcel.

Local passwords continue to work unless the host explicitly requires provider sign-in for an account.

## Configure OpenID Connect

1. Open **Settings → Account → Single sign-on** and copy the callback URL.
2. Create a confidential web client at your identity provider.
3. Allow the exact callback URL and the authorization code flow with S256 PKCE.
4. Give the client the `openid` scope. No profile, email, group, or userinfo access is needed.
5. Enter the issuer, client ID, and client secret in Parcelio. Save and enable the provider.

The provider must support:

- HTTPS discovery and signing keys;
- asymmetrically signed ID tokens;
- `max_age=0` and a signed `auth_time` claim;
- `client_secret_basic` or `client_secret_post`.

Parcelio accepts the common RSA, EC, PSS, and EdDSA signing algorithms advertised by the provider. It requires a fresh provider sign-in for sensitive actions.

For a private provider or a nonstandard port, add its exact HTTPS origin to `PARCELIO_OIDC_PRIVATE_ORIGINS`:

```text
https://idp.internal:8443
```

Use commas for multiple origins. TLS certificate checks still apply.

## Link an account

The member must already have a Parcelio account.

1. Sign in with the local Parcelio password.
2. Open **Settings → Account → Link external sign-in**.
3. Confirm the local password.
4. Complete the provider sign-in.

Future sign-ins can use **Continue with** the provider.

Parcelio links the provider’s exact issuer and subject, not its email address. Disconnecting that identity signs the account out everywhere and revokes its Android sessions and browser push registrations.

## Require provider sign-in for selected accounts

Link and test each account first. Then set `PARCELIO_OIDC_REQUIRED_EMAILS` to a comma-separated list of Parcelio email addresses and recreate the app container.

```text
alice@example.com,bob@example.com
```

Those accounts can no longer use password or Cloudflare Access sessions to enter Parcelio. Existing browser and Android sessions stop working. Other accounts keep their normal sign-in options.

To require a particular provider assurance level, set `PARCELIO_OIDC_REQUIRED_ACR` to the exact `acr` values your provider signs. Configure MFA at the provider as well.

The host controls these settings. A household administrator cannot bypass them from the web interface.

## Recovery and provider changes

Password recovery clears the linked provider identity, all sessions, and browser push registrations.

For a provider-required account, recovery continues directly into a fresh provider sign-in. The recovery step lasts ten minutes and works once. Parcelio restores access only after the provider identity has been linked again.

To replace the provider itself:

1. Remove affected accounts from `PARCELIO_OIDC_REQUIRED_EMAILS`.
2. Recreate the app container.
3. Save and test the new provider.
4. Let each member link the new identity.
5. Restore the required-account list.

Keep the original `SECRET_KEY_BASE`. Parcelio uses it to encrypt the saved client secret.

## Android

Android opens the provider sign-in in the browser, then asks the member to approve the phone. The app receives a revocable Parcelio device token. It never receives the provider’s client secret or ID token.

## Cloudflare Access is separate

Cloudflare Access controls who can reach the Parcelio hostname. Parcelio OpenID Connect controls who can enter a Parcelio account. Using one does not replace the other.

For Android behind Access, follow the [Cloudflare setup](../parcelio_app/README.md#cloudflare-access).

## Link an existing Cloudflare Access identity

Parcelio can also recognize the person already signed in through Cloudflare Access.

Set:

```text
PARCELIO_ACCESS_TEAM_DOMAIN=myteam.cloudflareaccess.com
PARCELIO_ACCESS_AUDIENCE=YOUR_64_CHARACTER_APPLICATION_AUDIENCE
```

After redeploying:

1. Sign in to Parcelio with the local password through Access.
2. Open **Settings → Account**.
3. Choose **Link Cloudflare sign-in** and confirm the local password.

Each household member links their own identity. Explicitly signing out returns to the Parcelio sign-in choices. Accounts covered by `PARCELIO_OIDC_REQUIRED_EMAILS` must still use the configured OpenID provider.
