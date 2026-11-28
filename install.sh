#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo ./install.sh" >&2
  exit 1
fi

if [[ "${SKIP_APT:-0}" == "1" ]]; then
  echo "SKIP_APT=1: not touching apt, assuming dependencies are installed."
else
  apt-get update
  apt-get install -y skopeo jq curl python3 python3-yaml
fi

install -d -m 0750 /usr/local/sbin
install -d -m 0750 /var/lib/docker-compose-patch
install -d -m 0755 /usr/local/share/debian-fleet-patching
install -m 0750 scripts/docker-compose-patch /usr/local/sbin/docker-compose-patch
install -m 0750 scripts/nightly-maintenance /usr/local/sbin/nightly-maintenance
install -m 0750 scripts/weekly-patch-report /usr/local/sbin/weekly-patch-report
install -m 0750 scripts/telegram-alert /usr/local/sbin/telegram-alert
install -m 0750 scripts/upgrade /usr/local/sbin/docker-patch-upgrade
install -m 0644 VERSION /usr/local/share/debian-fleet-patching/VERSION
install -m 0644 systemd/* /etc/systemd/system/
if [[ ! -e /etc/default/docker-patch ]]; then
  install -m 0644 docker-patch.conf /etc/default/docker-patch
fi

if [[ ! -x /usr/local/sbin/daily-maintenance ]]; then
  echo "WARNING: existing OS updater /usr/local/sbin/daily-maintenance not found."
  echo "Create/verify it before enabling fleet-maintenance.timer."
fi
if [[ ! -r /etc/telegram-alert.conf ]]; then
  echo "WARNING: /etc/telegram-alert.conf not found. Configure Telegram before enabling timers."
fi

systemctl daemon-reload || echo "WARNING: systemctl daemon-reload failed; reload units manually."
echo
echo "Installed debian-fleet-patching $(tr -d '[:space:]' < VERSION 2>/dev/null || echo unknown)."
echo "Review /etc/default/docker-patch and /etc/telegram-alert.conf."
echo "Run dry-run: sudo /usr/local/sbin/docker-compose-patch --dry-run"
echo "Upgrade later with: sudo /usr/local/sbin/docker-patch-upgrade"
echo "Do not enable the timer until dry-run output has been reviewed."
