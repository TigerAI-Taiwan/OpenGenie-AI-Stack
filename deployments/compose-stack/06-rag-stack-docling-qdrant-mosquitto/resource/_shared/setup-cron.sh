#!/usr/bin/env bash
# =====================================================================
# TigerAI Device MQTT Cron Installer
# Path: deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/resource/_shared/setup-cron.sh
#
# Called by deploy.sh's `cron` action, and runnable directly. Installs into the
# OPERATOR's crontab: under sudo for SUDO_USER, as a plain account for yourself.
# The old root-crontab line is removed by 06's host-setup.
#
# Two anchors, do not mix them: $SCRIPT_DIR holds what moves with this script
# (monitor_device.py), $MODULE_DIR what stays at the module root (.venv, .env,
# the log, rag-host.sh).
#
# WARNING: must stay at the FIRST level of resource/_shared/. The `../..` below
# is a hard-coded depth.
# =====================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"
STACK_DIR="$(cd "${MODULE_DIR}/.." && pwd -P)"

# Side-effect-free libs only, not lib/common.sh: monitor_device.py sits beside this
# file, so tiger_res is unnecessary and TIGER_PLATFORM should not be required.
for f in "${STACK_DIR}/lib/log.sh" "${STACK_DIR}/lib/host-setup.sh" "${MODULE_DIR}/rag-host.sh"; do
    if [ ! -f "$f" ]; then
        echo "[TigerAI Device Cron ERROR] not found: ${f} (SCRIPT_DIR=${SCRIPT_DIR})" >&2
        exit 1
    fi
done
# shellcheck source-path=SCRIPTDIR/../../../lib
# shellcheck source=log.sh
source "${STACK_DIR}/lib/log.sh"
# shellcheck source=../../../lib/host-setup.sh
source "${STACK_DIR}/lib/host-setup.sh"
# shellcheck source=../../rag-host.sh
source "${MODULE_DIR}/rag-host.sh"
TIGER_LOG_PREFIX="TigerAI Device Cron"

MONITOR_SCRIPT="${SCRIPT_DIR}/monitor_device.py"
# The virtualenv stays at the module level: deploy.sh creates it there, and
# resource/ holds tracked files only.
VENV_PYTHON="${MODULE_DIR}/.venv/bin/python3"

[ -f "$MONITOR_SCRIPT" ] || ERROR "monitor script not found: $MONITOR_SCRIPT"
[ -f "$VENV_PYTHON" ] || ERROR "virtualenv not found at $VENV_PYTHON. Run deploy.sh first."
OP="$(tiger_operator_user)" || ERROR "Cannot tell the operator account (see the message above)."
HINT="sudo bash ${STACK_DIR}/master-deploy.sh host-setup $(basename "$MODULE_DIR")"
# This entry point does not go through pre-deploy; with the old root job still there the
# monitor would start twice at boot.
rag_legacy_cron_check "$STACK_DIR" "$MODULE_DIR" \
    || ERROR "The old root @reboot job may still be there and would run twice — run first: ${HINT}"

# The cron line is unquoted, and cron treats % as a newline: refuse such paths (same rule as 08).
case "${MODULE_DIR}${MONITOR_SCRIPT}" in
    *[[:space:]%]*) ERROR "The module path contains whitespace or %, which a cron line cannot express: ${MODULE_DIR}" ;;
esac
MON_CRON_JOB="@reboot cd ${MODULE_DIR} && ${VENV_PYTHON} ${MONITOR_SCRIPT} > ${MODULE_DIR}/device_monitor.log 2>&1"

LOG "Installing the device monitor @reboot job for ${OP}..."
tiger_op_cron_install "$RAG_CRON_MONITOR" "$MON_CRON_JOB" || ERROR "Cannot write ${OP}'s crontab."
LOG "MQTT device monitor @reboot job installed to ${OP}'s crontab."
# An old line added to the operator's crontab by hand has no mark; the helper leaves it
# alone, and the monitor would start twice at boot.
if CUR="$(_tiger_cron_read "$OP")"; then
    OTHERS="$(printf '%s\n' "$CUR" | grep -F 'monitor_device.py' | grep -vF " # tigerai:${RAG_CRON_MONITOR}" || true)"
    if [ -n "$OTHERS" ]; then
        WARN "${OP}'s crontab still has unmarked monitor_device.py lines that would start a second monitor; delete them with crontab -e:"
        printf '%s\n' "$OTHERS" | while IFS= read -r l; do WARN "  $l"; done
    fi
fi
