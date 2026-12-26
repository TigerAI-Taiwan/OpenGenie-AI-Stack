#!/usr/bin/env bash
# =====================================================================
# TigerAI Phase 08 — backup-recovery pre-deploy (read-only, no sudo needed)
# Path: deployments/compose-stack/08-backup-recovery/pre-deploy.sh
#
# Checks that BACKUP_ROOT exists and the operator can write to it (backups are handed to
# the operator, who must be able to inspect and delete them), and that the backup job
# host-setup installed points at this checkout's backup-tigerai.sh.
# Checks the stamp too: the old vram-purge line in root's crontab is visible to root only,
# and without the new host-setup it would run alongside the operator's line.
# Exit codes: 0 all set / 1 something is missing / 2 the check could not run
# Output: one `[MISSING] 08-backup-recovery/<item> — <reason>` per missing item;
#         the last line is `PRE-DEPLOY 08-backup-recovery: N missing`.
# =====================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="Phase-08"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
# shellcheck source=../lib/host-setup.sh
source "${SCRIPT_DIR}/../lib/host-setup.sh"
MOD="08-backup-recovery"
BACKUP_ROOT="${BACKUP_ROOT:-/opt/tigerai/backups}"
CRON_FILE="/etc/cron.d/tigerai-backup"
BACKUP_SCRIPT="$(tiger_res backup-tigerai.sh)"

# Under sudo root's test always succeeds, so test as the operator instead.
op_test() {
    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        tiger_op_run test "$@"
    else
        test "$@"
    fi
}
operator_can_write() { op_test -w "$1"; }
OPERATOR="${SUDO_USER:-$(id -un)}"

missing=0
# Items only host-setup (root) can fix; an untraversable parent is not one of them.
need_hs=0
# Same rule as host-setup and the nightly job; re-running host-setup would only be refused, so fix .env.
if _why="$(tiger_backup_root_unsafe "$BACKUP_ROOT" "$OPERATOR" "${BASE_DIR:-/home/wrt/TigerAI}")"; then
    missing=$((missing + 1))
    printf '[MISSING] %s/BACKUP_ROOT — %s is refused: %s; point BACKUP_ROOT in .env at %s\n' "$MOD" "$BACKUP_ROOT" "$_why" "$(tiger_backup_root_hint "$OPERATOR" "${BASE_DIR:-/home/wrt/TigerAI}")"
elif _blk="$(tiger_path_blocked_parent "$OPERATOR" "$BACKUP_ROOT")"; then
    IFS=$'\t' read -r _d _perm _fix <<<"$_blk"
    missing=$((missing + 1))
    printf '[MISSING] %s/BACKUP_ROOT — operator %s cannot traverse the parent %s (%s) and cannot see %s\n' "$MOD" "$OPERATOR" "$_d" "$_perm" "$BACKUP_ROOT"
    printf '    sudo chmod %s %s   # that directory is not necessarily TigerAI'"'"'s; confirm it can be relaxed first\n' "$_fix" "$_d"
elif [ ! -d "$BACKUP_ROOT" ]; then
    missing=$((missing + 1)); need_hs=1
    printf '[MISSING] %s/BACKUP_ROOT — %s does not exist\n' "$MOD" "$BACKUP_ROOT"
elif ! operator_can_write "$BACKUP_ROOT"; then
    missing=$((missing + 1)); need_hs=1
    printf '[MISSING] %s/BACKUP_ROOT — operator %s cannot write to %s\n' "$MOD" "$OPERATOR" "$BACKUP_ROOT"
fi
# Compare the script path: after the repo moves, the old job points at a missing file and fails silently every night.
if ! grep -qF -- " ${BACKUP_SCRIPT} " "$CRON_FILE" 2>/dev/null; then
    missing=$((missing + 1)); need_hs=1
    printf '[MISSING] %s/backup-cron — %s does not exist or does not point at %s\n' "$MOD" "$CRON_FILE" "$BACKUP_SCRIPT"
fi
# The log the old root cron wrote is root-owned; the operator's cron would fail at the redirect.
LOG_FILE="${SCRIPT_DIR}/maintenance.log"
# host-setup never chowns through a symlink (it would hand over an arbitrary file), so
# re-running it cannot fix one: say what to do instead.
if [ -L "$LOG_FILE" ]; then
    if ! operator_can_write "$LOG_FILE"; then
        missing=$((missing + 1))
        printf '[MISSING] %s/maintenance.log — %s is a symlink (to %s) that operator %s cannot write; host-setup does not follow symlinks\n' "$MOD" "$LOG_FILE" "$(readlink -- "$LOG_FILE")" "$OPERATOR"
        printf '    rm %s   # the cron job recreates it as a regular file\n' "$LOG_FILE"
    fi
elif [ -e "$LOG_FILE" ] && ! operator_can_write "$LOG_FILE"; then
    missing=$((missing + 1)); need_hs=1
    printf '[MISSING] %s/maintenance.log — operator %s cannot write to %s\n' "$MOD" "$OPERATOR" "$LOG_FILE"
fi
if [ "$need_hs" -gt 0 ]; then
    printf '    sudo bash %s/master-deploy.sh host-setup %s\n' "$TIGER_STACK_DIR" "$MOD"
fi
rc=0
tiger_host_setup_check "$TIGER_STACK_DIR" "$MOD" || rc=$?
case "$rc" in 0) ;; 1) missing=$((missing + 1)) ;; *) exit 2 ;; esac

printf 'PRE-DEPLOY %s: %d missing\n' "$MOD" "$missing"
[ "$missing" -eq 0 ] || exit 1
