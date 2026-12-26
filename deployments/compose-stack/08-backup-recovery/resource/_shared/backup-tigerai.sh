#!/usr/bin/env bash
# =====================================================================
# TigerAI Automated Backup (P1 Tier)
# Path: deployments/compose-stack/08-backup-recovery/resource/_shared/backup-tigerai.sh
#
# 三平台共用一份（舊三份逐字相同，只差各自的 "# Path:" 檔頭）。備份內容沒有
# 任何 GPU / 平台相依性 —— 就是 pg_dump + tar，所以放 _shared/。
#
# 可由 deploy.sh 的 `backup` action 呼叫，也可以直接跑（cron / 人工）。
# 刻意不 source lib/common.sh：本檔不需要 tiger_compose，也不該在沒有
# TIGER_PLATFORM 的 cron 環境下因為 lib 的平台驗證而失敗。
# =====================================================================

set -eo pipefail

# --- 0) Configuration ---
# 路徑一律以本檔位置推導，不依賴 CWD（cron 起來時 CWD 是家目錄）。
# 本檔位於 <stack>/08-backup-recovery/resource/_shared/，因此 ../.. 是模組目錄、
# ../../.. 是 stack 根目錄。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
STACK_DIR="$(cd "$MODULE_DIR/.." && pwd)"

# LOG/WARN/ERROR and the colors come from lib/log.sh, which is side-effect free
# (no set, no trap, no TIGER_PLATFORM) — so this file's "does not source
# lib/common.sh" design is unaffected. Loaded before the env cascade so the
# errors below have ERROR available. Never fall back to built-ins.
if [ ! -f "$STACK_DIR/lib/log.sh" ]; then
    echo "[TigerAI ERROR] not found: $STACK_DIR/lib/log.sh (SCRIPT_DIR=$SCRIPT_DIR)" >&2
    exit 1
fi
# shellcheck source-path=SCRIPTDIR/../../../lib
# shellcheck source=log.sh
source "$STACK_DIR/lib/log.sh"
# Side-effect free as well; provides tiger_backup_root_unsafe (the same rule as host-setup).
# shellcheck source=../../../lib/host-setup.sh
source "$STACK_DIR/lib/host-setup.sh"

# Load env（後者覆蓋前者），順序與 lib/common.sh 的 tiger_load_env 一致：
#   <stack>/tiger-tuning.env → <stack>/.env → <module>/.env
# ⚠️ 這三個檔都是 .gitignore 的，.gitattributes 的 EOL 正規化管不到，所以仍要
#    `sed 's/\r$//'` 剝掉行尾 CRLF（PG_USER=adm\r 會讓 pg_dump 全數失敗）。
# ⚠️ 用 source 而非舊版的 `export $(grep -v '^#' … | xargs)`：後者遇到行內註解會
#    rc=1 中止、遇到含空白的值會靜默截斷。temp file 而非 source <(sed …)：
#    後者在 bash 3.2 會靜默載入空內容。
set -a
for _envfile in "$STACK_DIR/tiger-tuning.env" "$STACK_DIR/.env" "$MODULE_DIR/.env"; do
    if [ -f "$_envfile" ]; then
        _tmp=$(mktemp)
        sed 's/\r$//' "$_envfile" > "$_tmp"
        # shellcheck disable=SC1090
        source "$_tmp"
        rm -f "$_tmp"
    fi
done
set +a

# In-script defaults (env cascade above overrides these when set)
BASE_DIR=${BASE_DIR:-/home/wrt/TigerAI}
PG_CONTAINER=${PG_CONTAINER:-postgres}
# Must match 02-database-postgres-pgadmin (deploy.sh 與 docker-compose.base.yaml
# 都是 ${PG_USER:-adm}）。沒有預設值時 .env 不存在會展開成空字串，pg_dump -U ''
# 的錯誤訊息指不到根因。
PG_USER=${PG_USER:-adm}
# DATA_DIRS unset -> back up everything under BASE_DIR (space-separated list to narrow)
DATA_DIRS=${DATA_DIRS:-"$BASE_DIR"}

BACKUP_ROOT=${BACKUP_ROOT:-"/opt/tigerai/backups"}
RETENTION_DAYS=${RETENTION_DAYS:-7}
DATE=$(date +%Y%m%d_%H%M%S)
BACKUP_PATH="${BACKUP_ROOT}/${DATE}"
MANIFEST="${BACKUP_PATH}/data-paths.manifest"
INCOMPLETE=0
# Set (with the reason) when part of this run failed outright: retention is then skipped,
# so a host whose backups keep failing does not age out its last good ones.
SKIP_RETENTION=""

# The prefix is evaluated at call time, so setting it after the source works.
# Kept after the env cascade so this file's value still beats any .env.
TIGER_LOG_PREFIX="TigerAI Backup"

# Everything written below is operational data: globals.sql.gz carries every role's
# SCRAM password hash, and the db_*.sql.gz / data_*.tar.gz next to it carry the
# actual contents of those databases and volumes. Default 0022 would leave all of
# it world-readable under /opt, so create it 0700/0600 from the start.
umask 077

# Before mkdir: a non-root run must not leave an empty date directory behind.
[ "$(id -u)" -eq 0 ] || ERROR "Please run with sudo (the scheduled job runs as root; see 08-backup-recovery/host-setup.sh)."

# The result is handed to the operator; cron has no SUDO_USER, so the job host-setup writes
# provides TIGER_BACKUP_OWNER.
BACKUP_OWNER="${TIGER_BACKUP_OWNER:-${SUDO_USER:-}}"
[ "$BACKUP_OWNER" != root ] || BACKUP_OWNER=""
BACKUP_OWNER_IDS=""
if [ -n "$BACKUP_OWNER" ]; then
    BACKUP_OWNER_IDS="$(id -u "$BACKUP_OWNER" 2>/dev/null || true):$(id -g "$BACKUP_OWNER" 2>/dev/null || true)"
    case "$BACKUP_OWNER_IDS" in [0-9]*:[0-9]*) ;; *) ERROR "No account '${BACKUP_OWNER}' on this host (TIGER_BACKUP_OWNER / SUDO_USER)." ;; esac
fi

# Same rule as host-setup: refuse before creating anything. The job chmods everything below
# BACKUP_ROOT and deletes old directories in it.
if _why="$(tiger_backup_root_unsafe "$BACKUP_ROOT" "${BACKUP_OWNER:-root}" "$BASE_DIR")"; then
    ERROR "BACKUP_ROOT=${BACKUP_ROOT} is refused: ${_why}. Point BACKUP_ROOT in .env at $(tiger_backup_root_hint "${BACKUP_OWNER:-root}" "$BASE_DIR")."
fi

# Create backup directory
mkdir -p "$BACKUP_PATH"

# 0 = handed over, or nothing to hand over. On an abort the EXIT trap does it, so the
# operator is never left with a directory it cannot delete.
OWNER_DONE=0
give_to_owner() {
    OWNER_DONE=1
    if [ -z "$BACKUP_OWNER_IDS" ]; then
        WARN "No operator known (run as root directly, no SUDO_USER); ${BACKUP_PATH} stays owned by root."
        return 0
    fi
    chown -R "$BACKUP_OWNER_IDS" "$BACKUP_PATH"
}
# An abort skips the Result line at the end, so the trap prints one: stdout alone must
# still tell a failed run from a clean one.
RESULT_DONE=0
STOP_SIGNAL=""
on_exit() {
    local rc=$?
    [ "$OWNER_DONE" -eq 1 ] || give_to_owner || true
    if [ "$RESULT_DONE" -ne 1 ]; then
        if [ -n "$STOP_SIGNAL" ]; then
            LOG "Result: FAILED — the backup was interrupted by SIG${STOP_SIGNAL} (exit ${rc}); see the errors on stderr"
        else
            LOG "Result: FAILED — the backup stopped early (exit ${rc}); see the errors on stderr"
        fi
    fi
}
# Without these the EXIT trap sees $? = 0 for a signal; exit with the conventional 128+n.
on_signal() { STOP_SIGNAL="$1"; exit "$2"; }
trap on_exit EXIT
trap 'on_signal TERM 143' TERM
trap 'on_signal INT 130' INT

# --- 1) PostgreSQL Backup ---
backup_db() {
    LOG " [1/4] Dumping PostgreSQL Databases..."
    if ! docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
        WARN "PostgreSQL container '$PG_CONTAINER' not running; skipping DB backup. Backup is INCOMPLETE."
        INCOMPLETE=1; SKIP_RETENTION="the database was not backed up"
        return
    fi

    # Enumerate every non-template, non-system database dynamically so each app DB
    # (tigerai, n8n, openwebui, grafana, ...) is dumped to its own file and
    # any future per-service DB is auto-covered without editing this script.
    local db_list
    if ! db_list=$(docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d postgres -tAc \
        "SELECT datname FROM pg_database WHERE datistemplate=false AND datname NOT IN ('postgres')"); then
        WARN "Failed to query database list from '$PG_CONTAINER'; skipping DB backup. Backup is INCOMPLETE."
        INCOMPLETE=1; SKIP_RETENTION="the database was not backed up"
        return
    fi

    if [ -z "${db_list//[[:space:]]/}" ]; then
        WARN "No user databases found in '$PG_CONTAINER'; nothing to dump. Backup is INCOMPLETE."
        INCOMPLETE=1
        return
    fi

    # Roles/tablespaces are cluster-wide, so pg_dump (which is per-database) never
    # includes them. Restoring onto a fresh pgdata volume would otherwise come up
    # with only the initdb-created "$PG_USER" and every `GRANT ... TO <role>` in
    # the dumps would fail. Dumped before the per-DB loop to mirror restore order.
    LOG "Dumping global objects (roles, tablespaces)..."
    if docker exec "$PG_CONTAINER" pg_dumpall -U "$PG_USER" --globals-only | gzip > "${BACKUP_PATH}/globals.sql.gz"; then
        LOG "  -> globals.sql.gz"
    else
        WARN "pg_dumpall --globals-only failed. Backup is INCOMPLETE."
        INCOMPLETE=1; SKIP_RETENTION="a database dump failed"
    fi

    local db
    while IFS= read -r db; do
        [ -z "$db" ] && continue
        LOG "Dumping database '$db'..."
        if docker exec "$PG_CONTAINER" pg_dump -U "$PG_USER" "$db" | gzip > "${BACKUP_PATH}/db_${db}.sql.gz"; then
            LOG "  -> db_${db}.sql.gz"
        else
            WARN "pg_dump failed for database '$db'. Backup is INCOMPLETE."
            INCOMPLETE=1; SKIP_RETENTION="a database dump failed"
        fi
    done <<< "$db_list"
    LOG " Database dump completed."
}

# --- 2) Critical Data Directories ---
# tar packs a symlink as a link, not what it points to: a data directory moved to another
# disk and linked back (<BASE_DIR>/qdrant -> /qdrant) would silently be left out. Warn only
# (the verdict does not change), and not when the target is itself listed in DATA_DIRS.
warn_external_links() {
    local root l t e covered
    root="$(readlink -f -- "$1")"
    while IFS= read -r -d '' l; do
        [ -d "$l" ] || continue
        t="$(readlink -f -- "$l")" || continue
        case "$t/" in "$root/"*) continue ;; esac
        covered=0
        for e in $DATA_DIRS; do
            e="$(readlink -f -- "$e" 2>/dev/null)" || continue
            case "$t/" in "$e/"*) covered=1; break ;; esac
        done
        [ "$covered" -eq 0 ] || continue
        WARN "$l -> $t is not backed up; add $t to DATA_DIRS (each entry's basename must be unique)"
    # -H: a DATA_DIRS entry that is itself a symlink (BASE_DIR -> /data) is scanned too.
    done < <(find -H "$1" -type l -print0 2>/dev/null)
}

backup_data_dirs() {
    LOG " [2/4] Backing up Application Data Directories..."
    if [ -z "${DATA_DIRS// /}" ]; then
        WARN "DATA_DIRS is empty (BASE_DIR='${BASE_DIR}'); no application data backed up. Backup is INCOMPLETE."
        INCOMPLETE=1
        return
    fi
    local seen_names=" "
    for dir in $DATA_DIRS; do
        if [ -d "$dir" ]; then
            name=$(basename "$dir")
            # Guard against basename collisions (e.g. /a/n8n vs /b/n8n): the tar filename
            # and manifest key are both keyed on basename, so a duplicate would clobber the
            # earlier archive and misdirect restore. Fail loud and skip the colliding entry.
            if [[ "$seen_names" == *" ${name} "* ]]; then
                WARN "Duplicate basename '${name}' (from '$dir') collides with an earlier DATA_DIRS entry; skipping to avoid overwrite. Backup is INCOMPLETE."
                INCOMPLETE=1
                continue
            fi
            seen_names="${seen_names}${name} "
            warn_external_links "$dir"
            LOG "Packaging $dir..."
            # --sparse: Qdrant's segment files are sparse; without it tar stores every
            # hole as real zero bytes (3.9 MB -> 1.2 GB on restore). Create-side only,
            # so older archives stay inflated — `fallocate --dig-holes` reclaims those.
            # Collect tar's exit code instead of letting set -e end the run: the nightly
            # job packs live data, and an abort would skip the remaining directories, the
            # retention cleanup and the Result line.
            local tar_rc=0
            sudo tar --sparse -czf "${BACKUP_PATH}/data_${name}.tar.gz" -C "$dir" . || tar_rc=$?
            case "$tar_rc" in
                0) ;;
                1)
                    # GNU tar: some files changed while being read; the archive is complete but
                    # those files may be inconsistent (a running service was writing to them).
                    WARN "tar reported files that changed while $dir was being read (exit 1); the archive is kept but may be inconsistent — stop the service for a clean copy. Backup is INCOMPLETE."
                    INCOMPLETE=1 ;;
                *)
                    WARN "tar failed for $dir (exit ${tar_rc}); the partial archive is removed and not recorded. Backup is INCOMPLETE."
                    INCOMPLETE=1; SKIP_RETENTION="tar failed for $dir"
                    rm -f "${BACKUP_PATH}/data_${name}.tar.gz"
                    continue ;;
            esac
            # Record source path so restore returns data to the exact same location
            echo "data_${name}.tar.gz=${dir}" >> "$MANIFEST"
        else
            WARN "Directory '$dir' not found; skipping. Backup is INCOMPLETE."
            # A typo or an unmounted data disk: none of today's backups holds that data.
            INCOMPLETE=1; SKIP_RETENTION="$dir does not exist"
        fi
    done
    LOG " Data directory backup completed."
}

# --- 3) Retention Policy ---
cleanup_old_backups() {
    if [ -n "$SKIP_RETENTION" ]; then
        WARN " [3/4] skipped retention because ${SKIP_RETENTION}: the older backups are kept."
        return
    fi
    LOG " [3/4] Applying Retention Policy (Keeping last $RETENTION_DAYS days)..."
    # Only the dated directories this job creates (YYYYMMDD_HHMMSS, see DATE above), only
    # at the first level, and never BACKUP_ROOT itself.
    find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d \
        -name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]' \
        -mtime +"$RETENTION_DAYS" -exec rm -rf {} +
    LOG " Cleanup finished."
}

# --- 4) Permissions ---
# umask only covers what THIS run created. BACKUP_ROOT and the backups from every
# earlier run (taken before this hardening, or with `sudo tar` under sudo's own
# 0022 umask) are still whatever they were, so tighten the whole tree — it is
# idempotent and the tree is small (a few files per daily backup).
harden_backup_perms() {
    LOG " [4/4] Tightening permissions under $BACKUP_ROOT (dirs 700, files 600)..."
    # Both passes are non-fatal and independent on purpose. BACKUP_ROOT can be
    # pointed at an NFS/SMB or shared directory (it is overridable from .env), where
    # a chmod on someone else's leftover file fails. Under `set -e` that would (a)
    # kill the run before the INCOMPLETE summary and the "Backup Location:" line,
    # so a perfectly good backup looks like a failed one with no diagnosis, and
    # (b) skip the file pass entirely — leaving every dump at 0644 in exactly the
    # environment that needs 0600 most. INCOMPLETE=1 keeps the non-zero exit for
    # cron, and the WARN below says which half failed.
    local perm_failed=0
    # find starts at BACKUP_ROOT itself, so the root directory is covered too.
    find "$BACKUP_ROOT" -type d -exec chmod 700 {} + || perm_failed=1
    find "$BACKUP_ROOT" -type f -exec chmod 600 {} + || perm_failed=1
    if [ "$perm_failed" -eq 1 ]; then
        WARN "Some files/directories under $BACKUP_ROOT could not be chmod'ed (see the errors above); they may still be world-readable. The backup content itself is unaffected. Backup is INCOMPLETE."
        INCOMPLETE=1
        return
    fi
    LOG " Permissions applied."
}

# --- Main Logic ---
LOG " Starting Full System Backup to ${BACKUP_PATH}..."
backup_db
backup_data_dirs
cleanup_old_backups
harden_backup_perms
if ! give_to_owner; then
    WARN "Cannot hand ${BACKUP_PATH} to ${BACKUP_OWNER}; the operator may be unable to delete it. Backup is INCOMPLETE."
    INCOMPLETE=1
fi

if [ "$INCOMPLETE" -eq 1 ]; then
    WARN "Backup finished but is INCOMPLETE — review the warnings above."
else
    LOG " Backup Process Finished Successfully."
fi

# The verdict must be on stdout. WARN goes to stderr, so `backup-tigerai.sh
# 2>/dev/null` swallows every INCOMPLETE warning and leaves only
# "Backup Location: ..." on screen — it reads as a clean success, with just
# rc=1 giving it away. Details stay on stderr; rc is still the gate.
RESULT_DONE=1
if [ "$INCOMPLETE" -eq 1 ]; then
    LOG "Result: INCOMPLETE — one or more items failed; see the warnings on stderr (exit code 1)"
else
    LOG "Result: OK"
fi
LOG "Backup Location: ${BACKUP_PATH}"

# Exit non-zero when incomplete so cron / callers can detect the failure.
if [ "$INCOMPLETE" -eq 1 ]; then
    exit 1
fi
