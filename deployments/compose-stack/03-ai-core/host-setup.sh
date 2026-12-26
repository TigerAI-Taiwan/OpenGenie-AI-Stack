#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 03-ai-core host-setup (root steps)
# Path: deployments/compose-stack/03-ai-core/host-setup.sh
#
# Usage: sudo bash ../master-deploy.sh host-setup 03-ai-core
#
# Only INFERENCE_BACKEND=lemonade (AMD) has work to do: create MODELS_DIR and chown -R it
# to the operator (what the old lemonade deploy's prep_dirs did).
# Idempotent; writes no stamp (master does).
# =====================================================================

# host-setup stamp version (lib/host-setup.sh reads this line with sed): bump it when the
# root steps change and existing hosts must re-run them.
# shellcheck disable=SC2034  # read by lib/host-setup.sh
HOST_SETUP_VERSION=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="TigerAI AI Core"
# The module-level .env is lemonade/.env: MODELS_DIR and INFERENCE_BACKEND are read from the same file as the lemonade deploy.
TIGER_MODULE_DIR="${SCRIPT_DIR}/lemonade"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
# shellcheck source=../lib/host-setup.sh
source "${SCRIPT_DIR}/../lib/host-setup.sh"
MASTER_CMD="sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup 03-ai-core"

[ $# -eq 0 ] || ERROR "Takes no arguments (got: $*)."
[ "$(id -u)" -eq 0 ] || ERROR "needs root: ${MASTER_CMD}"

# Raw value only (as pre-deploy); the effective backend is decided by the deploy.
reason="$(tiger_inference_backend_validate "${INFERENCE_BACKEND:-}" "$TIGER_PLATFORM" 2>&1)" \
    || ERROR "${reason}. Fix INFERENCE_BACKEND in ${TIGER_STACK_DIR}/.env and re-run: ${MASTER_CMD}"
if [ "${INFERENCE_BACKEND:-}" != "lemonade" ]; then
    LOG "03: INFERENCE_BACKEND=${INFERENCE_BACKEND:-(unset)}, no host steps needed."
    exit 0
fi

OPERATOR="${TIGER_HOST_SETUP_OPERATOR:-${SUDO_USER:-}}"
case "$OPERATOR" in ''|root) ERROR "Cannot tell the operator account (TIGER_HOST_SETUP_OPERATOR / SUDO_USER): run it through ${MASTER_CMD}" ;; esac
id -u "$OPERATOR" >/dev/null 2>&1 || ERROR "No account '${OPERATOR}' on this host"
getent group "$OPERATOR" >/dev/null 2>&1 || ERROR "No group '${OPERATOR}' on this host (chown ${OPERATOR}:${OPERATOR} needs the same-named group)"

MODELS_DIR=${MODELS_DIR:-/home/wrt/TigerAI/models}
BASE_DIR=${BASE_DIR:-/home/wrt/TigerAI}
# chown -R lands on MODELS_DIR itself: never /, a top-level or a system directory. Checked as
# written first (a symlink to another disk is allowed and left alone), then, for a real
# directory, where it resolves to (a parent may be a symlink).
_refuse() {
    ERROR "MODELS_DIR=${MODELS_DIR} is refused: $1; host-setup would hand it and everything in it to ${OPERATOR}. Point MODELS_DIR in .env at a directory of its own (default /home/wrt/TigerAI/models) and re-run ${MASTER_CMD}"
}
# The operator's home and BASE_DIR itself or above it are refused too (the whole tree would be
# handed over); below BASE_DIR is the normal place.
if _why="$(tiger_path_unsafe_nofollow "$MODELS_DIR" "$OPERATOR")" || _why="$(_tiger_data_root_clash "$MODELS_DIR" 2 "$BASE_DIR")"; then _refuse "$_why"; fi
_raw="$MODELS_DIR"
MODELS_DIR="$(realpath -ms -- "$MODELS_DIR")"
if _note="$(tiger_dir_link_note "$MODELS_DIR" "$OPERATOR:$OPERATOR")"; then
    [ -z "$_note" ] || WARN "03: ${_note}"
    LOG "03: ${MODELS_DIR} is a symlink; host-setup leaves it and its target alone."
    exit 0
fi
if _why="$(tiger_path_unsafe "$MODELS_DIR" "$OPERATOR")"; then MODELS_DIR="$_raw"; _refuse "$_why"; fi
# BASE_DIR's owner is set by the stack-level host-setup; creating it here would make it root-owned.
case "$MODELS_DIR" in
    "$BASE_DIR"/*) [ -d "$BASE_DIR" ] || ERROR "$BASE_DIR does not exist: run the full sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup first" ;;
esac

( umask 022; mkdir -p "$MODELS_DIR" )
# -R every time, as before: there are few model files, and it repairs files root wrote into it.
chown -R "$OPERATOR":"$OPERATOR" "$MODELS_DIR"
LOG "03: ${MODELS_DIR} owner → ${OPERATOR} (re-run after changing MODELS_DIR: ${MASTER_CMD})"
