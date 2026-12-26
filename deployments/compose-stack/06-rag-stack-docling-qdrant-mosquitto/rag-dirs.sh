#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 06 data directories and their owners
# Path: deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/rag-dirs.sh
#
# No side effects: only defines variables and functions. host-setup.sh creates the
# directories, pre-deploy.sh / deploy.sh check them, all from this one list
# (source lib/common.sh first so .env is loaded).
#   rag_dirs <operator>            one line per directory: "<owner set by host-setup> <owner checked on deploy> <dir>";
#                                  an owner is uid:gid, user:user or * (not checked)
#   rag_dir_ok <owner|*> <dir>     0 when the directory exists with that owner (no privileges, stat only)
# =====================================================================

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "rag-dirs.sh must be sourced, not executed" >&2
    exit 1
fi

BASE_DIR=${BASE_DIR:-/home/wrt/TigerAI}
MQTT_HOST_DIR="${MQTT_HOST_DIR:-$BASE_DIR/mosquitto}"

# docling-serve runs as 1001 and mosquitto as 1883; qdrant runs as root, so it goes to the
# operator as before but is not checked on deploy (a deploy by root logged in directly must pass too).
rag_dirs() {
    printf '%s %s %s\n' \
        1001:1001 1001:1001 "$BASE_DIR/docling" \
        "$1:$1" '*' "$BASE_DIR/qdrant" \
        1883:1883 1883:1883 "$MQTT_HOST_DIR"
    # When MQTT_HOST_DIR is a symlink the operator owns its target: do not create, chown or check data / log below it.
    [ -L "$(realpath -ms -- "$MQTT_HOST_DIR")" ] && return 0
    printf '%s %s %s\n' \
        1883:1883 1883:1883 "$MQTT_HOST_DIR/data" \
        1883:1883 1883:1883 "$MQTT_HOST_DIR/log"
}

rag_dir_ok() {
    local fmt='%u:%g'
    [ "$1" != '*' ] || { [ -d "$2" ]; return; }
    case "$1" in *[!0-9:]*) fmt='%U:%G' ;; esac
    [ -d "$2" ] && [ "$(stat -L -c "$fmt" "$2" 2>/dev/null)" = "$1" ]
}
