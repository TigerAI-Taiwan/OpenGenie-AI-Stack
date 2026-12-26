#!/usr/bin/env bash
# =====================================================================
# TigerAI — one-off migration for the rootless upgrade (v6.0.0): hand the files an old
# root deployment left behind back to the operator
# Path: deployments/compose-stack/migrations/rootless-migrate.sh
# =====================================================================
#
# Why: from v6.0.0 the day-to-day deploy runs as a plain account (docker group). Files root
#   created on an old host stop it from writing to the stack directory, .venv and the backups,
#   and from running git fetch in the docling build directory.
#
# When: after git pull, before host-setup (the order is in docs/v6.0.0/RELEASE-NOTE.md).
#
# Usage:
#   sudo bash ./rootless-migrate.sh            # list only, change nothing
#   sudo bash ./rootless-migrate.sh --apply    # act
#   Safe to re-run: finished items show OK. Old root jobs and units are not removed here but by host-setup (hint only).
#   The platform comes from TIGER_PLATFORM or is detected (rocm-smi / nvidia-smi / aarch64); only AMD
#   builds Docling locally, so DOCLING_BUILD_DIR is checked on AMD (or an undetectable platform) only.
#
# Status: CHOWN pending / CHOWNED done / OK, SKIP nothing to do / HOST run host-setup / CONFLICT needs a person
# Exit code: 0 = nothing pending; 1 = something pending (CHOWN in a dry run, HOST, CONFLICT); 2 = cannot run or failed.
# =====================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
STACK_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"

APPLY=0
case "$#:${1:-}" in
    0:) ;;
    1:--apply) APPLY=1 ;;
    *) sed -n '/^# Usage:/,/^#   Safe to re-run/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
esac

fail() { echo "ERROR $*" >&2; exit 2; }
row()  { printf '  %-9s %s\n' "$1" "$2"; }

# Even a dry run needs root: it walks 0700 directories and reads root's crontab.
[ "$(id -u)" -eq 0 ] || fail "needs root: sudo bash $0${1:+ $1}"
OP="${SUDO_USER:-}"
case "$OP" in ''|root) fail "Cannot tell the operator account (SUDO_USER is empty or root): log in as the operator and use sudo; do not log in as root directly" ;; esac
id -u "$OP" >/dev/null 2>&1 || fail "No account '${OP}' on this host"
OWNER="${OP}:$(id -gn "$OP")" || fail "Cannot read ${OP}'s primary group"

# shellcheck source=../lib/host-setup.sh
source "${STACK_DIR}/lib/host-setup.sh" || fail "Cannot read ${STACK_DIR}/lib/host-setup.sh"
HS_CMD="sudo bash ${STACK_DIR}/master-deploy.sh host-setup"

pending=0 failed=0

# Same order as lib/common.sh's tiger_load_env (tuning → stack .env → module .env, later wins).
# Prints the effective value, or nothing when unset. Non-zero when a file does not source
# cleanly: the settings after the bad line would silently fall back to the defaults.
env_val() {
    local mod="$1" var="$2"
    (
        set +u
        set -a
        err="$(mktemp)" || exit 1
        for f in "$STACK_DIR/tiger-tuning.env" "$STACK_DIR/.env" ${mod:+"$STACK_DIR/$mod/.env"}; do
            [ -f "$f" ] || continue
            tmp="$(mktemp)" || exit 1
            sed 's/\r$//' "$f" > "$tmp"
            # shellcheck source=/dev/null
            . "$tmp" 2>"$err"
            rm -f "$tmp"
            if [ -s "$err" ]; then
                echo "ERROR ${f} does not source cleanly:" >&2
                sed 's/^/  /' "$err" >&2
                rm -f "$err"
                exit 1
            fi
        done
        rm -f "$err"
        printf '%s\n' "${!var:-}"
    )
}

# Same defaults as the modules: 06 docling-image.sh, 08 host-setup.sh.
RAG=06-rag-stack-docling-qdrant-mosquitto
ENV_FAIL="fix the .env file and re-run (the paths below come from it)"
BASE_DIR="$(env_val "" BASE_DIR)" || fail "$ENV_FAIL"; BASE_DIR="${BASE_DIR:-/home/wrt/TigerAI}"
DOCLING_BUILD_DIR="$(env_val "$RAG" DOCLING_BUILD_DIR)" || fail "$ENV_FAIL"
if [ -z "$DOCLING_BUILD_DIR" ]; then
    _b="$(env_val "$RAG" BASE_DIR)" || fail "$ENV_FAIL"; DOCLING_BUILD_DIR="${_b:-/home/wrt/TigerAI}/build/docling-serve"
fi
BACKUP_ROOT="$(env_val 08-backup-recovery BACKUP_ROOT)" || fail "$ENV_FAIL"; BACKUP_ROOT="${BACKUP_ROOT:-/opt/tigerai/backups}"

# Resolve to the physical path: a symlink's target is what must be handed over or protected;
# a missing target is used as is.
phys() { readlink -f -- "$1" 2>/dev/null || printf '%s\n' "$1"; }

# The path rules all live in lib/host-setup.sh, shared with the host-setup scripts:
#   repo root          tiger_path_unsafe + the data roots (_tiger_data_root_clash, build/ allowed)
#   DOCLING_BUILD_DIR  tiger_docling_build_unsafe (06's host-setup)
#   BACKUP_ROOT        tiger_backup_root_unsafe (08's host-setup, pre-deploy and nightly job)
# DATA_BASES holds every BASE_DIR in use, so all of them are checked.
unsafe() {
    tiger_path_unsafe "$1" && return 0
    _tiger_data_root_clash "$1" 1 "${DATA_BASES[@]}"
}

# Data roots: the stack-level BASE_DIR and every module .env override of it.
DATA_BASES=("$(phys "$BASE_DIR")")
while IFS= read -r _f; do
    _m="${_f#"$STACK_DIR"/}"; _m="${_m%/.env}"
    _b="$(env_val "$_m" BASE_DIR)" || fail "$ENV_FAIL"
    [ -n "$_b" ] && DATA_BASES+=("$(phys "$_b")")
done < <(find "$STACK_DIR" -mindepth 2 -maxdepth 3 -name .env -type f -not -path "*/migrations/*")

# chown_root <label> <path> [find args...]: hand root-owned entries under <path> to the
# operator; -h does not follow symlinks.
chown_root() {
    local label="$1" path="$2" n list
    shift 2
    if [ ! -e "$path" ] && [ ! -L "$path" ]; then row SKIP "${label}: ${path} does not exist"; return; fi
    if ! list="$(find "$path" -xdev "$@" -user root -print 2>/dev/null)"; then
        row CONFLICT "${label}: find ${path} failed (run find ${path} -user root by hand to see why)"; pending=1; return
    fi
    n="$(printf '%s' "$list" | grep -c '' || true)"
    if [ "$n" -eq 0 ]; then row OK "${label}: ${path}"; return; fi
    if [ "$APPLY" -eq 0 ]; then
        row CHOWN "${label}: ${n} root-owned entries under ${path} → ${OWNER}"
        printf '%s\n' "$list" | head -n 5 | sed 's/^/              /'
        [ "$n" -le 5 ] || echo "              … (${n} in total)"
        pending=1
        return
    fi
    if find "$path" -xdev "$@" -user root -exec chown -h "$OWNER" {} +; then
        row CHOWNED "${label}: ${path} (${n} entries → ${OWNER})"
    else
        row CONFLICT "${label}: chown under ${path} failed"; failed=1
    fi
}

echo "rootless migration (compose): operator ${OWNER}, stack ${STACK_DIR}$([ "$APPLY" -eq 1 ] && echo ' (--apply)')"

echo "[1/3] Hand back to the operator"
chown_root "stack directory (.env, tiger-tuning.env, .venv)" "$STACK_DIR"
# A repo root cloned by root or updated with sudo git pull blocks a later git pull as a plain
# account; safe.directory is relaxed for this one call only.
if ! REPO_DIR="$(git -c safe.directory='*' -C "$STACK_DIR" rev-parse --show-toplevel 2>/dev/null)" || [ -z "$REPO_DIR" ]; then
    row SKIP "repo root: ${STACK_DIR} is not in a git repo (or there is no git)"
elif _why="$(unsafe "$REPO_DIR")"; then
    row CONFLICT "repo root ${REPO_DIR}: ${_why}; not chown-ing recursively"; pending=1
else
    chown_root "repo root (with .git)" "$REPO_DIR"
fi
# 06's host-setup handles DOCLING_BUILD_DIR on AMD only (the other platforms pull a published
# image): do the same, or a value it never uses would keep this script from reaching "Done".
MIG_PLATFORM="${TIGER_PLATFORM:-}"
if [ -z "$MIG_PLATFORM" ]; then
    if command -v rocm-smi >/dev/null 2>&1; then MIG_PLATFORM=amd
    elif command -v nvidia-smi >/dev/null 2>&1; then MIG_PLATFORM=nvidia
    elif [ "$(uname -m)" = aarch64 ]; then MIG_PLATFORM=arm64
    fi
fi
if [ -n "$MIG_PLATFORM" ] && [ "$MIG_PLATFORM" != amd ]; then
    row SKIP "DOCLING_BUILD_DIR: only AMD builds Docling locally (platform ${MIG_PLATFORM}); not checked, like 06's host-setup"
elif [ -z "$DOCLING_BUILD_DIR" ] || [ "${DOCLING_BUILD_DIR#/}" = "$DOCLING_BUILD_DIR" ]; then
    row CONFLICT "DOCLING_BUILD_DIR is not an absolute path ('${DOCLING_BUILD_DIR}')"; pending=1
elif _d="$(phys "$DOCLING_BUILD_DIR")"; _why="$(tiger_docling_build_unsafe "$DOCLING_BUILD_DIR" "${DATA_BASES[@]}")"; then
    row CONFLICT "DOCLING_BUILD_DIR=${DOCLING_BUILD_DIR} (physical ${_d}): ${_why}; not chown-ing (use <BASE_DIR>/build/<name> or a directory of its own)"; pending=1
else
    # The parent as written (same as 06's host-setup), before DOCLING_BUILD_DIR becomes physical.
    _lp="$(phys "$(dirname "$(realpath -ms -- "$DOCLING_BUILD_DIR")")")"
    DOCLING_BUILD_DIR="$_d"
    chown_root "docling build directory" "$DOCLING_BUILD_DIR"
    # The parent itself only: the operator must be able to recreate the build directory in it.
    chown_root "docling build parent" "$_lp" -maxdepth 0
fi
_r="$(phys "$BACKUP_ROOT")"
if [ "${BACKUP_ROOT#/}" = "$BACKUP_ROOT" ]; then
    row CONFLICT "BACKUP_ROOT=${BACKUP_ROOT} is not an absolute path"; pending=1
elif _why="$(tiger_backup_root_unsafe "$_r" "$OP" "${DATA_BASES[@]}")"; then
    row CONFLICT "BACKUP_ROOT=${BACKUP_ROOT} (physical ${_r}): ${_why}; not chown-ing recursively"; pending=1
else
    chown_root "BACKUP_ROOT and existing backups" "$_r"
    # Old releases created the parent (for example /opt/tigerai) as root:root 0700: the
    # operator could not reach its own backups, and 08's host-setup stops there. Not ours
    # to relax automatically, so only report it.
    if _blk="$(tiger_path_blocked_parent "$OP" "$_r")"; then
        IFS=$'\t' read -r _bd _bperm _bfix <<<"$_blk"
        row CONFLICT "operator ${OP} cannot traverse ${_bd} (${_bperm}) above BACKUP_ROOT; once you have confirmed it can be relaxed: sudo chmod ${_bfix} ${_bd}, then run the full ${HS_CMD}"
        pending=1
    fi
fi

echo "[2/3] Old root jobs and units (host-setup removes them; only checked here)"
# _tiger_cron_read: "no crontab" is empty; any other failure is an error, not "nothing there".
# A host without the crontab command (no cron package) cannot have old root cron jobs.
cron=""
if ! command -v crontab >/dev/null 2>&1; then
    row SKIP "no crontab command — no old root cron jobs to check"
else
    cron="$(_tiger_cron_read root)" || fail "Cannot read root's crontab, so cannot tell whether the old root jobs are gone"
fi
legacy=0
for pair in "monitor_device.py|06-rag-stack-docling-qdrant-mosquitto" \
            "vram-purge.sh|08-backup-recovery"; do
    case "$cron" in *"${pair%%|*}"*) row HOST "root's crontab still has ${pair%%|*}: ${HS_CMD} ${pair#*|}"; legacy=1 ;; esac
done
if [ -e /etc/systemd/system/tiger-monitor.service ]; then
    row HOST "/etc/systemd/system/tiger-monitor.service is still there: ${HS_CMD} 09-monitoring-alerting"; legacy=1
fi
[ "$legacy" -eq 0 ] && row OK "no old root jobs or units"
[ "$legacy" -eq 0 ] || pending=1

echo "[3/3] host-setup stamps (${TIGER_HOST_SETUP_STAMP_DIR})"
stale=""
for src in "$(tiger_host_setup_src "$STACK_DIR" "$TIGER_HOST_SETUP_00")" "$STACK_DIR"/[0-9]*/host-setup.sh; do
    [ -f "$src" ] || continue
    mod="$(basename "$(dirname "$src")")"
    want="$(tiger_host_setup_version "$src")" || { row CONFLICT "cannot read HOST_SETUP_VERSION from ${src}"; pending=1; continue; }
    have="$(head -n 1 "${TIGER_HOST_SETUP_STAMP_DIR}/${mod}" 2>/dev/null || true)"
    case "$have" in ''|*[!0-9]*) have="" ;; esac
    if [ -n "$have" ] && [ "$have" -ge "$want" ]; then row OK "${mod} (version ${have})"; continue; fi
    row HOST "${mod}: stamp ${have:-none}, required ${want}"
    stale=1
done
if [ -n "$stale" ]; then
    pending=1
    echo "  → run the full host-setup once (Phase 00 returns 0 at once when the driver is ready): ${HS_CMD}"
fi

[ "$failed" -eq 0 ] || exit 2
if [ "$pending" -eq 0 ]; then echo "Done: nothing pending."; exit 0; fi
[ "$APPLY" -eq 1 ] || echo "The above is a preview; once checked, add --apply."
exit 1
