# Debian Trixie Docker + OS patching automation

This package adds nightly Docker Compose patching before the existing Debian OS
maintenance, plus a combined weekly Telegram report.

## Defaults

- Compose discovery root: `/home/mandalorian`
- Discovery depth: 3 directory levels below the root
- Compose file globs (matched per directory): `compose.yaml`, `compose.yml`,
  `docker-compose*.yaml`, `docker-compose*.yml`
- One project per directory. When a directory contains several matching files
  they are merged into one project as an overlay chain, base file first,
  remaining files alphabetically after it (`-f base -f overlay ...`)
- File-level exclusions (`EXCLUDE_FILE_PATTERNS`): none by default
- Excluded directory names: `.git`, `node_modules`, `vendor`, `data`, `database`,
  `databases`, `volume`, `volumes`, `backup`, `backups`, `cache`, `caches`,
  `logs`, `lost+found`
- Docker patch window: daily, starting at 04:00 Europe/Rome
- OS maintenance: runs after Docker maintenance completes
- Weekly combined report: Sunday 08:00 Europe/Rome
- Health policy: `strict` (see `HEALTH_POLICY`)
- Backup retention: 30 days (`KEEP_BACKUPS_DAYS`)

## Compose autodiscovery

Any file whose name matches `COMPOSE_FILE_PATTERNS` is picked up, so
`docker-compose.yml`, `docker-compose.override.yml`,
`docker-compose.backup.yml` and so on are all discovered automatically.

Rules:

1. Only files ending in `.yaml` or `.yml` are considered.
2. All matching files in the same directory form a single project and are
   passed to every `docker compose` call as `-f file1 -f file2 ...`.
3. Order is base file first (`compose.yaml`, `compose.yml`,
   `docker-compose.yaml`, `docker-compose.yml`) and then the remaining files
   alphabetically, which is how Docker overwrites earlier files with later
   ones.
4. Files that are alternative variants rather than overlays (for example
   `docker-compose.prod.yml` beside `docker-compose.yml`) must be excluded with
   `EXCLUDE_FILE_PATTERNS="docker-compose.prod.*"`, otherwise they are merged.
5. `--dry-run` logs the exact file list of every discovered project, so the
   discovery result can be verified before anything is changed.

## Important behavior and limitations

1. Only explicit, literal image tags in Compose `image:` lines with stable
   `major.minor.patch` tags are candidates. `latest`, floating tags, variables,
   digests, prereleases, build-only services and non-semver tags are skipped.
2. The registry is queried with `skopeo list-tags`. Registry authentication must
   be available to root (for example in `/root/.docker/config.json`).
3. Only a higher patch number with the same major and minor is selected.
4. The original image line is retained as a timestamped YAML comment.
5. Before changing a project, the script requires a local RepoDigest for every
   configured service image. Rollback uses a generated Compose override pinned
   to those original digests. If it cannot establish this rollback point, it
   skips that project's update.
6. Health verification runs after every deployment. With `HEALTH_POLICY=strict`
   every container must be running and report a `healthy` healthcheck;
   containers without a healthcheck cause a rollback. With
   `HEALTH_POLICY=running` containers must be running and any healthcheck that
   exists must report `healthy`.
7. Rollback cannot undo application-level data migrations or changes written
   to persistent volumes. Back up databases and important volumes separately.
8. Every Compose file found in a project directory is merged as an overlay
   chain (see Compose autodiscovery). The package never edits `.env` files and
   never changes Compose profiles or `--env-file` options; if a deployment
   depends on those, adapt it before enabling the timer.
9. Docker image registries do not universally guarantee immutable version
   tags. Digest-pinned rollback protects the image selection, but not data
   migrations or external dependencies.
10. Run the included dry-run first and inspect the proposed updates before
    enabling automatic deployment.
11. The fleet timer runs the Docker stage first and then invokes the existing
    `/usr/local/sbin/daily-maintenance`. Keep that OS script in place. Its old
    standalone `daily-maintenance.timer` should be disabled to prevent duplicate
    OS patch runs.
12. Running `docker compose up` as root on files owned by another user lets that
    user influence what root deploys. Keep project directories writable only by
    trusted users.

## Prerequisites

- Debian 13 (Trixie)
- Docker Engine and `docker compose` plugin v2.24 or newer (uses
  `docker compose config --format json`)
- `skopeo`, `curl`, `python3` and `python3-yaml`
- Existing `/usr/local/sbin/daily-maintenance` OS update script
- Existing `/etc/telegram-alert.conf` with:
  `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `TELEGRAM_SERVER_NAME`
- Outbound HTTPS access to Telegram and container registries
- A local RepoDigest for every deployed image (the image must have been pulled
  at least once on this host)

## Install

Download `debian-fleet-patching-<version>.zip` (or `.tar.gz`) from the
[releases page](https://github.com/texano00/legendary-home-autopatching/releases),
copy it to the server, extract it, then:

```bash
sudo apt update
sudo apt install -y skopeo jq curl python3 python3-yaml
sudo install -m 0750 scripts/docker-compose-patch /usr/local/sbin/docker-compose-patch
sudo install -m 0750 scripts/nightly-maintenance /usr/local/sbin/nightly-maintenance
sudo install -m 0750 scripts/weekly-patch-report /usr/local/sbin/weekly-patch-report
sudo install -m 0750 scripts/telegram-alert /usr/local/sbin/telegram-alert
sudo install -m 0644 systemd/* /etc/systemd/system/
sudo install -m 0644 docker-patch.conf /etc/default/docker-patch
sudo systemctl daemon-reload
```

Or run `sudo ./install.sh`, which performs the same steps and keeps an existing
`/etc/default/docker-patch` untouched.

Edit `/etc/default/docker-patch` and `/etc/telegram-alert.conf`.
Then perform a dry run:

```bash
sudo /usr/local/sbin/docker-compose-patch --dry-run
```

Inspect the output carefully. Then test Telegram:

```bash
sudo /usr/local/sbin/weekly-patch-report --test
```

To rehearse discovery against a copy of the tree without touching system state,
run the script from the extracted package with overrides:

```bash
COMPOSE_ROOT=/path/to/copy CONFIG=/dev/null STATE_ROOT=/tmp/dcp-state \
  LOCK_FILE=/tmp/dcp.lock ./scripts/docker-compose-patch --dry-run
```

Enable scheduling:

```bash
sudo systemctl disable --now daily-maintenance.timer 2>/dev/null || true
sudo systemctl disable --now apt-daily-upgrade.timer
sudo systemctl enable --now fleet-maintenance.timer
sudo systemctl enable --now weekly-patch-report.timer
```

`apt-daily.timer` may remain enabled for repository metadata refreshes. The
separate `apt-daily-upgrade.timer` is disabled to avoid an independent
unattended upgrade competing with the orchestrated OS patching.

## Configuration reference (`/etc/default/docker-patch`)

| Key | Default | Purpose |
| --- | --- | --- |
| `COMPOSE_ROOT` | `/home/mandalorian` | Root directory scanned for Compose projects |
| `MAX_DEPTH` | `3` | Directory depth below the root that is scanned |
| `COMPOSE_FILE_PATTERNS` | `compose.yaml compose.yml docker-compose*.yaml docker-compose*.yml` | Globs of discovered Compose files |
| `EXCLUDE_FILE_PATTERNS` | empty | Globs of files to ignore, for example alternate variants |
| `EXCLUDE_DIRS` | `.git node_modules vendor data database ...` | Directory basenames never scanned |
| `HEALTH_POLICY` | `strict` | `strict` requires a healthy healthcheck, `running` accepts containers without one |
| `HEALTH_TIMEOUT` | `180` | Seconds to wait for a deployment to become healthy |
| `HEALTH_INTERVAL` | `5` | Seconds between health polls |
| `SKOPEO_AUTHFILE` | `/root/.docker/config.json` | Registry credentials file for `skopeo` (ignored when it does not exist) |
| `KEEP_BACKUPS_DAYS` | `30` | Backup retention in days, `0` disables pruning |

`STATE_ROOT` and `LOCK_FILE` are only overridden for testing; the defaults are
`/var/lib/docker-compose-patch` and `/run/lock/docker-compose-patch.lock`.

## Verify

```bash
/usr/local/sbin/docker-compose-patch --version
systemctl list-timers --all
systemctl status fleet-maintenance.timer weekly-patch-report.timer
journalctl -u fleet-maintenance.service -n 100 --no-pager
journalctl -u weekly-patch-report.service -n 100 --no-pager
```

Manual production run (not dry-run):

```bash
sudo systemctl start fleet-maintenance.service
```

## Logs and state

- Docker patch state/backups: `/var/lib/docker-compose-patch/`
- Docker patch log: systemd journal for `fleet-maintenance.service`
- Weekly report journal: `weekly-patch-report.service`
- Unit failure alerts: `telegram-alert@<unit>.service`

Keep `/var/lib/docker-compose-patch` and `/var/log/apt` when backing up
maintenance history. Backups older than `KEEP_BACKUPS_DAYS` (default 30) are
pruned automatically after each non-dry-run execution.

## Versioning and releases

`VERSION` in the repository root is the single source of truth and follows
semantic versioning. The installed version reports itself with:

```bash
/usr/local/sbin/docker-compose-patch --version
```

Releases are produced by the `release` GitHub Actions workflow in two ways:

1. Push a tag that matches `VERSION`:

   ```bash
   git tag -a v1.1.0 -m v1.1.0
   git push origin v1.1.0
   ```

2. Or open **Actions → release → Run workflow** and pick `patch`, `minor` or
   `major`. The workflow updates `VERSION`, commits `chore(release): vX.Y.Z`,
   pushes the commit and tag, then publishes.

Every release contains `debian-fleet-patching-<version>.zip` and `.tar.gz` plus
auto-generated release notes. The workflow refuses to publish when the tag and
`VERSION` disagree.

`ci` runs on every push to `main` and every pull request: `bash -n`, ShellCheck,
compilation of the embedded Python blocks, `VERSION` format validation and
`systemd-analyze verify` for all units.

Commit messages follow Conventional Commits so the generated notes stay useful:
`feat:` (minor), `fix:` (patch), `feat!:` or `BREAKING CHANGE:` (major),
`docs:`, `chore:`, `ci:`.
