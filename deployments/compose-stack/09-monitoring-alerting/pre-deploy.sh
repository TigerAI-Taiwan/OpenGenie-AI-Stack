#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 09-monitoring-alerting pre-deploy (read-only, no sudo needed)
# Path: deployments/compose-stack/09-monitoring-alerting/pre-deploy.sh
#
# Checks the three things host-setup 09 does: the operator has linger, mosquitto_pub
# exists, and the old root unit is gone (otherwise it runs alongside the systemd --user
# one). All three can be checked directly, so no stamp is read.
# Exit codes: 0 all set / 1 something is missing / 2 the operator is unknown (root logged in directly)
# Output: one `[MISSING] 09-monitoring-alerting/<item> — <reason>` per missing item;
#         the last line is `PRE-DEPLOY 09-monitoring-alerting: N missing`.
# =====================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
STACK_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
[ -f "${STACK_DIR}/lib/host-setup.sh" ] || { echo "[TigerAI ERROR] not found: ${STACK_DIR}/lib/host-setup.sh" >&2; exit 2; }
# shellcheck source=../lib/host-setup.sh
source "${STACK_DIR}/lib/host-setup.sh"
MOD="09-monitoring-alerting"
LEGACY_UNIT="/etc/systemd/system/tiger-monitor.service"

missing=0
rc=0
tiger_op_linger_check "$STACK_DIR" "$MOD" || rc=$?
case "$rc" in
    0) ;;
    1) missing=$((missing + 1)) ;;
    *) exit 2 ;;
esac
hint=0
if ! command -v mosquitto_pub >/dev/null 2>&1; then
    missing=$((missing + 1)); hint=1
    printf '[MISSING] %s/mosquitto-clients — mosquitto_pub not found; tiger-monitor cannot send its MQTT heartbeat and alarms\n' "$MOD"
fi
if [ -e "$LEGACY_UNIT" ]; then
    missing=$((missing + 1)); hint=1
    printf '[MISSING] %s/legacy-unit — the old root unit %s is still there and would run alongside the operator'"'"'s systemd --user unit\n' "$MOD" "$LEGACY_UNIT"
fi
if [ "$hint" -eq 1 ]; then
    printf '    sudo bash %s/master-deploy.sh host-setup %s\n' "$STACK_DIR" "$MOD"
fi

printf 'PRE-DEPLOY %s: %d missing\n' "$MOD" "$missing"
[ "$missing" -eq 0 ] || exit 1
