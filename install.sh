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
install -m 0750 scripts/daily-maintenance /usr/local/sbin/daily-maintenance
install -m 0750 scripts/nightly-maintenance /usr/local/sbin/nightly-maintenance
install -m 0750 scripts/proxmox-maintenance /usr/local/sbin/proxmox-maintenance
install -m 0750 scripts/weekly-patch-report /usr/local/sbin/weekly-patch-report
install -m 0750 scripts/telegram-alert /usr/local/sbin/telegram-alert
install -m 0750 scripts/upgrade /usr/local/sbin/docker-patch-upgrade
install -m 0644 VERSION /usr/local/share/debian-fleet-patching/VERSION
install -m 0644 systemd/* /etc/systemd/system/
if [[ ! -e /etc/default/docker-patch ]]; then
  install -m 0644 docker-patch.conf /etc/default/docker-patch
fi

# Read the settings that affect what install.sh reports (unset config values
# keep their defaults, an explicitly empty OS_MAINTENANCE_SCRIPT disables the
# OS stage).
TELEGRAM_CONF="/etc/telegram-alert.conf"
OS_MAINTENANCE_SCRIPT="/usr/local/sbin/daily-maintenance"
if [[ -r /etc/default/docker-patch ]]; then
  while IFS='|' read -r configured_telegram configured_os; do
    if [[ "$configured_telegram" != "<unset>" && -n "$configured_telegram" ]]; then
      TELEGRAM_CONF="$configured_telegram"
    fi
    if [[ "$configured_os" != "<unset>" ]]; then
      OS_MAINTENANCE_SCRIPT="$configured_os"
    fi
  done < <(
    set +u
    # shellcheck disable=SC1090
    . /etc/default/docker-patch >/dev/null 2>&1
    printf '%s|%s\n' "${TELEGRAM_CONF-<unset>}" "${OS_MAINTENANCE_SCRIPT-<unset>}"
  )
fi
if [[ ! -e "$TELEGRAM_CONF" ]]; then
  install -d -m 0755 "$(dirname "$TELEGRAM_CONF")"
  install -m 0600 telegram-alert.conf.example "$TELEGRAM_CONF"
  echo "Created ${TELEGRAM_CONF} from telegram-alert.conf.example (mode 0600)."
fi

telegram_ready=0
if [[ -r "$TELEGRAM_CONF" ]]; then
  telegram_ready="$(
    set +u
    # shellcheck disable=SC1090
    . "$TELEGRAM_CONF" >/dev/null 2>&1 || { echo 0; exit 0; }
    if [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]]; then echo 1; else echo 0; fi
  )"
fi

if [[ -z "$OS_MAINTENANCE_SCRIPT" ]]; then
  echo "OS maintenance stage disabled (OS_MAINTENANCE_SCRIPT is empty): Docker patching only."
elif [[ -x "$OS_MAINTENANCE_SCRIPT" ]]; then
  echo "OS maintenance stage: ${OS_MAINTENANCE_SCRIPT}"
else
  echo "WARNING: OS updater ${OS_MAINTENANCE_SCRIPT} not found."
  echo "         Point OS_MAINTENANCE_SCRIPT at it, leave it empty for Docker-only runs,"
  echo "         or set OS_MAINTENANCE_REQUIRED=1 to fail the nightly run instead of skipping."
fi
if (( telegram_ready )); then
  echo "Telegram credentials found in ${TELEGRAM_CONF}."
else
  echo "ACTION REQUIRED: fill TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID in ${TELEGRAM_CONF}."
  echo "                 TELEGRAM_SERVER_NAME already defaults to this host's name."
  echo "Test it with: sudo /usr/local/sbin/weekly-patch-report --test"
fi

systemctl daemon-reload || echo "WARNING: systemctl daemon-reload failed; reload units manually."
echo
echo "Installed debian-fleet-patching $(tr -d '[:space:]' < VERSION 2>/dev/null || echo unknown)."
echo "Review /etc/default/docker-patch and ${TELEGRAM_CONF}."
echo "Run dry-run: sudo /usr/local/sbin/docker-compose-patch --dry-run"
echo "Upgrade later with: sudo /usr/local/sbin/docker-patch-upgrade"
echo "Do not enable the timer until dry-run output has been reviewed."
