#!/usr/bin/env bash
# =====================================================================
# TigerAI Phase 06 — RAG stack pre-deploy (read-only)
# Path: deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/pre-deploy.sh
#
# Checks that QDRANT_API_KEY, QDRANT_READ_ONLY_API_KEY and MQTT_PASSWORD hold
# real values. The two Qdrant keys being equal is only a WARN, not a block.
# Also checks that the data directories exist with the right owners (host-setup's job; the
# list is in rag-dirs.sh), and on AMD, while the Docling image is not built yet (or docker
# cannot tell), the build prerequisites (also host-setup's job).
# Read-only: writes nothing; the only docker call is an image inspect on AMD.
# Scope ($1): all (default; master's all / app / pre-deploy) also checks the host layer —
#             the 06 host-setup stamp and python3 -m venv;
#             services (deploy.sh starting services) skips it: only the @reboot job master's all installs needs it.
# Exit codes: 0 all set / 1 something is missing / 2 the check could not run (unknown scope,
#             unreadable required stamp version)
# Output: one `[MISSING] 06-rag-stack/<name> — <reason>` per missing item,
#         followed by indented commands; the last line is `PRE-DEPLOY 06-rag-stack: N missing`.
# =====================================================================

# shellcheck disable=SC2016  # the $(...) in the printed fix commands must stay literal
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="Phase-06"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
MOD="06-rag-stack"
SCOPE="${1:-all}"
case "$SCOPE" in all|services) ;; *) echo "[${MOD}] unknown scope: ${SCOPE} (all|services)" >&2; exit 2 ;; esac
ENV_FILE="${TIGER_STACK_DIR}/.env"

# 6333 is bound to 0.0.0.0 (the LAN plaintext path is kept on purpose), so the
# API key is the only access control; an empty key means no authentication at
# all, with no symptom. Both keys are always checked.
missing=0
for k in QDRANT_API_KEY QDRANT_READ_ONLY_API_KEY; do
    is_placeholder "${!k:-}" || continue
    missing=$((missing + 1))
    printf '[MISSING] %s/%s — not set or still a placeholder; Qdrant would accept requests without authentication\n' "$MOD" "$k"
    if [ "$k" = QDRANT_API_KEY ]; then
        printf '    # Do not change it on a host that already has a real value: the OpenWebUI and n8n credentials both carry this key\n'
    else
        printf '    # Generate it separately from QDRANT_API_KEY; the two must differ\n'
    fi
    printf '    # Writes %s; delete the line from %s/.env if it is there — it overrides the stack .env:\n' "$ENV_FILE" "$SCRIPT_DIR"
    printf '    if grep -q "^%s=" "%s"; then sed -i "s|^%s=.*|%s=$(openssl rand -hex 32)|" "%s"; else { echo; echo "%s=$(openssl rand -hex 32)"; } >> "%s"; fi\n' \
        "$k" "$ENV_FILE" "$k" "$k" "$ENV_FILE" "$k" "$ENV_FILE"
done

qdrant_missing=$missing

# Check the effective value: mirror compose's ${MQTT_PASSWORD:-CHANGE_ME}, so
# unset or empty lands on the placeholder and is blocked.
if is_placeholder "${MQTT_PASSWORD:-CHANGE_ME}"; then
    missing=$((missing + 1))
    printf '[MISSING] %s/MQTT_PASSWORD — not set or still a placeholder; mosquitto would accept the public string CHANGE_ME as the password of %s\n' "$MOD" "${MQTT_USERNAME:-tigerai}"
    printf '    # Used by: the mosquitto password file and healthcheck (06 docker-compose.base.yaml), 06 monitor_device.py, 09 tiger-monitor\n'
    printf '    # After changing it: redeploy 06 (the password file is regenerated when the container is recreated), then restart\n'
    printf '    #   monitor_device.py (a @reboot job in the operator'"'"'s crontab: reboot, or kill it and re-run the cron line) and, as the operator: systemctl --user restart tiger-monitor.service\n'
    printf '    # If a real value is already set elsewhere (stack .env or 06/.env), put back the value in use instead of inventing one\n'
    printf '    # Fresh install only (writes %s; delete the line from %s/.env if it is there — it overrides the stack level):\n' "$ENV_FILE" "$SCRIPT_DIR"
    printf '    if grep -q "^MQTT_PASSWORD=" "%s"; then sed -i "s|^MQTT_PASSWORD=.*|MQTT_PASSWORD=$(openssl rand -hex 32)|" "%s"; else { echo; echo "MQTT_PASSWORD=$(openssl rand -hex 32)"; } >> "%s"; fi\n' \
        "$ENV_FILE" "$ENV_FILE" "$ENV_FILE"
fi

# shellcheck source=rag-dirs.sh
source "${SCRIPT_DIR}/rag-dirs.sh"
# shellcheck source=../lib/host-setup.sh
source "${SCRIPT_DIR}/../lib/host-setup.sh"
hs_cmd="sudo bash ${TIGER_STACK_DIR}/master-deploy.sh host-setup $(basename "$SCRIPT_DIR")"
while read -r _ owner dir; do
    dir="$(realpath -ms -- "$dir")"
    # host-setup leaves a symlink and its target alone, so pointing at it would not help.
    if _note="$(tiger_dir_link_note "$dir" "$owner")"; then
        if [ -n "$_note" ]; then
            missing=$((missing + 1))
            printf '[MISSING] %s/data-dir — %s\n' "$MOD" "$_note"
        fi
        continue
    fi
    rag_dir_ok "$owner" "$dir" && continue
    missing=$((missing + 1))
    # Through a symlink the operator cannot traverse: the directory may well exist.
    if [ ! -d "$dir" ] && _note="$(tiger_dir_blocked_note "${SUDO_USER:-${USER:-$(id -un)}}" "$dir")"; then
        printf '[MISSING] %s/data-dir — %s\n' "$MOD" "$_note"
        continue
    fi
    if [ "$owner" = '*' ]; then reason="does not exist"; else reason="does not exist or is not owned by $owner"; fi
    printf '[MISSING] %s/data-dir — %s %s\n' "$MOD" "$dir" "$reason"
    printf '    %s\n' "$hs_cmd"
done < <(rag_dirs "${SUDO_USER:-${USER:-wrt}}")

# AMD builds docling locally: check the prerequisites only while the image does not exist yet,
# pointing at host-setup.
if [ "$TIGER_PLATFORM" = "amd" ]; then
    # shellcheck source=docling-image.sh
    source "${SCRIPT_DIR}/docling-image.sh"
    # When docker cannot tell, assume a build is needed.
    if ! docker image inspect "$DOCLING_IMAGE" >/dev/null 2>&1; then
        build_parent="$(dirname "$DOCLING_BUILD_DIR")"
        if ! [ -d "$build_parent" ] || ! [ -w "$build_parent" ]; then
            missing=$((missing + 1))
            printf '[MISSING] %s/docling-build-dir — %s does not exist or %s cannot write to it (needed to build %s)\n' "$MOD" "$build_parent" "$(id -un)" "$DOCLING_IMAGE"
            printf '    %s\n' "$hs_cmd"
        fi
        for c in git make; do
            command -v "$c" >/dev/null 2>&1 && continue
            missing=$((missing + 1))
            printf '[MISSING] %s/%s — not installed (needed to build %s)\n' "$MOD" "$c" "$DOCLING_IMAGE"
            printf '    %s\n' "$hs_cmd"
        done
    fi
fi

# Host layer: the stamp (root's crontab is unreadable to a plain account) and python3 -m venv.
if [ "$SCOPE" = all ]; then
    # shellcheck source=../lib/host-setup.sh
    source "${SCRIPT_DIR}/../lib/host-setup.sh"
    # shellcheck source=rag-host.sh
    source "${SCRIPT_DIR}/rag-host.sh"
    rc=0; tiger_host_setup_check "$TIGER_STACK_DIR" "$(basename "$SCRIPT_DIR")" || rc=$?
    case "$rc" in 0) ;; 1) missing=$((missing + 1)) ;; *) exit 2 ;; esac
    if ! rag_venv_ok "${SCRIPT_DIR}/.venv"; then
        missing=$((missing + 1))
        printf '[MISSING] %s/python3-venv — python3 -m venv does not work (the @reboot monitor job'"'"'s venv cannot be created)\n' "$MOD"
        printf '    %s\n' "$hs_cmd"
    fi
fi

# Equal keys are not blocked, only flagged: Qdrant checks the admin key first, so
# a read-only key equal to it has write access. Checked only once both are real,
# otherwise two CHANGE_ME values would always match and be reported twice.
if [ "$qdrant_missing" -eq 0 ] && [ "$QDRANT_API_KEY" = "$QDRANT_READ_ONLY_API_KEY" ]; then
    WARN "QDRANT_API_KEY and QDRANT_READ_ONLY_API_KEY are equal — the read-only key has write access; deploying anyway. To fix, change only the read-only key (QDRANT_READ_ONLY_API_KEY=\$(openssl rand -hex 32)), then run bash ${SCRIPT_DIR}/deploy.sh qdrant."
fi

printf 'PRE-DEPLOY %s: %d missing\n' "$MOD" "$missing"
[ "$missing" -eq 0 ] || exit 1
