#!/usr/bin/env bash
# =====================================================================
# TigerAI — 06 host layer: the venv and the @reboot monitor job
# Path: deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/rag-host.sh
#
# No side effects: only defines variables and functions; callers source lib/log.sh
# (or common.sh) and lib/host-setup.sh first.
#   rag_venv_ok <venv dir>                    no privileges: 0 when the venv exists or python3 -m venv works
#   rag_python_env <venv dir> <hint>          create the venv as the operator and install aiomqtt / python-dotenv;
#                                             ERROR pointing at <hint> on failure
#   rag_host_setup <operator> <module dir>    for host-setup (root): python3-venv, remove the old root
#                                             monitor job, hand the old .venv / log to the operator
#   rag_legacy_cron_check <stack> <module dir>  1 when the old root monitor job may still be there
#                                             (blocks installing a duplicate)
# =====================================================================

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "rag-host.sh must be sourced, not executed" >&2
    exit 1
fi

# shellcheck disable=SC2034  # read by resource/_shared/setup-cron.sh
RAG_CRON_MONITOR="rag-monitor"

rag_venv_ok() {
    local tmp rc=0
    [ -f "$1/bin/activate" ] && [ -x "$1/bin/python3" ] && return 0
    tmp="$(mktemp -d)" || return 1
    python3 -m venv "$tmp/v" >/dev/null 2>&1 || rc=1
    rm -rf "$tmp"
    return "$rc"
}

# The venv is created as the operator so it belongs to the operator.
rag_python_env() {
    local venv="$1" hint="$2"
    if [ -d "$venv" ] && [ ! -f "$venv/bin/activate" ]; then
        LOG "Removing the broken $venv"
        tiger_op_run rm -rf "$venv" || ERROR "Cannot delete the broken ${venv} (not owned by the operator?). Run first: ${hint}"
    fi
    if [ ! -f "$venv/bin/activate" ]; then
        tiger_op_run python3 -m venv "$venv" || ERROR "python3 -m venv failed (python3-venv missing?). Run first: ${hint}"
    fi
    tiger_op_run "$venv/bin/python3" -m pip install -q --upgrade pip aiomqtt python-dotenv \
        || ERROR "pip install of aiomqtt / python-dotenv failed (if ${venv} is not owned by the operator, run first: ${hint})"
}

# Root reads root's crontab directly; a plain account cannot, so it relies on the 06 stamp
# (host-setup removes the old line).
rag_legacy_cron_check() {
    local stack="$1" mod="$2" cur
    if [ "$(id -u)" -ne 0 ]; then
        tiger_host_setup_check "$stack" "$(basename "$mod")" >&2
        return
    fi
    cur="$(_tiger_cron_read root)" || { echo "Cannot read root's crontab; cannot confirm the old job is gone." >&2; return 1; }
    case "$cur" in *monitor_device.py*) echo "root's crontab still has the old monitor_device.py job." >&2; return 1 ;; esac
}

rag_host_setup() {
    local op="$1" mod="$2" p
    case "$op" in ''|root|*[!A-Za-z0-9._-]*) ERROR "Invalid operator account: '${op}'" ;; esac

    if ! rag_venv_ok "$mod/.venv"; then
        LOG "06: installing python3-venv (the @reboot monitor job's venv needs it)"
        { apt-get update && apt-get install -y python3-venv; } || ERROR "apt install of python3-venv failed"
    fi

    # Old releases put the job in root's crontab; the deploy now installs it in the operator's,
    # and keeping both would run it twice.
    tiger_host_setup_cron_remove root monitor_device.py || ERROR "Removing monitor_device.py from root's crontab failed"

    # The venv and log the old release created as root: the operator's pip and the cron
    # redirect would get Permission denied unless they are handed over.
    for p in "$mod/.venv" "$mod/device_monitor.log"; do
        [ -e "$p" ] && [ "$(stat -c %U "$p")" != "$op" ] || continue
        chown -R "$op": "$p" || ERROR "chown ${p} failed"
        LOG "06: $p owner → $op"
    done
}
