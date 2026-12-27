# 🏠 Legendary Home Autopatching

> Nightly Docker Compose image updates + Debian OS patching, with Telegram alerts.

Automatically keeps your home server's Docker containers and Debian OS up to date.
Every night at 04:00, it scans your Compose projects, checks for newer patch
versions, applies them safely, and sends you a Telegram notification.

```mermaid
flowchart TD
    subgraph Server["🏠 Your Server - Every Night at 04:00"]
        Timer["⏰ systemd Timer<br/>04:00 daily"] --> DockerStage
        DockerStage["🐳 Docker Stage<br/>docker-compose-patch"] --> OSStage
        OSStage["📦 OS Stage<br/>apt-get update & upgrade"]
    end

    DockerStage --> Discover
    subgraph Discover["1️⃣ Discover Projects"]
        A["Scan /home/mandalorian/<br/>for docker-compose*.yml"] --> B["Check registry<br/>for newer tags"]
    end

    DockerStage --> Patch
    subgraph Patch["2️⃣ Patch Safely"]
        C["Backup compose + .env files"] --> D["Update image tags"]
        D --> E["Pull & restart containers"]
        E --> F["Wait 60s & verify<br/>all stay running"]
        F --> G["❌ Fail? → Rollback<br/>to digest-pinned images"]
    end

    DockerStage --> Report
    subgraph Report["3️⃣ Notify via Telegram"]
        H["✅ Success"] --> Telegram
        I["❌ Failure"] --> Telegram
        J["⏭️ Skipped<br/>(no digest)"] --> Telegram
    end

    OSStage --> K["apt-get upgrade -y"]
    K --> L["Reboot if needed<br/>(after 1 min delay)"]
```

## 🚀 Quick Start

```bash
# 1. Download the latest release
curl -sL "https://github.com/texano00/legendary-home-autopatching/releases/latest/download/debian-fleet-patching-$(curl -s https://api.github.com/repos/texano00/legendary-home-autopatching/releases/latest | grep '"tag_name":' | cut -d'"' -f4).zip" -o /tmp/fleet-patch.zip
unzip -q /tmp/fleet-patch.zip -d /tmp/fleet-patch
cd /tmp/fleet-patch/debian-fleet-patching-*/

# 2. Install
sudo ./install.sh

# 3. Configure your Telegram bot
sudo nano /etc/telegram-alert.conf      # fill TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID

# 4. Dry run — see what would be updated
sudo /usr/local/sbin/docker-compose-patch --dry-run

# 5. Enable nightly scheduling
sudo systemctl enable --now fleet-maintenance.timer
sudo systemctl enable --now weekly-patch-report.timer
```

## 📱 Telegram Notifications

### Per-project (nightly)

| ✅ Success | ❌ Failure | ⏭️ Skipped |
|------------|-----------|------------|
| `DOCKER COMPOSE PATCH SUCCESS`<br/>PROJECT: immich-app<br/>IMAGE CHANGES: v1.120.0→v1.120.1 | `DOCKER COMPOSE PATCH FAILURE`<br/>PROJECT: immich-face-to-album<br/>DETAIL: variable INSTANCE_NAME missing | `DOCKER COMPOSE PATCH SKIPPED`<br/>PROJECT: some-app<br/>REASON: no local RepoDigest |

### Systemd failure (unit crash)

```
🚨 SYSTEMD UNIT FAILURE
UNIT: fleet-maintenance
RESULT: exit-code
EXIT STATUS: 1
--- LAST LOG LINES ---
...
```

### Weekly summary (Sunday)

```
📊 WEEKLY PATCH REPORT
🔄 maintenance: 3 run(s), 2 ok, 1 failed
🐳 docker: 6 updated, 2 failed, 3 skipped, 33 not running
📦 os: 3 packages upgraded, 1 reboot(s)
```

## 📖 How It Works

### Discovery
Every directory under `/home/mandalorian/` containing a `docker-compose*.yml`
is treated as a **project**. The script finds all matching Compose files,
checks which ones have running containers (skips stopped stacks), and reads
image tags — both literal (`image: repo:v1.2.3`) and env-var driven
(`image: repo:${VERSION}` with `.env`).

### Patching
For each project with updateable images:

1. **Backs up** the original Compose and `.env` files
2. **Creates a rollback override** pinned to current image digests
3. **Queries the registry** with `skopeo` for newer patch versions
   (same `major.minor`, higher `patch`)
4. **Applies** the new tags to the Compose or `.env` file
5. **Validates** the config with `docker compose config`
6. **Pulls** new images, restarts containers, waits 60s to confirm stability
7. **On failure:** restores originals and falls back to digest-pinned images

### OS Updates
After Docker patching, `apt-get update && apt-get upgrade -y` runs. If a
kernel update requires a reboot, it's scheduled 1 minute later.

## ⚙️ Configuration

Edit `/etc/default/docker-patch`:

| Setting | Default | What it does |
|---------|---------|-------------|
| `COMPOSE_ROOT` | `/home/mandalorian` | Where to look for Compose projects |
| `EXCLUDE_PATHS` | `bin` | Directories to skip (space-separated) |
| `EXCLUDE_FILE_PATTERNS` | _(empty)_ | Compose filenames to ignore |
| `ENV_FILES` | `.env` | Env files with `${VARIABLE}` image tags |
| `ONLY_RUNNING_PROJECTS` | `1` | Only patch stacks with running containers |
| `HEALTH_POLICY` | `running` | `running` or `strict` (requires healthchecks) |
| `STABLE_SECONDS` | `60` | How long containers must stay up after patching |
| `HEALTH_TIMEOUT` | `180` | Max wait time for container verification |
| `OS_REBOOT_IF_REQUIRED` | `1` | Auto-reboot after kernel update |
| `OS_REBOOT_DELAY_MINUTES` | `1` | Delay before reboot |
| `SKOPEO_AUTHFILE` | `/root/.docker/config.json` | Registry auth for private images |
| `TAG_CACHE_TTL` | `21600` | Cache registry tags for 6h |
| `TELEGRAM_CONF` | `/etc/telegram-alert.conf` | Telegram credentials file |
| `KEEP_BACKUPS_DAYS` | `30` | How long to keep rollback backups |

## 🖥️ Proxmox Support

For **Proxmox VE hosts**, a separate script is included (run as root, no `sudo` needed):

```bash
install -m 0750 scripts/proxmox-maintenance /usr/local/sbin/proxmox-maintenance
install -m 0644 systemd/proxmox-maintenance.* /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now proxmox-maintenance.timer
```

It uses `apt-get dist-upgrade`, counts running VMs, and uses a **15-minute**
reboot delay so you can migrate guests.

## ⬆️ Upgrading

```bash
# Download and install the latest release (same as Quick Start)
curl -sL "https://github.com/texano00/legendary-home-autopatching/releases/latest/download/debian-fleet-patching-$(curl -s https://api.github.com/repos/texano00/legendary-home-autopatching/releases/latest | grep '"tag_name":' | cut -d'"' -f4).zip" -o /tmp/fleet-patch.zip
unzip -q /tmp/fleet-patch.zip -d /tmp/fleet-patch
cd /tmp/fleet-patch/debian-fleet-patching-*/
sudo ./install.sh

# Or install a specific version
curl -sL "https://github.com/texano00/legendary-home-autopatching/releases/download/v1.2.0/debian-fleet-patching-v1.2.0.zip" -o /tmp/fleet-patch.zip
```

## 📋 Verify Everything

```bash
/usr/local/sbin/docker-compose-patch --version
sudo /usr/local/sbin/docker-compose-patch --dry-run
sudo systemctl status fleet-maintenance.timer
sudo systemctl start fleet-maintenance.service   # manual run
journalctl -u fleet-maintenance.service -n 50 --no-pager
```

## 🧪 Testing

```bash
# Dry-run with a copy of your tree (no changes, no Docker calls)
COMPOSE_ROOT=/path/to/copy CONFIG=/dev/null STATE_ROOT=/tmp/dcp-state \
  LOCK_FILE=/tmp/dcp.lock ./scripts/docker-compose-patch --dry-run

# Test Telegram
sudo /usr/local/sbin/weekly-patch-report --test
```

## 📁 File Layout

```
/usr/local/sbin/
├── docker-compose-patch     # Docker image updater
├── nightly-maintenance      # Docker + OS orchestration
├── daily-maintenance        # apt-get upgrade + reboot
├── proxmox-maintenance      # Proxmox OS updater
├── weekly-patch-report      # Sunday summary
├── telegram-alert           # Systemd failure alerts
└── docker-patch-upgrade     # Self-updater

/etc/systemd/system/
├── fleet-maintenance.service/timer   # Nightly Docker + OS
├── proxmox-maintenance.service/timer # Proxmox patching
├── weekly-patch-report.service/timer # Sunday report
└── telegram-alert@.service           # Failure alerts
```

## ⚠️ Important Notes

- **Only patch versions** are updated (`1.2.3 → 1.2.4`), never major/minor jumps
- **Rollback is safe** — original files are backed up and digest-pinned images
  are used for recovery
- **Data migrations** are not rolled back — back up databases separately
- **Dry-run first!** Always run `--dry-run` before enabling the timer
- **Private images** need a local pull first so a digest exists for rollback
