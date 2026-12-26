#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 06 host-setup (root steps)
# Path: deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/host-setup.sh
#
# Usage: sudo bash ../master-deploy.sh host-setup 06-rag-stack-docling-qdrant-mosquitto
#
# All platforms: create the docling / qdrant / mosquitto data directories and set their
#   owners (the list is in rag-dirs.sh); the root prerequisites of the @reboot monitor job
#   (python3-venv, removing the old root job; see rag-host.sh).
# AMD also: install git / make, create DOCLING_BUILD_DIR's parent and hand it to the
#   operator; the build itself is done by deploy.sh as a docker-group account.
# Idempotent; writes no stamp (master does).
# =====================================================================

# host-setup stamp version (lib/host-setup.sh reads this line with sed): bump it when the
# root steps change and existing hosts must re-run them.
# shellcheck disable=SC2034  # read by lib/host-setup.sh
HOST_SETUP_VERSION=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="TigerAI RAG"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
# shellcheck source=rag-dirs.sh
source "${SCRIPT_DIR}/rag-dirs.sh"
# shellcheck source=docling-image.sh
source "${SCRIPT_DIR}/docling-image.sh"
# shellcheck source=../lib/host-setup.sh
source "${SCRIPT_DIR}/../lib/host-setup.sh"
# shellcheck source=rag-host.sh
source "${SCRIPT_DIR}/rag-host.sh"
MASTER_CMD="sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup $(basename "$SCRIPT_DIR")"

[ $# -eq 0 ] || ERROR "Takes no arguments (got: $*). To rebuild the Docling image use deploy.sh build-docling."
[ "$(id -u)" -eq 0 ] || ERROR "needs root: ${MASTER_CMD}"
OPERATOR="${TIGER_HOST_SETUP_OPERATOR:-${SUDO_USER:-}}"
case "$OPERATOR" in ''|root) ERROR "Cannot tell the operator account (TIGER_HOST_SETUP_OPERATOR / SUDO_USER): run it through ${MASTER_CMD}" ;; esac

# BASE_DIR's owner is set by the stack-level host-setup; creating it here would make it root-owned.
[ -d "$BASE_DIR" ] || ERROR "$BASE_DIR does not exist: run the full sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup first"
umask 022
# Leave a directory alone when its owner already matches; -R only when new or wrong
# (qdrant holds many files, so re-runs on existing hosts do not rescan it).
# chown -R lands on each directory (MQTT_HOST_DIR comes from .env): check them all first, as
# written (a symlink to another disk is allowed and left alone), and a real directory also
# where it resolves to (a parent may be a symlink). The operator's home and BASE_DIR itself or
# above it are refused too; below BASE_DIR is normal.
while read -r owner _ dir; do
    if _why="$(tiger_path_unsafe_nofollow "$dir" "$OPERATOR")" || _why="$(_tiger_data_root_clash "$dir" 2 "$BASE_DIR")"; then
        ERROR "${dir} is refused: ${_why}; host-setup would chown it recursively. Fix BASE_DIR / MQTT_HOST_DIR in .env and re-run ${MASTER_CMD}"
    fi
    _d="$(realpath -ms -- "$dir")"
    [ -L "$_d" ] && continue
    if _why="$(tiger_path_unsafe "$_d" "$OPERATOR")"; then
        ERROR "${dir} is refused: ${_why}; host-setup would chown it recursively. Fix BASE_DIR / MQTT_HOST_DIR in .env and re-run ${MASTER_CMD}"
    fi
done < <(rag_dirs "$OPERATOR")
while read -r owner check dir; do
    dir="$(realpath -ms -- "$dir")"
    # Warn with the owner the deploy checks (* for qdrant), the same line pre-deploy prints.
    if _note="$(tiger_dir_link_note "$dir" "$check")"; then
        [ -z "$_note" ] || WARN "06: ${_note}"
        continue
    fi
    rag_dir_ok "$owner" "$dir" && continue
    mkdir -p "$dir"
    chown -R "$owner" "$dir"
    LOG "06: $dir owner → $owner"
done < <(rag_dirs "$OPERATOR")

rag_host_setup "$OPERATOR" "$SCRIPT_DIR"

if [ "$TIGER_PLATFORM" != "amd" ]; then
    LOG "06: ${TIGER_PLATFORM} needs no Docling build prerequisites (it pulls a published image)."
    exit 0
fi

if ! command -v git >/dev/null 2>&1 || ! command -v make >/dev/null 2>&1; then
    LOG "Installing git, make (needed to build the Docling ROCm image)"
    { apt-get update && apt-get install -y git make; } || ERROR "apt install of git / make failed"
fi

# .env may point DOCLING_BUILD_DIR elsewhere, so its parent may not belong to the operator:
# always create and hand it over here.
# The parent is handed to the operator and deploy.sh re-clones the directory: the same rule
# as rootless-migrate.sh (lib/host-setup.sh's tiger_docling_build_unsafe).
if _why="$(tiger_docling_build_unsafe "$DOCLING_BUILD_DIR" "$BASE_DIR")"; then
    ERROR "DOCLING_BUILD_DIR=${DOCLING_BUILD_DIR} is refused: ${_why}; host-setup would hand its parent to ${OPERATOR}. Use <BASE_DIR>/build/<name> (default <BASE_DIR>/build/docling-serve) or a directory of its own outside BASE_DIR, and re-run ${MASTER_CMD}"
fi
# The parent as written, the one pre-deploy.sh / deploy.sh check; when the directory itself is a
# symlink, its target's parent is left alone.
parent="$(dirname "$(realpath -ms -- "$DOCLING_BUILD_DIR")")"
mkdir -p "$parent"
chown "$OPERATOR":"$OPERATOR" "$parent"
LOG "06: $parent owner → $OPERATOR (re-run after changing DOCLING_BUILD_DIR: ${MASTER_CMD})"
