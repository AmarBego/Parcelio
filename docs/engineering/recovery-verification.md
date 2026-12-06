# Recovery verification

Recorded on 1 December 2026 using Linux AMD64 Docker releases, disposable Compose projects, and synthetic household data. See the [maintenance design](maintenance-design.md) for the recovery model and its guarantees.

## End-to-end restore

The baseline runs restored a three-account household from a 236 KiB protected snapshot in 8–9 seconds, from local recovery files to verified application state, using cached images. A subsequent run using the isolated drill override took 12 seconds and waited for the Docker health check. These measurements exclude image retrieval and off-host backup retrieval.

The [end-to-end suite](../../scripts/test-maintenance/run.sh) rebuilt the installation in a new project with a different hostname after removing the original test volumes. It verified authentication, private and shared parcel access, tracking history, follow subscriptions, notification preferences, encrypted credentials, and removal of stale dispatch work. The isolated run verified loopback readiness, zero published ports, and a failed outbound connection. The suite also confirmed that a read-only backup volume blocks a pending migration.

## Interrupted operations

The [interruption suite](../../scripts/test-maintenance/checkpoints.sh) uses a test-only library to stop the process at specific SQLite and filesystem calls. The suites send `SIGKILL` and check exit status 137. The end-to-end suite injects the interruption during migration.

| Interruption | Observed result |
| --- | --- |
| After SQLite writes a page during `VACUUM INTO` | The partial stage stays out of inventory, and the previous recovery point verifies. |
| After the backup directory is renamed into place | The published pair verifies, and the earlier point remains available. |
| During a migration after an earlier migration committed | The next startup refuses to proceed, and the recovery point recorded in the journal verifies. |
| Immediately before publishing the restored database | The target remains empty. |
| Immediately after publishing the restored database | The app boots, and a repeated restore refuses the populated target. |
| During retention after deletion of the first file in a retired directory | The retired point stays hidden, the newest point verifies, and the next backup clears the abandoned directory. |

During [off-host staging](../maintenance.md#coordinate-off-host-copies-with-retention), a shared lock blocked both removal and a new backup with an operation-in-progress error. Verification rejected the manifest-only copy. The completed copy still verified after the original recovery point was retired.

## Legacy rollback

The [legacy rollback suite](../../scripts/test-maintenance/legacy.sh) used an actual local image built before `parcelio-maintenance`, image ID `sha256:63ac1bdef5dc1e3c290c9d321ce93e36d0bb3c2c95f8086e4862f38ed26aee19`. The current maintenance image restored its protected point into an empty data volume. The exact migration list, ending at `20261201182134`, was unchanged before and after the original image booted. The administrator could authenticate and see the restored private parcel, initialization stayed complete, and the old session token was gone.

## ARM64 smoke test

On 1 December 2026, an ARM64 release image ran under emulation on an AMD64 Docker host. Parcelio and the then-bundled scraper reached readiness, a manual backup verified, and the app booted from that backup in a fresh Compose project. Current deployments isolate the scraper as a stateless Compose service; the database recovery guarantees remain scoped to the app volumes. The local build used an alternate signed Debian mirror after a package-index checksum mismatch. The full recovery and interruption suites are release gates on a native ARM64 GitHub runner.

## Reproduce the checks

Use a Linux Docker host with Compose, Python, curl, and OpenSSL. Supply a compatible local pre-maintenance image to repeat the legacy rollback check.

```sh
mix precommit
bash scripts/test-maintenance/run.sh
bash scripts/test-maintenance/checkpoints.sh
bash scripts/test-maintenance/legacy.sh ORIGINAL_IMAGE
```

The Docker suites cover process termination and local backup staging. Docker `SIGKILL` leaves the host kernel and page cache running. Host power loss, third-party backup repository uploads, Portainer, and proxy installations remain outside these results.
