#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 05 host-setup (root steps)
# Path: deployments/compose-stack/05-automation-n8n/host-setup.sh
#
# Usage: sudo bash ../master-deploy.sh host-setup 05-automation-n8n
#
# Creates the n8n data directories and sets their owners: N8N_DIR's parent goes to the
# operator, N8N_DIR / FILES_DIR to the container's uid 1000 (775).
# The deploy only checks them (pre-deploy.sh). Idempotent; writes no stamp (master does).
# Re-run it after changing N8N_DIR / FILES_DIR.
# =====================================================================

# host-setup stamp version (lib/host-setup.sh reads this line with sed): bump it when the
# root steps change and existing hosts must re-run them.
# shellcheck disable=SC2034  # read by lib/host-setup.sh
HOST_SETUP_VERSION=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="TigerAI n8n"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
# shellcheck source=../lib/host-setup.sh
source "${SCRIPT_DIR}/../lib/host-setup.sh"
MASTER_CMD="sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup $(basename "$SCRIPT_DIR")"

# Same defaults as deploy.sh and pre-deploy.sh.
N8N_DIR="${N8N_DIR:-/home/wrt/TigerAI/node/n8n}"
FILES_DIR="${FILES_DIR:-/home/wrt/TigerAI/node/n8n/files}"

[ $# -eq 0 ] || ERROR "Takes no arguments (got: $*)"
[ "$(id -u)" -eq 0 ] || ERROR "needs root: ${MASTER_CMD}"
OPERATOR="${TIGER_HOST_SETUP_OPERATOR:-${SUDO_USER:-}}"
case "$OPERATOR" in ''|root) ERROR "Cannot tell the operator account (TIGER_HOST_SETUP_OPERATOR / SUDO_USER): run it through ${MASTER_CMD}" ;; esac

# chown -R lands on both directories: check them, then the parent, after normalising
# (N8N_DIR=/srv/aa/.. is /srv).
# A symlink (last component) to another disk is allowed and left alone, as the old deploy
# did; a real directory is also checked where it resolves to (a parent may be a symlink).
# The operator's home and BASE_DIR itself or above it are refused too; below BASE_DIR is normal.
_base="${BASE_DIR:-/home/wrt/TigerAI}"
_links=" "
for _v in N8N_DIR FILES_DIR; do
    _raw="${!_v}"
    if _why="$(tiger_path_unsafe_nofollow "$_raw" "$OPERATOR")" || _why="$(_tiger_data_root_clash "$_raw" 2 "$_base")"; then
        ERROR "${_v}=${_raw} is refused: ${_why}; host-setup would hand it and everything in it to uid 1000. Point ${_v} in .env at a directory of its own and re-run ${MASTER_CMD}"
    fi
    printf -v "$_v" '%s' "$(realpath -ms -- "$_raw")"
    if _note="$(tiger_dir_link_note "${!_v}" 1000:1000)"; then
        [ -z "$_note" ] || WARN "05: ${_note}"
        _links="${_links}${_v} "
    elif _why="$(tiger_path_unsafe "${!_v}" "$OPERATOR")"; then
        ERROR "${_v}=${_raw} is refused: ${_why}; host-setup would hand it and everything in it to uid 1000. Point ${_v} in .env at a directory of its own and re-run ${MASTER_CMD}"
    fi
done
parent="$(dirname "$N8N_DIR")"
# The parent is handed to the operator: never /, a top-level or a system directory.
if _why="$(tiger_path_unsafe "$parent")"; then
    ERROR "N8N_DIR's parent ${parent} is refused: ${_why}; host-setup would hand it to ${OPERATOR}. Put N8N_DIR at least two levels below a non-system directory (default /home/wrt/TigerAI/node/n8n) and re-run ${MASTER_CMD}"
fi
# The parent is the one written in .env (pre-deploy checks the same one), not the link's target's.
mkdir -p "$parent"
chown "$OPERATOR":"$OPERATOR" "$parent"
LOG "05: $parent → $OPERATOR"
for _v in N8N_DIR FILES_DIR; do
    case "$_links" in *" $_v "*) LOG "05: ${!_v} is a symlink; host-setup leaves it and its target alone."; continue ;; esac
    mkdir -p "${!_v}"
    # -R keeps the old deploy's behaviour: files root created later go back to 1000 too
    # (only here in host-setup, not on every deploy).
    chown -R 1000:1000 "${!_v}"
    chmod -R 775 "${!_v}"
    LOG "05: ${!_v} → 1000:1000 775"
done
