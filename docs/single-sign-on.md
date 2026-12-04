# Single sign-on

Parcelio can sign in existing household members through one OpenID Connect provider. This is optional. Local sign-in, household invitations and administrator recovery still work.

## Configure a provider

1. In **Settings → your account → Single sign-on**, copy the callback URL. It uses the public HTTPS hostname configured for Parcelio.
2. Create a confidential web client with your identity provider. Allow the exact callback URL, the authorization code flow with S256 PKCE, the `openid` scope and asymmetric ID-token signing. Parcelio supports `client_secret_basic` and `client_secret_post`. The provider must support fresh authentication with `max_age=0` and return the signed `auth_time` claim. Parcelio uses that time for its ten-minute confirmation window. It does not require a userinfo endpoint or request email, group or profile scopes.
3. Enter the issuer from the provider’s OpenID discovery document, including any trailing slash, then enter the client ID and secret. Parcelio verifies HTTPS certificates using the server’s trust store.
   By default, the server connects to public HTTPS addresses on port 443. For a private provider or a different port, set `PARCELIO_OIDC_PRIVATE_ORIGINS` on the host to the exact comma-separated HTTPS origins needed for discovery, keys and token requests, for example `https://idp.internal:8443`. Certificate verification still applies.
4. **Test connection** checks discovery and signing keys. To test the client credentials, save the enabled configuration and complete a sign-in.

To link an identity, accept your household invitation if you haven't already, sign in with your Parcelio password, then go to **Settings → your account → Link external sign-in**. Confirm your local password and authenticate with the provider. Next time, choose **Continue with** your provider on the sign-in page.

An external identity is identified by the exact issuer and subject, not the email address. It cannot create an account, change roles or change parcel access. To switch providers, disconnect the old identity under Account and link the new one. Disabling single sign-on or disconnecting an identity prevents future sign-ins through that link. It does not sign out already connected browsers or Android devices.

Using an account recovery link clears that account’s external identity link as well as its browser sessions, Android sessions and push subscriptions. Enable alerts again on devices you still control. The account owner can link again after signing in with the new local password.

The saved client secret is encrypted with material derived from `SECRET_KEY_BASE`. Keep the original deployment secret as part of [disaster recovery](recovery.md). If your origin changes, update the callback URL at the identity provider.

## Android and reverse proxies

The Android app opens Parcelio sign-in in your browser. After single sign-on, the usual device approval still applies. The app receives a revocable Parcelio device token. It never receives the identity provider’s client secret or tokens.

Authentication at a reverse proxy is separate. Parcelio’s single sign-on does not satisfy Cloudflare Access or another gateway. For Cloudflare Access, see [Android setup](../parcelio_app/README.md#cloudflare-access).
