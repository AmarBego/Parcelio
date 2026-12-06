# Recovery verification

These results were recorded on 1 December 2026 with disposable Docker projects and synthetic household data.

## End-to-end restore

A three-account household was restored from a 236 KiB recovery point in 8–9 seconds with images already cached. The isolated drill took 12 seconds, including its health check. Image downloads and retrieval from off-host storage were not included.

The restored installation kept:

- accounts and authentication;
- private and shared parcel access;
- tracking history and follow subscriptions;
- notification preferences;
- encrypted provider credentials.

It removed old sessions and stale queued work as designed.

The isolated drill published no ports, reached its loopback health endpoint, and could not make an outbound connection. A read-only backup volume also blocked a pending migration.

## Interrupted operations

The interruption suite stops the process at selected SQLite and filesystem operations, then checks the files left behind.

| Interruption | Result |
| --- | --- |
| During `VACUUM INTO` | The partial backup stayed hidden and the previous point still verified. |
| After publishing the backup directory | The new and previous points both verified. |
| During a migration after an earlier migration committed | The next startup stopped and named a valid recovery point. |
| Before publishing a restored database | The target stayed empty. |
| After publishing a restored database | The app started and a second restore refused the populated target. |
| During retention | The retired point stayed hidden, the newest point verified, and the next backup cleaned up. |

The off-host copy test held the shared backup lock while staging a point. During that copy, both retention and a new backup returned an operation-in-progress error. A manifest copied without its database failed verification.

## Legacy rollback

A current maintenance image restored a backup made by a real pre-maintenance image into an empty volume. The old image then started with the same migration history. The administrator could sign in and see the private parcel, initialization remained complete, and the old browser session was invalid.

## ARM64

An ARM64 image also completed a backup and restore smoke test under emulation. Full recovery and interruption suites run on native AMD64 and ARM64 release runners.

## Run the checks

Use a Linux host with Docker Compose, Python, curl, and OpenSSL.

```sh
mix precommit
bash scripts/test-maintenance/run.sh
bash scripts/test-maintenance/checkpoints.sh
bash scripts/test-maintenance/legacy.sh ORIGINAL_IMAGE
```

The suites cover process termination and local backup staging. They do not simulate host power loss, third-party backup uploads, Portainer, or a production proxy.
