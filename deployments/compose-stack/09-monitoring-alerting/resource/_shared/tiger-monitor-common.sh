#!/usr/bin/env bash
# =====================================================================
# TigerAI Proactive Health Monitor (Unattended Ops) — shared body
# Path: deployments/compose-stack/09-monitoring-alerting/resource/_shared/tiger-monitor-common.sh
#
# Sourced by resource/<platform>/tiger-monitor.sh. Defines
# tiger_monitor_main() and does NOT call it — the entry point does, after
# appending its own SERVICES entries. No platform adds any today: the
# inference-backend endpoints are chosen here from TIGER_MONITOR_BACKEND, which
# deploy.sh resolves from INFERENCE_BACKEND and writes into the systemd unit.
#
# The -common.sh suffix is deliberate: tiger_res resolves
# resource/<platform>/ before resource/_shared/, so a platform entry point
# named tiger-monitor.sh that went missing would silently fall back to this
# file, which defines functions and calls nothing — the service would install,
# start, and monitor nothing while looking perfectly healthy.
#
# The arm64 version is taken as the base because it was the only complete
# one. What the other two were missing was not cosmetic:
#
#   - amd's check_and_notify() was an empty stub — a `local report=` line and
#     the comment "# Logic for health check...". No service list, no curl, no
#     mosquitto_pub. The systemd unit installed fine and looped every 60
#     seconds doing nothing at all, so amd hosts have never been monitored.
#   - nvidia had no "alarm on service failure" branch. It collected PASS/FAIL
#     per service and published the report, but only ever raised an alarm for
#     CPU overload, so a service going down produced no alert. It also
#     published the same health report twice.
#
# arm64 additionally defaulted HEARTBEAT_INTERVAL (the others hard-coded
# sleep 60) and timestamped the report.
#
# WARNING: this script must stay at the FIRST level of resource/_shared/.
# The `../..` below is a hard-coded depth.
# =====================================================================

# Guard: this file only defines functions. Running it directly would exit 0
# having monitored nothing — the exact failure the header warns about.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "[TigerAI Monitor ERROR] $(basename "${BASH_SOURCE[0]}") must be sourced by a platform entry point, not run directly." >&2
    exit 1
fi

# --- 0) Configuration ---
# Load order matches lib/common.sh's tiger_load_env. ${BASH_SOURCE[0]} points at
# THIS file even when sourced, so the paths stay independent of the entry point.
#
# WARNING: keep all three details. The env files are gitignored so the trailing
# CR must be stripped; `source` rather than `export $(... | xargs)`, which
# mangles values with whitespace or quotes; and a temp file rather than
# `source <(sed ...)`, which loads nothing under bash 3.2.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# <module>/resource/_shared/<this file>  ->  ../.. is the module directory.
TIGER_MODULE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"
TIGER_STACK_DIR="$(cd "${TIGER_MODULE_DIR}/.." && pwd -P)"

set -a
for _envfile in "${TIGER_STACK_DIR}/tiger-tuning.env" "${TIGER_STACK_DIR}/.env" "${TIGER_MODULE_DIR}/.env"; do
    if [ -f "$_envfile" ]; then
        _tmp=$(mktemp)
        sed 's/\r$//' "$_envfile" > "$_tmp"
        # shellcheck disable=SC1090
        source "$_tmp"
        rm -f "$_tmp"
    fi
done
set +a

MQTT_BROKER=${MQTT_BROKER:-"localhost"}
# The broker requires authentication. These must match what the mosquitto
# service in 06-rag-stack feeds to mosquitto_passwd — same variables, same
# defaults. Without them every publish below is rejected, and mosquitto_pub
# reports that on stderr while this script carries on regardless.
MQTT_USERNAME=${MQTT_USERNAME:-tigerai}
MQTT_PASSWORD=${MQTT_PASSWORD:-CHANGE_ME}
MQTT_PORT=${MQTT_PORT:-1883}
MQTT_TOPIC_HEALTH=${MQTT_TOPIC_HEALTH:-"tigerai/monitor/health"}
MQTT_TOPIC_ALARM=${MQTT_TOPIC_ALARM:-"tigerai/monitor/alarm"}
TARGET_HOST=${TARGET_HOST:-"localhost"}
HEARTBEAT_INTERVAL=${HEARTBEAT_INTERVAL:-60}
PROBE_TIMEOUT=${PROBE_TIMEOUT:-5}

# --- Logging -----------------------------------------------------------------
# WARNING: deliberately NOT lib/common.sh. This body runs as a long-lived
# systemd service, and common.sh's ERR trap would take the whole monitor down on
# the first failed probe.
if [ ! -f "${TIGER_STACK_DIR}/lib/log.sh" ]; then
    echo "[TigerAI Monitor ERROR] not found: ${TIGER_STACK_DIR}/lib/log.sh" >&2
    exit 1
fi
# shellcheck source-path=SCRIPTDIR/../../../lib
# shellcheck source=log.sh
source "${TIGER_STACK_DIR}/lib/log.sh"
# shellcheck disable=SC2034  # read by lib/log.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="TigerAI Monitor"

# Must come after TARGET_HOST is settled — expanded on assignment. Changed from
# the old hand-rolled LOG(): WARN now carries the target and goes to stderr.
# shellcheck disable=SC2034  # read by lib/log.sh's LOG/WARN/ERROR
TIGER_LOG_CONTEXT="(Target: ${TARGET_HOST})"

# Check dependencies. mosquitto-clients is installed by 09's host-setup; this only degrades.
# Missing: keep probing services locally rather than dying, but say so — silently
# skipping every publish would look exactly like a healthy stack with nothing to report.
MQTT_ENABLED=true
command -v mosquitto_pub &>/dev/null || {
    MQTT_ENABLED=false
    WARN "mosquitto_pub not found — MQTT publishing disabled, probing locally only. Install: sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup 09-monitoring-alerting"
}

# publish <topic> <payload>
#
# A failed publish is the ONLY signal that the broker is down: mosquitto has no
# HTTP endpoint for the service loop to probe. So it must not stay silent —
# before the merge these were bare `mosquitto_pub ... -s` calls with no
# credentials and no error handling, which meant a rejected or unreachable
# broker produced no alerts AND no complaint.
#
# Warn once per sweep; MQTT_WARNED is reset at the top of check_and_notify.
MQTT_WARNED=false
publish() {
    [ "$MQTT_ENABLED" = true ] || return 0
    if ! echo -e "$2" | mosquitto_pub -h "$MQTT_BROKER" -p "$MQTT_PORT" \
            -u "$MQTT_USERNAME" -P "$MQTT_PASSWORD" -t "$1" -s 2>/dev/null; then
        [ "$MQTT_WARNED" = true ] || WARN "MQTT publish failed (topic: $1) — broker ${MQTT_BROKER}:${MQTT_PORT} unreachable or credentials rejected. Alerts are NOT being delivered."
        MQTT_WARNED=true
    fi
    return 0
}

# probe <url> -> 0 on HTTP 2xx/3xx
#
# WARNING: -f is not optional. Without it curl exits 0 for ANY response, so a
# service answering 500 counted as healthy — the pre-merge script used a bare
# `curl -s` and reported PASS for anything still listening on the port.
probe() {
    curl -fs -k --max-time "$PROBE_TIMEOUT" "$1" >/dev/null 2>&1
}

# --- Service list (host-published ports of this stack) ---
# Ports read from the same variables the compose files use, so changing a port
# in .env does not leave the monitor probing the old one and reporting FAIL.
SERVICES=(
    "Portainer:http://$TARGET_HOST:${PORTAINER_PORT:-9000}/api/system/status"
    "pgAdmin:http://$TARGET_HOST:${PGADMIN_PORT:-8000}/misc/ping"
    "OpenWebUI:http://$TARGET_HOST:${OWUI_PORT:-8080}/health"
    "n8n:http://$TARGET_HOST:${N8N_PORT:-5678}/healthz/readiness"
    "Qdrant:http://$TARGET_HOST:${QDRANT_PORT:-6333}/healthz"
    "Docling:http://$TARGET_HOST:${HTTP_DOCLING_PORT:-5001}/health"
    "Grafana:http://$TARGET_HOST:${GRAFANA_PORT:-3000}/api/health"
    # Loki and cAdvisor host ports are hard-coded in 10-observability-grafana's
    # compose file ("3100:3100" / "8088:8080"), so there is no env var to use.
    "Loki:http://$TARGET_HOST:3100/ready"
    "cAdvisor:http://$TARGET_HOST:8088/healthz"
)

# Mutually-exclusive service groups ("Name:url1|url2"): PASS when ANY member
# answers. Lemonade RAG/EMBED take turns under tiger-mode, so exactly one of
# them is ever up.
SERVICES_ANY_OF=()

# Backend is decided by deploy.sh and written into the unit's Environment=; the daemon never re-resolves.
# Lemonade is probed on /live, not /health: /health is behind the API key and answers 401 when
# LEMONADE_API_KEY is set, which `curl -f` in probe() would report as FAIL.
case "${TIGER_MONITOR_BACKEND:-}" in
    ollama) SERVICES+=("Ollama:http://$TARGET_HOST:${OLLAMA_PORT:-11434}/") ;;
    lemonade)
        SERVICES+=("Lemonade_EDU:http://$TARGET_HOST:8800/live")
        SERVICES_ANY_OF+=("Lemonade_RAG_or_EMBED:http://$TARGET_HOST:8801/live|http://$TARGET_HOST:8802/live") ;;
esac

# Like 08: never guess. Old units carry no TIGER_MONITOR_BACKEND; probing a default would false-alarm.
tiger_monitor_backend_required() {
    case "${TIGER_MONITOR_BACKEND:-}" in
        ollama|lemonade) ;;
        "") ERROR "No inference backend (TIGER_MONITOR_BACKEND is empty; old units do not set it). Re-run bash ${TIGER_STACK_DIR}/09-monitoring-alerting/deploy.sh to reinstall the unit." ;;
        *)  ERROR "TIGER_MONITOR_BACKEND='${TIGER_MONITOR_BACKEND}' is not ollama|lemonade. Re-run bash ${TIGER_STACK_DIR}/09-monitoring-alerting/deploy.sh to reinstall the unit." ;;
    esac
}

check_and_notify() {
    local DATE=$(date "+%Y-%m-%d %H:%M:%S")
    MQTT_WARNED=false
    local full_report="Status Report ($DATE):\n"
    local has_failure=false
    local failed_services=""

    local name url
    for item in "${SERVICES[@]}"; do
        name="${item%%:*}"
        url="${item#*:}"
        if probe "$url"; then
            full_report+="[PASS] $name\n"
        else
            full_report+="[FAIL] $name\n"
            has_failure=true
            failed_services+="$name, "
        fi
    done

    # Mutually-exclusive groups: PASS when ANY member answers.
    # ${arr[@]+"${arr[@]}"} so an empty array is safe under `set -u`.
    for item in ${SERVICES_ANY_OF[@]+"${SERVICES_ANY_OF[@]}"}; do
        name="${item%%:*}"
        local group_ok=false
        for url in $(echo "${item#*:}" | tr '|' ' '); do
            probe "$url" && { group_ok=true; break; }
        done
        if [ "$group_ok" = true ]; then
            full_report+="[PASS] $name\n"
        else
            full_report+="[FAIL] $name\n"
            has_failure=true
            failed_services+="$name, "
        fi
    done

    # 1. Publish status to health topic
    publish "$MQTT_TOPIC_HEALTH" "$full_report"

    # 2. Alarm on failure
    if [ "$has_failure" = true ]; then
        LOG "${RED}ALERT: Services failed: $failed_services${NC}"
        publish "$MQTT_TOPIC_ALARM" "ALERT: Services down: $failed_services"
    fi

    # 3. Performance Intelligence
    # Check if CPU Load exceeds the allocated threads from Advisor
    local load_1=$(awk '{print $1}' /proc/loadavg)
    local threshold=${TIGER_CPU_THREADS:-2}
    
    if (( $(echo "$load_1 > $threshold" | bc -l) )); then
        local perf_msg="PERF_WARN: System load ($load_1) exceeds allocated profile threads ($threshold). Impacting AI inference speed."
        publish "$MQTT_TOPIC_ALARM" "$perf_msg"
        LOG " Performance bottleneck detected (Load: $load_1 > Lim: $threshold)"
    fi
}

# Dispatcher. The platform entry point calls this after appending its own
# SERVICES entries.
# install / uninstall manage the operator's systemd --user unit; they work under sudo or as a plain account.
tiger_monitor_main() {
local unit="tiger-monitor.service" tmp
# The old root unit; removing it needs root and belongs to 09's host-setup.
local legacy="/etc/systemd/system/$unit"
# uninstall must still work on a host whose unit carries no backend.
case "${1:-}" in once|start|install) tiger_monitor_backend_required ;; esac
case "${1:-}" in
    install|uninstall)
        # Loaded only for these two: the long-running start does not need it.
        # shellcheck source=../../../lib/host-setup.sh
        source "${TIGER_STACK_DIR}/lib/host-setup.sh"
        TIGER_HOST_SETUP_HINT="sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup 09-monitoring-alerting"
        ;;
esac
case "${1:-}" in
    once)
        check_and_notify
        ;;
    start)
        LOG "Starting unattended monitoring loop..."
        while true; do
            check_and_notify
            sleep "$HEARTBEAT_INTERVAL"
        done
        ;;
    install)
        [ ! -e "$legacy" ] || ERROR "The old root unit ${legacy} is still there and would run twice — run first: ${TIGER_HOST_SETUP_HINT}"
        LOG "Installing as a systemd --user service..."
        # No Environment=TIGER_PLATFORM: this body no longer sources
        # lib/common.sh, and ExecStart points at resource/<platform>/
        # tiger-monitor.sh, which exports the platform itself.
        #
        # ExecStart must be the PLATFORM ENTRY POINT, not this shared body.
        # TIGER_MONITOR_ENTRY is set by the entry point before it sources this
        # file. Pointing systemd at _shared/ would start a script that defines
        # functions and calls nothing.
        local entry="${TIGER_MONITOR_ENTRY:?TIGER_MONITOR_ENTRY not set by the platform entry point}"
        tmp="$(mktemp)"
        # A user manager cannot order itself After= system units (network.target,
        # mosquitto.service); until the broker is up, Restart=always retries.
        cat > "$tmp" <<EOF
[Unit]
Description=TigerAI Proactive Health Monitor

[Service]
Type=simple
WorkingDirectory=$(dirname "$entry")
ExecStart=${entry} start
Restart=always
RestartSec=30
Environment=TIGER_MONITOR_BACKEND=${TIGER_MONITOR_BACKEND}

[Install]
WantedBy=default.target
EOF
        # The helper enables, then restarts: enable --now does not restart a unit that is
        # already running, so an upgraded unit would keep the old daemon without a backend.
        tiger_op_unit_install "$unit" "$tmp" || { rm -f "$tmp"; ERROR "Installing the systemd --user ${unit} failed (see the message above)"; }
        rm -f "$tmp"
        LOG "systemd --user service installed and started (journalctl --user -u ${unit})."
        ;;
    uninstall)
        LOG "Removing the systemd --user service..."
        # Without the unit file the helper returns 0 and calls no systemctl, so re-running
        # deploy.sh down by hand stays idempotent.
        tiger_op_unit_remove "$unit" || ERROR "Removing the systemd --user ${unit} failed (see the message above)"
        if [ -e "$legacy" ]; then
            if [ "$(id -u)" -eq 0 ]; then
                systemctl disable --now "$unit"
                rm -f "$legacy"
                systemctl daemon-reload
            else
                WARN "The old root unit ${legacy} is still there (and still sends ALARMs) — remove it: ${TIGER_HOST_SETUP_HINT}"
            fi
        fi
        LOG "systemd service removed."
        ;;
    *)
        echo "Usage: $0 {once | start | install | uninstall}"
        ;;
esac
}
