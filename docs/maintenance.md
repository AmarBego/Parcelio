# Maintenance

## Routine maintenance

Parcelio automatically creates and verifies backups while running. Upgrades verify a protected recovery point before running pending database migrations.

- Check backup status occasionally under **Settings → Backups**.
- Keep off-host copies of your backups and deployment secrets in separate locations.
- [Upgrade](#upgrade) using your existing Docker Compose or Portainer workflow.

The remaining sections cover backup settings, external backup tools, and recovery procedures. If Parcelio cannot start, follow the [disaster recovery runbook](recovery.md).

## Backups

**Settings → Backups** is available to household administrators. It shows the last verified backup, the weekly isolated restore check, recovery points, and any current backup warning. Use **Back up now** for an immediate recovery point or **Verify** to recheck a listed one. Administrators with filesystem access to a complete backup can read household data.

Automatic backups run while Parcelio is online. The defaults are 03:00 in Europe/Zurich, seven recent days, four weeks, and three months. Choose the installation time zone, time, and retention in Settings. After downtime, Parcelio takes one catch-up backup. If the scheduled time is skipped when clocks change, Parcelio uses the first valid time. If it occurs twice, Parcelio uses the first occurrence. Failed attempts are retried after an hour.

The updated Compose stack adds the `parcelio_backups` volume at `/backups` alongside the existing `parcelio_data` volume. Redeploy the updated stack to add the volume. Keep the existing data volume and project name. A bind mount at `/backups` works too. It must support local filesystem locking, atomic rename, and directory sync, and be writable by the app user, UID 999 in the supplied image. For a different mount path, set `BACKUP_PATH` in the app container’s environment and mount the backup storage there. Keep the root private. Use local storage for staging and copy completed recovery points to a NAS or other off-host destination.

Each recovery point is a directory named by timestamp and random ID. It contains `database.sqlite3` and `manifest.json`. The manifest records the format, SQLite migration list, Parcelio version and source revision when known, the reason, size, checksum, and a keyed tag. The database is a consistent, standalone SQLite snapshot. Parcelio checks the manifest, SHA-256, database integrity and foreign keys before publication. The weekly drill copies a recovery point to staging, prepares it for recovery, and reads it with SQLite. It does not start Phoenix or background jobs. [Backup format and decisions](engineering/maintenance-design.md)

Recovery points contain private household data. The files themselves are unencrypted. Provider credentials stay encrypted in SQLite. Use an encrypted off-host backup tool or encrypted storage if required. Include both files from each published directory in Restic, Kopia, Borg or your existing filesystem backup. Exclude dot-prefixed staging and state files. Run off-host backups after the daily snapshot, verify them independently, and occasionally test recovery using only the off-host copy.

### Coordinate off-host copies with retention

Parcelio can retire a recovery point while an external tool is opening its files. A file the tool has already opened may remain readable even after the directory disappears. Treat source read errors or a missing manifest or database as an incomplete copy. A successful upload alone does not establish that both files were copied. [Restic exit codes](https://restic.readthedocs.io/en/stable/manual_rest.html) · [Borg error handling](https://borgbackup.readthedocs.io/en/stable/usage/create.html#error-handling)

On the Docker host, take a short shared lock on the original backup volume’s `.maintenance.lock` inode while copying a published directory to private local staging. Release the lock before uploading from staging. The same lock coordinates backup publication and retention, so a backup attempted during a copy may need to retry. Use a local filesystem with working Linux `flock`. Copying the lock file to staging creates a different inode and provides no coordination. [Linux flock](https://man7.org/linux/man-pages/man2/flock.2.html)

```sh
backup_root=/srv/parcelio-backups
point=BACKUP_ID
umask 077
stage=$(mktemp -d)
(
  flock -s -w 30 9 &&
    cp -a -- "$backup_root/$point" "$stage/"
) 9<"$backup_root/.maintenance.lock"
```

Proceed only if the copy succeeds. The backup path above is an example bind mount. For a named volume, run the same lock-and-copy operation from a process that can access the original volume and a staging destination. The lock file is created by Parcelio when it first uses the backup store. Keep the staged point readable by the release UID. Verify the staged pair before uploading it. For a periodic recovery drill, retrieve the pair from the off-host repository and run the same verification against that copy.

```sh
docker compose run --rm --no-deps -v "$stage/$point:/import:ro" \
  app /app/bin/parcelio-maintenance verify-path /import
```

`verify-path` verifies a standalone directory using the original deployment secret. It checks the authenticated manifest, SHA-256, SQLite integrity, foreign keys and known migration history without opening the live database. Use a maintenance image that recognizes the migration list in the backup. Use the standard `verify BACKUP_ID` command for points managed in the backup volume.

### Release commands

Run these from the stack directory using your original Compose project name, or enter the same `/app/bin/parcelio-maintenance` command in the running app container’s Portainer console. Commands return JSON on success and exit nonzero on failure.

```sh
docker compose exec app /app/bin/parcelio-maintenance backup
docker compose exec app /app/bin/parcelio-maintenance list
docker compose exec app /app/bin/parcelio-maintenance verify BACKUP_ID
docker compose exec app /app/bin/parcelio-maintenance inspect
```

Routine retention only runs after a successful publication. Parcelio preserves the newest verified routine backup and keeps pre-upgrade backups separately until you explicitly remove them. After confirming that you have another usable recovery point and an off-host copy, use `parcelio-maintenance remove BACKUP_ID --confirm`. Parcelio refuses to remove the final verified recovery point. A corrupted artifact is left for operator inspection.

## Upgrade

Keep the same Compose project, data and backup volumes, and deployment secrets. Use the image’s default command. If the old stack overrides the command with `/app/bin/parcelio start`, remove that override so the release can acquire the volume lock. Set the app’s `image` to an explicit release tag or digest. With the repository’s templated Compose file, set `PARCELIO_IMAGE` instead.

```sh
docker compose pull app scraper
docker compose up -d --no-build --wait
```

For source builds, use `docker compose up -d --build --wait` from the new checkout. For Portainer, update the stack using the same volumes and wait for the app to become healthy. `/readyz` returns success after database preparation and startup. Scraper, carrier and AI availability are independent of the app’s readiness endpoint.

The default stack runs the scraper as a separate, read-only service without account secrets or data volumes. Its optional `SCRAPER_TOKEN` authenticates only traffic to that service. When upgrading from a release that bundled the scraper into the app image, replace the Compose file but keep the project name and the existing app volumes. The new scraper service is stateless. A containerized proxy can continue using `<project>_default`; only the app joins that network. Leave `SCRAPER_URL` at `http://scraper:8080` unless you operate a different scraper service.

The release checks the existing database before opening it for normal use. Pending migrations require a verified, protected backup. If storage is unavailable before the migration starts, fix storage and redeploy. An ordinary restart does not generate a pre-upgrade backup. For pre-household installs, a sole existing account becomes administrator and existing parcels remain private. When there are several accounts, choose the administrator once after startup.

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.select_admin("admin@example.com")'
```

### Failed upgrade

If the new image cannot be pulled, the existing database is unaffected. If startup reports an interrupted or failed migration, leave the old volume in place and inspect the journal using a one-shot container.

```sh
docker compose run --rm --no-deps app /app/bin/parcelio-maintenance inspect
```

Use the protected recovery point named by `recovery_point` in the startup journal. Restore it into an empty volume with the compatible release, then deploy a corrected image when available. A failed startup after a completed migration can be retried with the same compatible image. Switching back to an older image after schema changes does not roll back the database. Builds with this launcher reject unknown migrations and known version downgrades. An older build that predates the guard cannot protect the migrated database, so use a separate restored volume with it. If the new release already accepted writes, using a pre-upgrade backup will discard changes after that recovery point. Keep the current volume for investigation and recovery of newer data.

## Restore onto a new host or into a new volume

1. Find a complete recovery point in the backup volume or your off-host copy. For failed upgrades, use the point identified by the startup journal. The manifest records the source version and migration list. For older installations that predate the journal, the source application version may be unknown. Use the original compatible image from your deployment records, or an image that supports the recorded migration list. Keep the image digest and deployment configuration alongside your off-host copies.
2. Supply the original `SECRET_KEY_BASE` securely. It signs cookies and derives the key that encrypts provider credentials. Recovery rejects a different secret. Keep the original VAPID key pair and subject for Web Push, plus the scraper token, if configured. These values come from the deployment and are absent from the manifest and snapshot. Use the correct HTTPS hostname and preserve proxy/access-gate configuration.
3. Make the recovery-point directory available to the release. Use a read-only mount for an off-host copy, with permissions for UID 999. To use a point on the original host, a read-only mount from that named backup volume works in the same way. Leave the original data volume untouched.

```sh
docker compose -p parcelio-recovered run --rm --no-deps \
  -v /srv/parcelio-recovery:/import:ro app \
  /app/bin/parcelio-maintenance restore /import/BACKUP_ID --confirm &&
docker compose -p parcelio-recovered up -d --wait
```

For a rehearsal beside a live deployment, use the [isolated recovery drill](#boot-an-isolated-recovery-drill). For a live recovery in Portainer, use a new stack with new data and backup volumes, the original secrets and an additional read-only mount for the recovery point. Run the restore command as the app service’s one-shot command with restart disabled. Once restoration exits successfully, remove the command override and redeploy normally. Keep using the new project and volume. To switch live traffic, update your proxy after checking the restored data.

Restore checks the authenticated manifest, format and SQLite contents before publishing a staged database to an empty location. It refuses a running or populated target. Sign in and check accounts, several private and shared shipments, and provider settings. Existing sessions and outstanding one-time links are invalidated. Restore clears queued shipment and household reminder pushes, assessment jobs and connection tests. It retains reminder history, usage history, provider consent and saved credentials. Future tracking and assessment schedules resume normally. Device registrations are retained. A changed origin or different VAPID keys can require browsers to register again.

### Boot an isolated recovery drill

Use a separate Compose project and fresh volumes for the drill. Save the [recovery drill override](../compose.recovery-drill.yaml) from the same Git tag next to `compose.yaml`. The override starts only Parcelio with loopback networking and clears published ports. The restored copy can reach its own health endpoint. It has no network path to push services, carriers or paid APIs, even when the backup contains valid credentials. [Docker none network driver](https://docs.docker.com/engine/network/drivers/none/)

```sh
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill \
  run --rm --no-deps -v /srv/parcelio-recovery:/import:ro app \
  /app/bin/parcelio-maintenance restore /import/BACKUP_ID --confirm &&
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill \
  up -d --wait app
```

The health check runs inside the container. Keep the drill volumes separate from the live deployment and stop the drill when finished.

```sh
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill \
  exec app curl -fsS http://127.0.0.1:4000/readyz
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill stop app
```

### Roll back to a release without maintenance commands

Use a newer maintenance image as the one-shot restore tool and point it at the **pre-upgrade** recovery point and an empty data volume. The restore command checks and preserves the backup’s migration list. It prepares the data for recovery and exits without applying migrations. Use the repository’s [templated Compose file](../compose.yaml) and an `.env` with the original deployment secrets for these commands so `PARCELIO_IMAGE` can select each image.

```sh
PARCELIO_IMAGE=MAINTENANCE_IMAGE docker compose -p parcelio-recovered run --rm --no-deps \
  -v /srv/parcelio-recovery:/import:ro app \
  /app/bin/parcelio-maintenance restore /import/BACKUP_ID --confirm &&
PARCELIO_IMAGE=ORIGINAL_IMAGE docker compose -p parcelio-recovered up -d --no-build
```

Use the original image’s default command. A pre-maintenance image may lack `/readyz` and a Docker health check. Check its startup logs, sign in, and verify the expected accounts and shipments before switching the proxy. Never point a pre-maintenance image at the database volume that the upgrade already migrated.

For a legacy rehearsal, use the same two Compose files and separate project as the isolated drill above. Append `app` to the startup command and check the legacy startup logs inside the drill project.

### If the deployment secret is lost

Preserve the recovery point and check the deployment configuration and secret backups first. The supported restore requires the original `SECRET_KEY_BASE` for the manifest’s authentication tag and for decrypting provider credentials. Account password hashes and shipment records live in SQLite independently of that encryption key.

Recovery with a replacement secret is a future design decision. It would need an independent way to establish the backup’s provenance, explicit authorization to discard encrypted credentials, and a tested reset of old sessions, links and queued work. The current release rejects a missing or mismatched secret.

## Recover administrator access

Use the existing household recovery flow if another administrator can sign in. If the app is running but your administrator account is locked out, generate a one-time link in the app console.

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.recover_admin("admin@example.com")'
```

Open the printed address and enter the separate recovery code after gateway sign-in. Treat the code like a password. For a damaged database, restore first.

## Recovery objectives

A daily backup can lose roughly a day of changes if the latest verified off-host copy is available. Add any off-host copy delay or missed backups to that interval. A local volume protects against deleting or damaging the live database volume. Both volumes can be lost with the host. A protected migration snapshot captures the database immediately before the upgrade, while normal writers are stopped. Parcelio leaves image rollback and the decision to discard newer changes to the operator.

Recovery time depends on the database size, retrieval speed, and whether the compatible image and deployment secrets are on hand. Run the restoration procedure on an isolated project to measure it for your installation.
