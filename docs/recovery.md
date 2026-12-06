# Disaster recovery

Use this checklist when Parcelio will not start. Do not modify or delete the existing data volume while recovering.

1. If startup mentions a failed migration, inspect its journal:

   ```sh
   docker compose run --rm --no-deps app /app/bin/parcelio-maintenance inspect
   ```

   Record the named `recovery_point`.

2. Find that recovery point in `parcelio_backups` or in your off-host backup. Keep `database.sqlite3` and `manifest.json` together.

3. Find a compatible Parcelio image. The manifest records the source version, revision, and migration list.

4. Gather the original deployment secrets. `SECRET_KEY_BASE` is required. Also restore your VAPID keys and scraper token if you configured them.

5. Restore into a new, empty volume by following [Restore onto a new host or into a new volume](maintenance.md#restore-onto-a-new-host-or-into-a-new-volume).

6. Start the recovered deployment and check:

   - `/readyz` returns success;
   - you can sign in;
   - private and shared parcels look correct;
   - provider and notification settings are present.

7. Point the proxy at the recovered deployment only after those checks pass.

Keep the failed volume and newer backups until you have accounted for any changes made after the restored recovery point.
