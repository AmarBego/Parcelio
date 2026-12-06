# Maintenance

Parcelio handles normal backups and migration checks itself. Your job is to keep an off-host copy and preserve the deployment secrets.

## Routine checklist

- Check **Settings → Backups** occasionally.
- Keep a verified backup somewhere outside the Parcelio host.
- Back up `SECRET_KEY_BASE`, VAPID keys, and any scraper token separately.
- Keep the same Compose project and volumes when upgrading.

If Parcelio will not start, use the short [disaster recovery runbook](recovery.md).

## Backups

Administrators can manage backups under **Settings → Backups**. The page shows the last verified backup, restore-check status, saved recovery points, and current warnings.

By default, Parcelio backs up at 03:00 Europe/Zurich and keeps seven daily, four weekly, and three monthly points. You can change the time zone, schedule, and retention in Settings. After downtime, Parcelio creates one catch-up backup.

The supplied Compose stack stores backups in `parcelio_backups`, mounted at `/backups`. Keep the existing project name and volumes when updating the stack.

You may use a bind mount instead. It must:

- be writable by UID 999;
- support Linux file locking and atomic rename;
- be private to the Parcelio host.

Set `BACKUP_PATH` only if you mount the backup store somewhere other than `/backups`.

Each recovery point contains:

- `database.sqlite3`, a standalone SQLite snapshot;
- `manifest.json`, which records its version, migrations, size, checksum, and authentication tag.

Parcelio verifies both files before publishing the recovery point. The files contain private household data and are not encrypted as a whole. Use encrypted storage or an encrypted backup tool for off-host copies.

### Maintenance commands

Run these from the stack directory:

```sh
docker compose exec app /app/bin/parcelio-maintenance backup
docker compose exec app /app/bin/parcelio-maintenance list
docker compose exec app /app/bin/parcelio-maintenance verify BACKUP_ID
docker compose exec app /app/bin/parcelio-maintenance inspect
```

The commands print JSON and return a nonzero status on failure.

Parcelio keeps pre-upgrade recovery points until you remove them. After confirming another good copy exists, remove one with:

```sh
docker compose exec app /app/bin/parcelio-maintenance remove BACKUP_ID --confirm
```

Parcelio will not remove the final verified recovery point.

### Coordinate off-host copies with retention

Copy a complete published directory before uploading it. Never treat a manifest or database copied on its own as a backup.

If your backup tool can race with Parcelio’s retention job, take a shared lock while copying the recovery point to local staging:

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

Release the lock before uploading from staging. Verify the staged copy first:

```sh
docker compose run --rm --no-deps -v "$stage/$point:/import:ro" \
  app /app/bin/parcelio-maintenance verify-path /import
```

For named volumes, run the same copy from a process that can access both the original volume and a private staging directory.

## Upgrade

Before upgrading, keep the same:

- Compose project name;
- data and backup volumes;
- `SECRET_KEY_BASE` and other deployment secrets.

Use an explicit image tag or digest. Remove an old command override such as `/app/bin/parcelio start`; the image’s default command handles locking and migrations.

```sh
docker compose pull app scraper
docker compose up -d --no-build --wait
```

For a source build:

```sh
docker compose up -d --build --wait
```

The app reports healthy only after database preparation and startup. Carrier and AI services can still be unavailable independently.

Recent releases run the scraper as a separate stateless service. When upgrading from a release that bundled it, replace the Compose file but keep the existing app volumes and project name.

Before running migrations, Parcelio verifies a protected recovery point. If backup storage is unavailable, fix it and redeploy. Do not bypass this check.

Very old installations with several existing accounts may ask you to choose the administrator once:

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.select_admin("admin@example.com")'
```

### Failed upgrade

If the image could not be pulled, the database was not changed.

If startup reports a failed or interrupted migration, do not point an older image at the current data volume. Inspect the startup journal:

```sh
docker compose run --rm --no-deps app /app/bin/parcelio-maintenance inspect
```

The `recovery_point` field names the protected backup made before migration. Restore it into a new, empty volume using a compatible image. Keep the failed volume for investigation and for recovering newer data.

Retrying the same compatible image is safe after a failure that happened after migrations completed. Switching to an older image is not a database rollback.

## Restore onto a new host or into a new volume

You need:

1. A complete recovery-point directory.
2. A release image that supports its migration list.
3. The original `SECRET_KEY_BASE`.
4. The original VAPID keys and scraper token, if configured.
5. A new, empty data volume.

Keep the original data volume untouched.

Make the recovery point available read-only and run:

```sh
docker compose -p parcelio-recovered run --rm --no-deps \
  -v /srv/parcelio-recovery:/import:ro app \
  /app/bin/parcelio-maintenance restore /import/BACKUP_ID --confirm
docker compose -p parcelio-recovered up -d --wait
```

Restore refuses a running or populated target. It verifies the manifest, checksum, SQLite database, foreign keys, and migration history before publishing the database.

After restore:

- sign in again; old sessions and one-time links are invalidated;
- check several private and shared parcels;
- check provider and notification settings;
- update the proxy only after the recovered deployment looks correct.

Queued pushes and unfinished background jobs are cleared. Device registrations and saved provider settings remain. A changed hostname or VAPID key may require browsers to register again.

### Boot an isolated recovery drill

Use a separate Compose project and fresh volumes. Keep `compose.recovery-drill.yaml` from the same release beside `compose.yaml`.

```sh
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill \
  run --rm --no-deps -v /srv/parcelio-recovery:/import:ro app \
  /app/bin/parcelio-maintenance restore /import/BACKUP_ID --confirm
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill \
  up -d --wait app
```

The drill has no route to carriers, push services, or paid APIs. Check readiness, inspect the data, then stop it:

```sh
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill \
  exec app curl -fsS http://127.0.0.1:4000/readyz
docker compose -f compose.yaml -f compose.recovery-drill.yaml -p parcelio-drill stop app
```

### Roll back to a release without maintenance commands

Use a newer maintenance image to restore the pre-upgrade recovery point into an empty volume. Then start the old image against that restored volume.

```sh
PARCELIO_IMAGE=MAINTENANCE_IMAGE docker compose -p parcelio-recovered run --rm --no-deps \
  -v /srv/parcelio-recovery:/import:ro app \
  /app/bin/parcelio-maintenance restore /import/BACKUP_ID --confirm
PARCELIO_IMAGE=ORIGINAL_IMAGE docker compose -p parcelio-recovered up -d --no-build
```

Check the old image’s logs and data before changing the proxy. Never start it against the volume already migrated by the failed upgrade.

### If the deployment secret is lost

The supported restore requires the original `SECRET_KEY_BASE`. Parcelio uses it to authenticate the backup manifest and decrypt saved provider credentials.

Preserve the recovery point and search your deployment and secret backups. The current release rejects a missing or different secret.

## Recover administrator access

If another administrator can sign in, use the normal household recovery flow.

Otherwise, generate a one-time recovery link from the running app container:

```sh
docker compose exec app /app/bin/parcelio eval 'Parcelio.Release.recover_admin("admin@example.com")'
```

Open the printed address and enter the separate code after any gateway sign-in. Treat both as sensitive. Restore the database first if it is damaged.

## What recovery can promise

A daily off-host backup can lose up to a day of changes, plus any delay in copying it off the server. The local backup volume protects against damage to the live data volume, but not loss of the whole host.

Recovery time depends on database size, download speed, and whether the correct image and secrets are ready. Run an isolated drill to learn the real recovery time for your installation.

For implementation details, see [Maintenance design](engineering/maintenance-design.md) and [Recovery verification](engineering/recovery-verification.md).
