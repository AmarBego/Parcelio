# Security

## Reporting a vulnerability

Use [private vulnerability reporting](https://github.com/AmarBego/Parcelio/security/advisories/new) to report security issues affecting Parcelio's server or Android client.

Include:

- The affected Parcelio version.
- The impact of the vulnerability.
- Steps to reproduce it using test data.

Do not include passwords, API keys, authentication tokens, real tracking numbers, or private household information.

Please keep vulnerability details out of public issues until a fix is available.

If private reporting is unavailable, open an issue requesting a private contact method without disclosing the vulnerability.

## Deployment

Parcelio is designed for self-hosted households. Terminate public HTTPS at a trusted reverse proxy and restrict direct access to the application port. Parcelio enforces its own browser and Android authentication. Operators can also require MFA at a configured OpenID provider or add an identity gateway. [Self-hosting guide](docs/self-hosting.md) · [Account sign-in policy](docs/single-sign-on.md#require-provider-sign-in-for-selected-accounts)

## Upstream dependencies

For vulnerabilities specific to an upstream dependency, report them to its maintainers. If the vulnerability also affects Parcelio's deployment or integration, report it here as well.
