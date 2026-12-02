#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 09-monitoring-alerting host-setup (root steps)
# Path: deployments/compose-stack/09-monitoring-alerting/host-setup.sh
#
# Usage: sudo bash <stack>/master-deploy.sh host-setup 09-monitoring-alerting
#
# 1. Install mosquitto-clients (tiger-monitor publishes MQTT with it; the monitor no longer runs apt)
# 2. Remove the old root unit /etc/systemd/system/tiger-monitor.service (the deploy now
#    installs the operator's systemd --user unit)
# 3. Enable linger for the operator: systemd --user services keep running after boot and logout
# Idempotent; writes no stamp (master does).
# =====================================================================
set -Eeo pipefail

# host-setup stamp version (lib/host-setup.sh reads this line with sed): bump it when the
# root steps change and existing hosts must re-run them.
# shellcheck disable=SC2034  # read by lib/host-setup.sh
HOST_SETUP_VERSION=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
STACK_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
for _f in log.sh host-setup.sh; do
    [ -f "${STACK_DIR}/lib/${_f}" ] || { echo "[TigerAI ERROR] not found: ${STACK_DIR}/lib/${_f}" >&2; exit 1; }
done
# shellcheck source=../lib/log.sh
source "${STACK_DIR}/lib/log.sh"
# shellcheck source=../lib/host-setup.sh
source "${STACK_DIR}/lib/host-setup.sh"
# shellcheck disable=SC2034  # read by lib/log.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="TigerAI Monitor host-setup"
MOD="09-monitoring-alerting"
MASTER_CMD="sudo bash ${STACK_DIR}/master-deploy.sh host-setup ${MOD}"
# pre-deploy checks that the old unit is gone with the same path.
LEGACY_UNIT="/etc/systemd/system/tiger-monitor.service"

[ $# -eq 0 ] || ERROR "Takes no arguments (got: $*)."
[ "$(id -u)" -eq 0 ] || ERROR "needs root: ${MASTER_CMD}"
OPERATOR="${TIGER_HOST_SETUP_OPERATOR:-${SUDO_USER:-}}"
case "$OPERATOR" in ''|root) ERROR "Cannot tell the operator account (TIGER_HOST_SETUP_OPERATOR / SUDO_USER): run it through ${MASTER_CMD}" ;; esac
id -u -- "$OPERATOR" >/dev/null 2>&1 || ERROR "No account '${OPERATOR}' on this host"

if ! command -v mosquitto_pub >/dev/null 2>&1; then
    command -v apt-get >/dev/null 2>&1 || ERROR "mosquitto_pub not found and no apt-get — install an MQTT client (mosquitto_pub) by hand and re-run."
    LOG "${MOD}: installing mosquitto-clients"
    { apt-get update && apt-get install -y mosquitto-clients; } || ERROR "apt install of mosquitto-clients failed"
    command -v mosquitto_pub >/dev/null 2>&1 || ERROR "mosquitto_pub still not found after installing mosquitto-clients"
fi

# Stop the old one before enabling linger: two copies running would send every ALARM twice.
if [ -e "$LEGACY_UNIT" ]; then
    systemctl disable --now tiger-monitor.service || ERROR "Disabling the old root unit tiger-monitor.service failed"
    rm -f "$LEGACY_UNIT"
    systemctl daemon-reload
    LOG "${MOD}: removed the old root unit ${LEGACY_UNIT}"
fi

tiger_host_setup_enable_linger "$OPERATOR" || ERROR "Enabling linger for ${OPERATOR} failed (see the message above)"
LOG "${MOD}: linger is on for ${OPERATOR}; next, deploy 09 as the operator to install tiger-monitor as a systemd --user service"
