#!/usr/bin/env bash
# =====================================================================
# TigerAI Phase 03 — Lemonade pre-deploy (read-only)
# Path: deployments/compose-stack/03-ai-core/lemonade/pre-deploy.sh
#
# With INFERENCE_BACKEND=lemonade (AMD only), checks that MODELS_DIR exists and is owned by
# the operator (host-setup 03-ai-core creates it). No privileges needed; never calls docker.
# Exit codes: 0 all set / 1 something is missing / 2 the check could not run
# deploy.sh also runs this file before its start actions, as a defence in depth.
# =====================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="Phase-03"
# shellcheck source=../../lib/common.sh
source "${SCRIPT_DIR}/../../lib/common.sh"
# shellcheck source=../../lib/host-setup.sh
source "${SCRIPT_DIR}/../../lib/host-setup.sh"
MOD="03-ai-core/lemonade"
MASTER_CMD="sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup 03-ai-core"

# Raw value only; an invalid value is reported by 03-ai-core/pre-deploy.sh.
if [ "${INFERENCE_BACKEND:-}" != "lemonade" ] || [ "$TIGER_PLATFORM" != "amd" ]; then
    printf 'PRE-DEPLOY %s: INFERENCE_BACKEND=%s, not checked\n' "$MOD" "${INFERENCE_BACKEND:-(unset)}"
    exit 0
fi

MODELS_DIR=${MODELS_DIR:-/home/wrt/TigerAI/models}
missing=0
# The same account the old deploy chown'ed to (${SUDO_USER:-$USER}); under sudo, SUDO_USER.
op="${SUDO_USER:-}"
case "$op" in ''|root) op="$(id -un)" ;; esac

# Normalised as host-setup does (.. and // removed, symlinks kept).
MODELS_DIR="$(realpath -ms -- "$MODELS_DIR")"
if [ -L "$MODELS_DIR" ] && [ "$op" != root ]; then
    # host-setup leaves a symlink and its target alone, so pointing at it would not help.
    if _note="$(tiger_dir_link_note "$MODELS_DIR" "${op}:${op}")" && [ -n "$_note" ]; then
        missing=$((missing + 1))
        printf '[MISSING] %s/MODELS_DIR — %s\n' "$MOD" "$_note"
    fi
elif [ ! -d "$MODELS_DIR" ]; then
    missing=$((missing + 1))
    printf '[MISSING] %s/MODELS_DIR — %s does not exist (host-setup creates it and hands it to the operator)\n' "$MOD" "$MODELS_DIR"
    printf '    %s\n' "$MASTER_CMD"
elif [ "$op" != "root" ]; then
    gid="$(getent group "$op" | cut -d: -f3 || true)"
    if [ -z "$gid" ]; then
        echo "[${MOD}] no group named like the account ${op} on this host; cannot judge the owner of ${MODELS_DIR}." >&2
        exit 2
    fi
    want="$(id -u "$op"):${gid}"
    have="$(stat -c %u:%g "$MODELS_DIR")"
    if [ "$have" != "$want" ]; then
        missing=$((missing + 1))
        printf '[MISSING] %s/MODELS_DIR — %s is owned by %s, should be %s (%s:%s); re-run it after changing MODELS_DIR too\n' \
            "$MOD" "$MODELS_DIR" "$have" "$want" "$op" "$op"
        printf '    %s\n' "$MASTER_CMD"
    fi
fi

printf 'PRE-DEPLOY %s: %d missing\n' "$MOD" "$missing"
[ "$missing" -eq 0 ] || exit 1
