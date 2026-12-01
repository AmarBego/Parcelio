# Maintenance design

## Database and locking

Parcelio uses one release process per writable SQLite volume. The release launcher holds a Linux `flock` for its lifetime. Offline restore uses the same lock. A separate lock serializes backup publication and retention so ordinary writers can stay online. This relies on a local filesystem with working advisory locks, atomic rename, hard links and directory synchronization.

Ecto SQLite uses WAL and enables foreign keys. The SQLite adapter does not currently expose the incremental Online Backup API. Parcelio uses `VACUUM INTO` to produce consistent standalone snapshots without copying live WAL files. Backups use a separate read-only connection and a bounded release worker. A long WAL read can delay checkpoints and consume extra disk space. [SQLite Online Backup API](https://www.sqlite.org/backup.html) · [VACUUM INTO](https://www.sqlite.org/lang_vacuum.html) · [WAL](https://www.sqlite.org/wal.html)

## Recovery points and durability

A recovery point is a directory containing a standalone SQLite database and a versioned JSON manifest. SHA-256 checks the contents, SQLite checks the database and foreign keys, and a scoped HMAC authenticates the manifest using the deployment secret. The directory format works directly with tools such as Restic, Borg or Kopia. The application syncs the staged files and directory, renames the directory on the backup filesystem and syncs its parent. Retention chooses daily, weekly and monthly buckets only after a successful publication and keeps protected upgrade points outside those buckets. A shared lock on the backup volume lets an off-host tool stage a stable copy. [Off-host staging procedure](../maintenance.md#coordinate-off-host-copies-with-retention) · [Linux filesystem durability](https://man7.org/linux/man-pages/man2/fsync.2.html) · [Restic retention](https://restic.readthedocs.io/en/stable/060_forget.html)

The separate backup volume protects against loss of the application data volume. Recovery after loss of the host requires an off-host copy.

## Migrations and compatibility

Ecto SQLite supports DDL transactions, but its migration lock callback simply invokes the migration. A batch can have committed earlier migrations before a later migration fails. Parcelio inspects the migration ledger before starting its web server or workers, checks that it is a prefix of the release’s migration set, and verifies a protected snapshot before starting an upgrade. A synced journal outside SQLite records the recovery point and the migration in progress. A failed or interrupted batch blocks startup until an operator restores into a different volume. Swapping back to an older binary can only work if its schema and application version are compatible. Docker and Portainer remain responsible for image changes. [Ecto migration behavior](https://ecto-sql.hexdocs.pm/Ecto.Adapter.Migration.html) · [Compose readiness](https://docs.docker.com/compose/how-tos/startup-order/)

The GHCR workflow labels the version and source revision. The release also embeds its revision in recovery metadata. Keep the published image digest for incident recovery. The workflow runs the recovery suites on native Linux AMD64 and ARM64 runners before publishing one version tag that contains both images. Additional attestations, signed releases, and unattended updates are outside the verified deployment path. [Docker multi-platform builds](https://docs.docker.com/build/building/multi-platform/) · [Docker provenance and SBOM](https://docs.docker.com/build/metadata/attestations/)

## Restore and isolation

Recovery validates the two backup files in isolation, checks the restored migration list against the selected release, and stages a new database on the target volume. It publishes only into an empty database location so the former installation stays intact. Recovery invalidates sessions and one-time links and clears historical dispatch work before the database becomes live. Future tracking and new assessments can resume under the configured policies. [Litestream restore](https://litestream.io/reference/restore/)

The supported restore requires the original `SECRET_KEY_BASE` to authenticate the manifest and decrypt provider credentials. Store deployment secrets separately from the backups. Off-host tools can encrypt the recovery directory under independent recovery keys. [GitLab recovery requirements](https://docs.gitlab.com/administration/backup_restore/restore_gitlab/)

The [operator recovery drill](../maintenance.md#boot-an-isolated-recovery-drill) boots the restored app with loopback-only networking so it can answer readiness checks without reaching carriers, push services or paid APIs. [Docker none network driver](https://docs.docker.com/engine/network/drivers/none/)

## Verification

The image workflow runs disposable Docker projects to test recovery and inject failures before publishing. The suites send `SIGKILL` at SQLite, filesystem and migration boundaries and inspect the resulting on-disk state. The same loopback-only override used for the operator drill isolates restored apps in the suites. Docker process termination leaves the host kernel and its page cache running, so host power loss requires separate testing. [Results and reproduction commands](recovery-verification.md)
