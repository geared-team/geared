# Encrypted off-site backups

The optional Linux cron job runs daily at 02:15 in the host time zone. It calls the online backup command on `geared`. The backup host checks the archive and encrypts it with [age](https://github.com/FiloSottile/age). It compares the encrypted copy on the mount with the local copy before it publishes the final filename.

## Prepare the keys and storage

1. On a separate recovery machine, create an age identity and its public recipients file.

   ```sh
   umask 077
   age-keygen -o geared.key
   age-keygen -y geared.key > recipients
   ```

2. Keep two protected copies of `geared.key` outside the application host and backup storage.
3. Install only `recipients` at `/etc/geared-backup/recipients` on the backup host. Allow only administrators to change it.
4. Save any external `SECRET_KEY_BASE` separately in a password manager. Geared includes the volume key in the archive only when it manages the key itself.
5. Mount storage from a separate site at `/mnt/vault`. Create the private `geared` directory only on the mounted storage.
6. Give the job account access only to the required storage directory. Keep mount credentials in the host credential store.
7. Enable protected snapshots and a retention policy at the storage provider. The job never removes old backups.

Use private local temporary storage on the source and backup host. The source needs space for the dump and archive. The host needs space for the archive and its encrypted copy. A forced shutdown can leave temporary files behind.

## Run and schedule the job

Install Bash, age, OpenSSL, gzip, tar, cmp, util-linux and Docker Compose on the Linux backup host. Use the deployment directory and the same Compose project settings as the running service. Treat access to the Docker socket as administrator access.

```sh
cd /opt/geared
mountpoint -q /mnt/vault && scripts/offsite-backup.sh /mnt/vault/geared /etc/geared-backup/recipients compose
```

The command prints the final path on success. For a local release, replace `compose` with the absolute release directory. The release needs the same database and key settings as the server.

1. Verify the first backup on the recovery machine.
2. Add the contents of [the cron file](../scripts/offsite-backup.cron) to the job account's crontab with `crontab -e`. Adjust the paths first.
3. Alert on a nonzero exit or no new `.tar.gz.age` file in 26 hours. Ignore unfinished `.partial.*` files.
4. Repeat the restore check monthly and after key changes. Keep old keys until all corresponding backups expire.

## Back up a Fly app

Run the job on a separate host with the Fly CLI and SSH access to a running Machine. Supply a scoped Fly token through the job's secret manager as `FLY_API_TOKEN`. Keep credentials out of command arguments, cron files and logs. Save the original Fly `SECRET_KEY_BASE` separately.

```sh
export FLY_APP=your-app
mountpoint -q /mnt/vault && scripts/offsite-backup.sh /mnt/vault/geared /etc/geared-backup/recipients fly
```

The job uses SSH without a terminal to run the backup as `nobody` in `/app`. It copies the archive over SSH before encryption. Test the command and verify the result before scheduling it. Set `FLY_APP` in the job environment and replace `compose` with `fly` in the cron entry.

## Verify a restore

Use an isolated recovery machine and a trusted backup. Anyone with the public key can encrypt a replacement archive. PostgreSQL can execute code from a dump during restore.

Use a matching Geared release and PostgreSQL 17 tools on the search path. Run as a non-root user. Set `backup` to the path of the retrieved encrypted file. For an external application key, set `SECRET_KEY_BASE_FILE` to the original private key file. For a bundled key, unset both `SECRET_KEY_BASE` and `SECRET_KEY_BASE_FILE`.

```sh
scripts/verify-offsite-backup.sh "$backup" /secure/geared.key /opt/geared-release
```

The script decrypts the entire file before restore. It starts a temporary PostgreSQL cluster on loopback with a random password. Geared checks the key and dump checksum during restore. Compare the migration count with the source at backup time. The script stops the cluster and removes its files on exit.

## Recover a bundled Compose database

Use a fresh Compose project with empty volumes. Unset both `GEARED_DATABASE_URL` and `GEARED_MIGRATION_DATABASE_URL` in the recovery project. Start only the database. For an external key, supply the original key to both `migrate` and `geared` through the deployment's secret settings.

```sh
(
  set -eu
  umask 077
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  age -d -i /secure/geared.key -o "$work/archive" "$backup"
  docker compose up -d --wait db
  docker compose run --rm --no-deps -T migrate bin/geared-server restore - < "$work/archive"
  docker compose up -d
)
```

Check the restored instance settings and recent records before you direct traffic to the recovered service.
