# Encrypted off-site backups

The optional Linux cron job runs daily in the host time zone. The default time is 02:15. It calls the online backup command on `geared`. The backup host checks the archive and encrypts it with [age](https://github.com/FiloSottile/age). It compares the encrypted copy on the mount with the local copy before it publishes the final filename.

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

## Install the script on the backup host

Install Bash, age, OpenSSL, gzip, tar, cmp, util-linux and cron on the Linux backup host. For Compose, install Docker Compose and use the same project settings as the running service. Treat access to the Docker socket as administrator access. For a local release, supply the same database and key settings as the server through the host environment.

Release installations do not need a source checkout. Download the [v0.1.0 backup script](https://raw.githubusercontent.com/geared-team/geared/v0.1.0/scripts/offsite-backup.sh) into a private directory. Check its SHA-256 checksum before installation.

```sh
(
  set -eu
  curl -fsSLo offsite-backup.sh https://raw.githubusercontent.com/geared-team/geared/v0.1.0/scripts/offsite-backup.sh
  echo '27128768df8c9510a6f700fb9491aa67c95717ac9c0edefb10cb2fca890afc11  offsite-backup.sh' | sha256sum -c -
  sudo install -o root -g root -m 0755 offsite-backup.sh /usr/local/bin/offsite-backup.sh
)
```

## Generate and install the schedule

1. As a Community administrator, open **Settings > Instance > Backups**.
2. Select Docker Compose or a local release. Set the daily time on the backup host.
3. Enter the Compose project directory or the release directory that contains `bin/geared-server`.
4. Enter the script path, mount point, destination directory and public age recipients file on the host.
5. Select **Generate cron entry**. Review the command and select **Download cron entry**.
6. Transfer `geared-offsite.cron` to the backup host. Run the command after the first five schedule fields as the backup user.

For example, the default job runs this command.

```sh
export PATH=/usr/local/bin:/usr/bin:/bin && cd /opt/geared && mountpoint -q /mnt/vault && flock -n /usr/local/bin/offsite-backup.sh /usr/local/bin/offsite-backup.sh /mnt/vault/geared /etc/geared-backup/recipients compose
```

The mount check prevents a local copy if the mount is absent. The lock prevents overlapping jobs that use the same script. The command prints the final path on success.

1. Verify the first backup on the recovery machine.
2. Run `crontab -e` as the backup user. Append the downloaded line and save it. Keep the other jobs.
3. Check the installed schedule with `crontab -l`. Replace the old line when you change the schedule.
4. Alert on a nonzero exit or no new `.tar.gz.age` file in 26 hours. Ignore unfinished `.partial.*` files.
5. Repeat the restore check monthly and after key changes. Keep old keys until all corresponding backups expire.

Geared does not save the form, inspect host files or schedule jobs. Use absolute paths of up to 140 characters. Use only ASCII letters, digits, dots, underscores, hyphens and slash separators. Avoid symbolic links and directories that other users can change. Keep all credentials and private keys outside the form and crontab.

## Back up a Fly app

Run the job on a separate host with the Fly CLI and SSH access to a running Machine. Supply a scoped Fly token through the job's secret manager as `FLY_API_TOKEN`. Keep credentials out of command arguments, cron files and logs. Save the original Fly `SECRET_KEY_BASE` separately.

```sh
export FLY_APP=your-app
mountpoint -q /mnt/vault && /usr/local/bin/offsite-backup.sh /mnt/vault/geared /etc/geared-backup/recipients fly
```

The job uses SSH without a terminal to run the backup as `nobody` in `/app`. It copies the archive over SSH before encryption. Test the command and verify the result before scheduling it. Set `FLY_APP` in the job environment. Schedule the Fly command manually. The form supports Compose and local releases.

## Verify a restore

See the [isolated recovery rehearsal](offsite-rehearsal.md) for a measured example with synthetic data.

Use an isolated recovery machine and a trusted backup. For a release installation, download the [verification script](https://raw.githubusercontent.com/geared-team/geared/v0.1.0/scripts/verify-offsite-backup.sh) to `scripts/verify-offsite-backup.sh` and make it executable. Anyone with the public key can encrypt a replacement archive. PostgreSQL can execute code from a dump during restore.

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
