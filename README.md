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
- Only projects with running containers are patched (`ONLY_RUNNING_PROJECTS=1`)
- Env files read for `${VARIABLE}` image tags: `.env` in each project directory
  (`ENV_FILES`)
- File-level exclusions (`EXCLUDE_FILE_PATTERNS`): none by default
- Excluded directory names: `.git`, `node_modules`, `vendor`, `data`, `database`,
  `databases`, `volume`, `volumes`, `backup`, `backups`, `cache`, `caches`,
  `logs`, `lost+found`
- Excluded directory trees (`EXCLUDE_PATHS`): `<COMPOSE_ROOT>/bin` by default,
  i.e. `/home/mandalorian/bin` with the default root
- Docker patch window: daily, starting at 04:00 Europe/Rome
- OS maintenance: runs after Docker maintenance completes
- Weekly summary report: Sunday 08:00 Europe/Rome
- Health policy: `running` — containers must stay up for 60 s (`HEALTH_POLICY`,
  `STABLE_SECONDS`)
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
   `docker-compose-old.yml` or `docker-compose.prod.yml` next to
   `docker-compose.yml`) must be excluded with
   `EXCLUDE_FILE_PATTERNS="docker-compose-old.* docker-compose.prod.*"`,
   otherwise they are merged and `docker compose config` usually rejects the
   result. A failed validation is reported in the alert together with the
   Compose file list.
5. `--dry-run` logs the exact file list of every discovered project, so the
   discovery result can be verified before anything is changed.
6. With `ONLY_RUNNING_PROJECTS=1` (default) a project is only considered when
   `docker compose ps --status running` returns at least one container. Stopped
   stacks are logged as `IGNORE project=...` and counted separately (they are
   not failures). Use `--include-stopped` or `ONLY_RUNNING_PROJECTS=0` to patch
   stopped stacks as well.
7. `EXCLUDE_PATHS` skips whole directory trees and everything below them.
   Entries are absolute paths, or relative to `COMPOSE_ROOT`, and the default is
   `${COMPOSE_ROOT}/bin` (`/home/mandalorian/bin`). Set it to an empty string to
   scan everything, or list several paths separated by spaces.

## Image tags driven by `.env`

Many stacks keep the version outside the Compose file, for example Immich:

```yaml
services:
  immich-server:
    image: ghcr.io/immich-app/immich-server:${IMMICH_VERSION:-release}
```

```bash
# .env
IMMICH_VERSION=v3.0.3
```

For these projects the bump is applied to the env file, not the Compose file:

1. `.env` (or every name listed in `ENV_FILES`) is discovered per project and
   logged as `env_files=…`;
2. the tag is resolved exactly like docker compose does, so `v3.0.3` is checked
   against `ghcr.io/immich-app/immich-server`;
3. when a newer patch exists for *every* repository using that variable, the
   variable is rewritten in place (`IMMICH_VERSION=v3.0.4`) with the previous
   value kept as a `# Previous (…)` comment;
4. `docker compose pull` / `up -d` run with the same project directory, so
   compose reads the updated `.env` automatically — no `--env-file` juggling.

The env file is backed up and restored exactly like the Compose files, so a
rollback puts the old version back.

Supported and skipped cases:

- supported: one variable per image reference, a plain `vX.Y.Z` / `X.Y.Z` value,
  quoted or unquoted, `export` prefixes;
- skipped: several variables in one reference (`${A}-${B}`), values that do not
  resolve to a pinned semver (`release`, `latest`, `-cuda` suffixes), variables
  defined only in the shell environment, and variables whose repositories do not
  all publish the same newer patch tag.

Set `ENV_FILES=""` to disable env handling and only patch literal tags.

### Why a run can take a while

Every unique repository is listed once per run with `skopeo list-tags`. Big
registries are slow to enumerate: `ghcr.io/immich-app/immich-server` publishes
more than 1000 tags, so a single listing needs several paginated API calls (tens
of seconds), and Immich needs it for both `immich-server` and
`immich-machine-learning`. The progress is logged:

```
[..] querying registry tags for ghcr.io/immich-app/immich-server (large repositories can take up to 120s)
[..] ghcr.io/immich-app/immich-server: 1180 tags in 34.2s
```

Results are cached in `/var/lib/docker-compose-patch/tagcache` for
`TAG_CACHE_TTL` (6 hours), so repeated dry runs and the nightly run reuse them,
and a single listing is bounded by `SKOPEO_TIMEOUT`. Projects under directories
in `EXCLUDE_PATHS` and projects without running containers are never queried.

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
   skips that project's update and lists it in a single summary Telegram message
   at the end of the run, together with the reason and the offending image.
   Pulling the image once on the host (`docker pull <image>`) makes the project
   eligible again.
6. Verification after every deployment: with `HEALTH_POLICY=running` (default)
   every container must be `running` and must stay running for
   `STABLE_SECONDS` (default 60). Healthchecks are ignored, so stacks without a
   healthcheck are supported. With `HEALTH_POLICY=strict` every container must
   additionally expose a healthcheck reporting `healthy`.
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
11. The fleet timer runs the Docker stage first and then the OS stage configured
    in `OS_MAINTENANCE_SCRIPT` (default `/usr/local/sbin/daily-maintenance`).
    The bundled `daily-maintenance` runs `apt-get update`, then
    `apt-get upgrade -y`, and schedules a reboot when `/var/run/reboot-required`
    exists (`OS_REBOOT_IF_REQUIRED`, deferred by `OS_REBOOT_DELAY_MINUTES`).
    Leave it empty for Docker-only runs. A missing OS script is skipped with a
    warning unless `OS_MAINTENANCE_REQUIRED="1"`. If you keep the old
    standalone `daily-maintenance.timer`, disable it to avoid duplicate OS patch
    runs.
12. Running `docker compose up` as root on files owned by another user lets that
    user influence what root deploys. Keep project directories writable only by
    trusted users.

## Prerequisites

- Debian 13 (Trixie)
- Docker Engine and `docker compose` plugin v2.24 or newer (uses
  `docker compose config --format json`)
- `skopeo`, `curl`, `python3` and `python3-yaml`
- Outbound HTTPS access to Telegram and container registries
- The bundled OS update script (`/usr/local/sbin/daily-maintenance`) if you want
  the nightly unit to patch the OS as well; it runs `apt-get update` followed by
  `apt-get upgrade -y` and manages a reboot when the system needs one (see
  `OS_MAINTENANCE_SCRIPT`, `OS_REBOOT_IF_REQUIRED`, `OS_REBOOT_DELAY_MINUTES`)
- A Telegram bot token and chat id. They live in `/etc/telegram-alert.conf`
  (`TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `TELEGRAM_SERVER_NAME`); `install.sh`
  creates that file with mode `0600` from `telegram-alert.conf.example` when it
  does not exist yet. Only the token and the chat id need to be filled in —
  `TELEGRAM_SERVER_NAME` is prefilled with the host name and can stay as is
- A local RepoDigest for every deployed image (the image must have been pulled
  at least once on this host)

## Download the bundle with `gh`

The repository is private, so the release archives are only reachable with an
authenticated client. On the server, log in once:

```bash
sudo apt install -y gh          # or the official GitHub CLI repository
gh auth login                   # HTTPS + browser device code, or paste a token
```

Confirm the session before downloading:

```bash
gh auth status                  # must print: Logged in to github.com account texano00
gh repo view texano00/legendary-home-autopatching --json name   # must succeed
```

> **`release not found` means “not authenticated”.** The repository is private,
> so an unauthenticated `gh` receives a `404` and reports it as a missing
> release. Re-run `gh auth login` on that host (or export `GH_TOKEN`, see below)
> instead of looking for a different tag.

Then download and extract the latest release:

```bash
release_dir=/tmp/debian-fleet-patching
mkdir -p "$release_dir"
gh release download \
  --repo texano00/legendary-home-autopatching \
  --pattern '*.zip' \
  --dir "$release_dir"
unzip -q "$release_dir"/debian-fleet-patching-*.zip -d "$release_dir"
cd "$release_dir"/debian-fleet-patching-*/
```

Useful variants:

```bash
# specific version instead of the latest one
gh release download --repo texano00/legendary-home-autopatching \
  --tag v1.1.0 --pattern '*.zip' --dir /tmp/debian-fleet-patching

# list available versions
gh release list --repo texano00/legendary-home-autopatching

# non-interactive hosts: reuse the token of an already authenticated host
gh auth token                 # run this on the logged-in host and copy the value
export GH_TOKEN=ghp_xxx       # then run the download commands on the new host
```

`GH_TOKEN` may be a classic PAT with `repo` scope or a fine-grained token with
`Contents: read` on this repository. The same token also works for the upgrade
command below.

Without `gh`, download the archive from the
[releases page](https://github.com/texano00/legendary-home-autopatching/releases)
in a browser, copy it to the server and extract it.

## Install

From the extracted bundle:

```bash
sudo ./install.sh
```

`install.sh` installs `skopeo jq curl python3 python3-yaml`, the scripts under
`/usr/local/sbin`, the units, the `VERSION` file and — only when it does not
exist yet — `/etc/default/docker-patch`. Set `SKIP_APT=1` to skip the `apt-get`
step (the upgrade command does this).

Equivalent manual installation:

```bash
sudo apt update
sudo apt install -y skopeo jq curl python3 python3-yaml
sudo install -d -m 0755 /usr/local/share/debian-fleet-patching
sudo install -m 0750 scripts/daily-maintenance /usr/local/sbin/daily-maintenance
sudo install -m 0750 scripts/docker-compose-patch /usr/local/sbin/docker-compose-patch
sudo install -m 0750 scripts/nightly-maintenance /usr/local/sbin/nightly-maintenance
sudo install -m 0750 scripts/weekly-patch-report /usr/local/sbin/weekly-patch-report
sudo install -m 0750 scripts/telegram-alert /usr/local/sbin/telegram-alert
sudo install -m 0750 scripts/upgrade /usr/local/sbin/docker-patch-upgrade
sudo install -m 0644 VERSION /usr/local/share/debian-fleet-patching/VERSION
sudo install -m 0644 systemd/* /etc/systemd/system/
sudo install -m 0644 docker-patch.conf /etc/default/docker-patch
sudo systemctl daemon-reload
```

Edit `/etc/default/docker-patch` and `/etc/telegram-alert.conf`.
Then perform a dry run:

```bash
sudo /usr/local/sbin/docker-compose-patch --dry-run
```

### Where the configuration lives, and why

The package writes two different files on purpose:

| File | Mode | Content | Owner |
| --- | --- | --- | --- |
| `/etc/default/docker-patch` | `0644` | non-secret behaviour: discovery root, health policy, retention | this package |
| `/etc/telegram-alert.conf` | `0600` | secret bot token + chat id | shared with your existing `daily-maintenance` |

`/etc/default/docker-patch` follows the Debian convention for service defaults
and is world-readable, so credentials must not go there.
`/etc/telegram-alert.conf` sits directly in `/etc` because it predates this
package: your fleet already uses it for Telegram alerting, and the patching
scripts only *read* it so both toolchains stay in sync. For the same reason it
is **not** part of the release archive as a live file — only the empty template
`telegram-alert.conf.example` ships, because a release must never contain your
token.

Behaviour:

- `install.sh` (and therefore `docker-patch-upgrade`) creates
  `/etc/telegram-alert.conf` from the template with mode `0600` **only when the
  file is missing**, then reports whether the bot token and chat id are filled
  in.
- `TELEGRAM_SERVER_NAME` in the template is `"$(hostname)"`, so the alert header
  shows the machine name without any editing. Edit it only if you want a fixed
  label instead. Empty values fall back to the host name at runtime as well.
- An existing file is never replaced, so upgrades cannot wipe your token.
- The path is configurable with `TELEGRAM_CONF` in `/etc/default/docker-patch`
  (or in the environment) if you keep credentials somewhere else.
- If the file is missing or the values are empty, the patch script logs and
  skips Telegram instead of failing the maintenance run.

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

## Upgrade

A dedicated command is installed as `/usr/local/sbin/docker-patch-upgrade`:

```bash
sudo docker-patch-upgrade                 # upgrade to the latest release
sudo docker-patch-upgrade --dry-run       # only print installed vs target version
sudo docker-patch-upgrade --tag v1.2.0    # install a specific release
sudo docker-patch-upgrade --force         # reinstall the current version
sudo docker-patch-upgrade --keep          # keep the downloaded archive
```

What it does:

1. resolves the target release with `gh` (`GH_TOKEN` works too) — no public URL
   is needed for the private repository;
2. downloads `debian-fleet-patching-<version>.zip` and verifies that the
   archive `VERSION` matches the release tag;
3. runs the bundled `install.sh` with `SKIP_APT=1`, so only the package files
   and units are replaced;
4. lists the settings that differ between your `/etc/default/docker-patch` and
   the new defaults, plus any options missing from your file, ignoring comments
   and ordering.

### Authentication when using `sudo`

`sudo` resets `HOME`, so a `gh auth login` done as your normal user is invisible
to root. The command handles this: when run via `sudo` it reuses the calling
user's `~/.config/gh` if root has no login of its own. Other options:

```bash
# one-off, without touching root's configuration
export GH_TOKEN="$(gh auth token)"
sudo --preserve-env=GH_TOKEN /usr/local/sbin/docker-patch-upgrade

# or log root in once
sudo gh auth login --with-token < <(gh auth token)
```

`/etc/default/docker-patch` and `/etc/telegram-alert.conf` are never
overwritten — copy any new keys from the diff by hand. If the installed version
already matches the target, the command exits without changing anything.

After an upgrade:

```bash
/usr/local/sbin/docker-compose-patch --version
sudo /usr/local/sbin/docker-compose-patch --dry-run
```

Timers do not need to be restarted; unit changes are picked up by the
`systemctl daemon-reload` performed during installation.

Manual equivalent, when `gh` is not installed on the server:

```bash
# download debian-fleet-patching-<version>.zip from the releases page first
unzip -q debian-fleet-patching-<version>.zip
cd debian-fleet-patching-<version> && sudo ./install.sh
```

## Configuration reference (`/etc/default/docker-patch`)

| Key | Default | Purpose |
| --- | --- | --- |
| `COMPOSE_ROOT` | `/home/mandalorian` | Root directory scanned for Compose projects |
| `MAX_DEPTH` | `3` | Directory depth below the root that is scanned |
| `COMPOSE_FILE_PATTERNS` | `compose.yaml compose.yml docker-compose*.yaml docker-compose*.yml` | Globs of discovered Compose files |
| `EXCLUDE_FILE_PATTERNS` | empty | Globs of files to ignore, for example alternate variants |
| `ENV_FILES` | `.env` | Env files (relative to each project) used to resolve and bump `${VARIABLE}` image tags; empty disables |
| `EXCLUDE_DIRS` | `.git node_modules vendor data database ...` | Directory basenames never scanned |
| `EXCLUDE_PATHS` | `${COMPOSE_ROOT}/bin` | Whole directory trees never scanned (absolute or relative to the root, space separated, empty disables) |
| `HEALTH_POLICY` | `running` | `running` = containers must stay up for `STABLE_SECONDS`, healthchecks ignored; `strict` = a `healthy` healthcheck is required too |
| `STABLE_SECONDS` | `60` | Seconds all containers must stay running before a patch is accepted (`0` disables) |
| `ONLY_RUNNING_PROJECTS` | `1` | `1` = only patch projects with running containers, `0` = all discovered projects |
| `HEALTH_TIMEOUT` | `180` | Maximum seconds to wait for verification |
| `HEALTH_INTERVAL` | `5` | Seconds between health polls |
| `SKOPEO_AUTHFILE` | `/root/.docker/config.json` | Registry credentials file for `skopeo` (ignored when it does not exist) |
| `TAG_CACHE_TTL` | `21600` | Cache registry tag listings for this many seconds (`0` disables) |
| `SKOPEO_TIMEOUT` | `120` | Maximum seconds per registry tag listing before the repository is skipped |
| `TELEGRAM_CONF` | `/etc/telegram-alert.conf` | Telegram credentials file used by all alerting scripts |
| `OS_MAINTENANCE_SCRIPT` | `/usr/local/sbin/daily-maintenance` | OS updater run after the Docker stage; empty d
| `OS_REBOOT_IF_REQUIRED` | `1` | `1` = schedule a reboot when `/var/run/reboot-required` exists, `0` = only report it |
| `OS_REBOOT_DELAY_MINUTES` | `1` | Delay before the scheduled reboot so the nightly summary is written first |isables the stage |
| `OS_MAINTENANCE_REQUIRED` | `0` | `1` makes a missing OS updater fail the nightly run instead of skipping it |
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

## Weekly report

`weekly-patch-report` (Sunday 08:00) sends aggregates only — no logs, no
package lists:

```text
📊 WEEKLY PATCH REPORT
debian-websites · 1.6.1 · last 7 days
 (1 scheduled by patching)
🔄 maintenance: 3 run(s), 2 ok, 1 failed
🐳 docker: 6 updated, 2 failed, 3 skipped, 33 not running
📦 os: 3 packages upgraded in 1 apt run(s), 1 reboot(s)
⚠️ failures: failed runs: 1 (last 2026-11-24T04:02)
projects: utils (1), db-mysql (1)
Generated: 2026-11-29 10:53 CET
```
,
including `os_reboots` scheduled by the OS stage) and from
umbers come from the `fleet-maintenance.service` journal of the last
7 days (`Docker patching finished; …` and `Maintenance finished; …` lines) and
from `/var/log/apt/history.log*`. Everything else stays on the host:

```bash
journalctl -u fleet-maintenance.service --since "7 days ago"
/var/log/apt/history.log*
```

`weekly-patch-report --test` sends a two-line smoke test instead. `SINCE_DAYS`
changes the window, `APT_HISTORY_GLOB` and `VERSION_FILE` exist for testing.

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
`VERSION` disagree. `docker-patch-upgrade` on the server installs exactly these
archives.

`ci` runs on every push to `main` and every pull request: `bash -n`, ShellCheck,
compilation of the embedded Python blocks, `VERSION` format validation and
`systemd-analyze verify` for all units.

Commit messages follow Conventional Commits so the generated notes stay useful:
`feat:` (minor), `fix:` (patch), `feat!:` or `BREAKING CHANGE:` (major),
`docs:`, `chore:`, `ci:`.
