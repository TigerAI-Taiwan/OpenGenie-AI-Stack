#!/usr/bin/env bash
# =====================================================================
# TigerAI Maintenance Cron Installer
# Path: deployments/compose-stack/08-backup-recovery/resource/_shared/setup-cron.sh
#
# Called by deploy.sh's `cron` action, and runnable directly. Installs into the
# OPERATOR's crontab; no root needed. vram-purge.sh is platform-specific, so this
# file (in resource/_shared/) cannot resolve it:
#   $1               the path deploy.sh resolved via tiger_res (preferred)
#   $TIGER_PLATFORM  fallback for a direct run
#   $2               the inference backend (ollama | lemonade), resolved by
#                    deploy.sh and written into the cron line (required)
# Neither present is a hard error — guessing installs a cron job that drives
# the wrong GPU stack.
#
# WARNING: must stay at the FIRST level of resource/_shared/. The `../..` below
# is a hard-coded depth.
# =====================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MODULE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"
STACK_DIR="$(cd "${MODULE_DIR}/.." && pwd -P)"

# log.sh and host-setup.sh, not lib/common.sh: nothing here needs tiger_res or the
# compose helpers, and common.sh would refuse to run without TIGER_PLATFORM.
for f in "${STACK_DIR}/lib/log.sh" "${STACK_DIR}/lib/host-setup.sh"; do
    if [ ! -f "$f" ]; then
        echo "[TigerAI Cron ERROR] not found: ${f} (SCRIPT_DIR=${SCRIPT_DIR})" >&2
        exit 1
    fi
done
# shellcheck source-path=SCRIPTDIR/../../../lib
# shellcheck source=log.sh
source "${STACK_DIR}/lib/log.sh"
# shellcheck source=../../../lib/host-setup.sh
source "${STACK_DIR}/lib/host-setup.sh"
TIGER_LOG_PREFIX="TigerAI Cron"
CRON_MARK="vram-purge"

PURGE_SCRIPT="${1:-}"
if [ -z "$PURGE_SCRIPT" ]; then
    if [ -z "${TIGER_PLATFORM:-}" ]; then
        ERROR "No vram-purge.sh path given and TIGER_PLATFORM is unset.
  Use: TIGER_PLATFORM={amd|nvidia|arm64} bash <module>/deploy.sh cron
  or pass the path: bash $0 <path/to/vram-purge.sh>"
    fi
    PURGE_SCRIPT="${SCRIPT_DIR}/../${TIGER_PLATFORM}/vram-purge.sh"
fi
[ -f "$PURGE_SCRIPT" ] || ERROR "purge script not found: $PURGE_SCRIPT"
PURGE_SCRIPT="$(cd "$(dirname "$PURGE_SCRIPT")" && pwd -P)/$(basename "$PURGE_SCRIPT")"
chmod +x "$PURGE_SCRIPT"

BACKEND="${2:-}"
case "$BACKEND" in
    ollama|lemonade) ;;
    *) ERROR "Inference backend '${BACKEND}' invalid or missing. Use: TIGER_PLATFORM={amd|nvidia|arm64} bash <module>/deploy.sh cron" ;;
esac

# No TIGER_PLATFORM in the cron line: it runs the platform entry point, which
# exports the value itself (see the note above that export). The backend is
# fixed here; the purge never re-resolves it.
CRON_JOB="0 5 * * * /bin/bash $PURGE_SCRIPT $BACKEND >> $MODULE_DIR/maintenance.log 2>&1"

# Into the operator's crontab; under sudo the helper rewrites SUDO_USER's crontab.
OPERATOR="$(tiger_operator_user)" || ERROR "Cannot tell the operator account, so the cron job has no owner."
HOST_SETUP_CMD="sudo bash ${STACK_DIR}/master-deploy.sh host-setup 08-backup-recovery"
# With the old root-crontab purge line still there, one more line would purge twice a day;
# removing it needs root, which is host-setup's job. A plain account cannot read root's
# crontab, so it relies on the stamp.
if [ "$(id -u)" -eq 0 ]; then
    if ! _root_cron="$(crontab -u root -l 2>&1)"; then
        case "$_root_cron" in "no crontab for "*) _root_cron="" ;; *) ERROR "Cannot read root's crontab, so cannot confirm the old vram-purge line is gone: ${_root_cron}" ;; esac
    fi
    if printf '%s\n' "$_root_cron" | grep -qF 'vram-purge.sh'; then
        ERROR "root's crontab still has the old vram-purge line; installing another would purge twice a day. Run first: ${HOST_SETUP_CMD}"
    fi
else
    tiger_host_setup_check "$STACK_DIR" 08-backup-recovery >&2 \
        || ERROR "08 host-setup has not run or is out of date; root's crontab may still have the old vram-purge line (purging twice a day). Run first: ${HOST_SETUP_CMD}"
fi

LOG_FILE="$MODULE_DIR/maintenance.log"
# An old root cron may have left a root-owned log: the operator's redirect would fail and
# the purge line would not run at all, leaving no trace.
if [ -e "$LOG_FILE" ]; then _w="$LOG_FILE"; else _w="$MODULE_DIR"; fi
tiger_op_run test -w "$_w" \
    || ERROR "Operator ${OPERATOR} cannot write to ${_w} (left by the old root cron?). Run first: ${HOST_SETUP_CMD}"
# The cron line is unquoted, and cron treats % as a newline (same rule as 08's host-setup).
case "${PURGE_SCRIPT}${MODULE_DIR}" in
    *[[:space:]%]*) ERROR "The purge script or module path contains whitespace or %, which a cron line cannot express: $CRON_JOB" ;;
esac

LOG "Installing the daily 5:00 AM VRAM purge cron job for ${OPERATOR} (INFERENCE_BACKEND=${BACKEND})..."
tiger_op_cron_install "$CRON_MARK" "$CRON_JOB" || ERROR "Cannot write ${OPERATOR}'s crontab."

# Verify the line itself is there, not just the helper's exit code.
if [ "$(id -u)" -eq 0 ]; then CUR="$(crontab -u "$OPERATOR" -l 2>/dev/null || true)"; else CUR="$(crontab -l 2>/dev/null || true)"; fi
printf '%s\n' "$CUR" | grep -qxF -- "$CRON_JOB # tigerai:${CRON_MARK}" \
    || ERROR "vram-purge is still absent from ${OPERATOR}'s crontab — the install did not take effect."
LOG "Installed → crontab of ${OPERATOR}: $CRON_JOB"
# An old line added to the operator's crontab by hand has no mark; the helper leaves it
# alone, and it would purge once more every day.
OTHERS="$(printf '%s\n' "$CUR" | grep -F 'vram-purge' | grep -vF " # tigerai:${CRON_MARK}" || true)"
if [ -n "$OTHERS" ]; then
    WARN "${OPERATOR}'s crontab still has unmarked vram-purge lines that would run twice; delete them with crontab -e:"
    printf '%s\n' "$OTHERS" | while IFS= read -r l; do WARN "  $l"; done
fi
