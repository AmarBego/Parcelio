# Maintenance design

This document explains the backup and recovery model. The practical commands live in the [maintenance guide](../maintenance.md).

## Database ownership

Only one Parcelio release process may write to a SQLite data volume. The release launcher holds a Linux file lock for its lifetime. Offline restore uses the same lock.

Backup publication and retention use a second lock. This lets normal database writes continue while preventing two maintenance operations from changing the backup store at once.

The data and backup volumes must be local filesystems with working file locks, atomic rename, hard links, and directory sync.

## Creating a recovery point

SQLite runs in WAL mode with foreign keys enabled. Parcelio uses `VACUUM INTO` from a separate read-only connection to create a standalone snapshot. It does not copy the live database and WAL files as a set.

A recovery point contains:

- the SQLite snapshot;
- a versioned JSON manifest;
- a SHA-256 checksum;
- an HMAC made with the deployment secret.

Before publication, Parcelio checks the database, foreign keys, checksum, and manifest. It syncs the staged files, renames the complete directory into place, and syncs the parent directory.

Daily, weekly, and monthly retention runs only after a successful backup. Pre-upgrade recovery points are kept separately. An off-host backup tool can take a shared lock while copying a complete point to staging.

The backup volume protects against loss of the data volume. It does not protect against loss of the whole host; that requires an off-host copy.

## Migrations

A migration batch can fail after an earlier migration has committed. Parcelio therefore checks the migration history before starting the web server or workers.

Before applying pending migrations, it:

1. confirms the database history is a valid prefix of the release history;
2. creates and verifies a protected recovery point;
3. writes a journal outside SQLite with the recovery point and current migration.

If the batch is interrupted, the next startup stops and asks the operator to recover into another volume. Starting an older image against the migrated volume is not a rollback.

Release images record their version and source revision. The recovery manifest records both when available. Keep the image tag or digest with off-host backups.

## Restore

Restore verifies the backup before touching the destination. It checks the manifest, checksum, SQLite integrity, foreign keys, and migration compatibility.

The restored database is staged and then published only to an empty target. The old installation remains untouched.

Before the restored database becomes live, Parcelio invalidates sessions and one-time links and clears queued work that should not be replayed. Future tracking and notification work starts normally.

The original `SECRET_KEY_BASE` is required to authenticate the manifest and decrypt provider credentials. Store it separately from the recovery point.

An isolated recovery drill starts the restored app without external network access. This prevents it from contacting carriers, push services, or paid APIs while an operator inspects the data.

## Verification

Release checks exercise backup, restore, retention, and interrupted migrations in disposable Docker projects. They stop processes at selected SQLite and filesystem boundaries and inspect the resulting state.

These tests cover process failure on a running host. They do not simulate loss of the host kernel, storage controller, or power. See [Recovery verification](recovery-verification.md) for the recorded results and reproduction commands.
