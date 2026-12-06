# Security

## Report a vulnerability

Please use [GitHub’s private vulnerability form](https://github.com/AmarBego/Parcelio/security/advisories/new).

Tell us:

- which Parcelio version is affected;
- what an attacker could do;
- how to reproduce the problem with test data.

Do not send passwords, tokens, API keys, real tracking numbers, or private household information.

Keep the details out of public issues until a fix is available. If private reporting is unavailable, open a public issue asking for a private contact method without describing the vulnerability.

## Secure deployment

Put Parcelio behind HTTPS and keep the application port private. Only the trusted proxy or tunnel should reach port 4000.

Parcelio provides its own browser and Android authentication. You may also require MFA through OpenID Connect or put an identity gateway such as Cloudflare Access in front of it.

See [Self-hosting](docs/self-hosting.md) and [Single sign-on](docs/single-sign-on.md).

## Dependencies

Report an upstream-only problem to the upstream project. If the way Parcelio uses that dependency is also vulnerable, report it here too.
