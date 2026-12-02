#!/usr/bin/env bash
# =====================================================================
# TigerAI Phase 05 — n8n pre-deploy (read-only)
# Path: deployments/compose-stack/05-automation-n8n/pre-deploy.sh
#
# Checks that the n8n encryption key, database password and SearXNG secret hold
# real values, and — only when N8N_AI_ASSISTANT_ENABLED is true (the default) —
# the three sandbox keys.
# COMPOSE_PROFILES must not be set at all (it would bypass that switch).
# Also checks the owners of the data directories (created by host-setup.sh).
# Read-only: writes nothing and never calls docker.
# Exit codes: 0 all set / 1 something is missing / 2 the check could not run (the operator's uid is unknown)
# Output: one `[MISSING] 05-automation-n8n/<name> — <reason>` per missing item,
#         followed by indented guidance; the last line is
#         `PRE-DEPLOY 05-automation-n8n: N missing`.
# =====================================================================

# shellcheck disable=SC2016  # the $(...) in the printed fix commands must stay literal
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # read by lib/common.sh's LOG/WARN/ERROR
TIGER_LOG_PREFIX="Phase-05"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
# shellcheck source=../lib/host-setup.sh
source "${SCRIPT_DIR}/../lib/host-setup.sh"
MOD="05-automation-n8n"
ENV_FILE="${TIGER_STACK_DIR}/.env"
# Same default as deploy.sh and the compose volume.
N8N_DIR="${N8N_DIR:-/home/wrt/TigerAI/node/n8n}"
FILES_DIR="${FILES_DIR:-/home/wrt/TigerAI/node/n8n/files}"

missing=0
# Same defaults as deploy.sh; printed into the fix commands below.
db_ctr="${DB_POSTGRESDB_HOST:-postgres}"
db_user="${DB_POSTGRESDB_USER:-${PG_USER:-adm}}"
db_name="${DB_POSTGRESDB_DATABASE:-n8n}"
db_schema="${DB_POSTGRESDB_SCHEMA:-public}"

# --- Encryption key ----------------------------------------------------------
# Only the new name counts. compose still falls back to N8N_SECRET, but this is
# the one place that can insist .env be migrated. Unset or empty lands on the
# compose default, which here IS the placeholder CHANGE_ME — and n8n would
# encrypt every credential with it and start with no symptom.
if is_placeholder "${N8N_ENCRYPTION_KEY:-}"; then
    missing=$((missing + 1))
    printf '[MISSING] %s/N8N_ENCRYPTION_KEY — not set or still a placeholder; n8n would encrypt every credential with the literal CHANGE_ME, with no symptom\n' "$MOD"
    # Must never read as "just set some key": an operator still on the old name,
    # or with credentials already encrypted, would generate a fresh one and orphan them.
    printf '    # If .env still has N8N_SECRET, that is this key'"'"'s former name: rename it to N8N_ENCRYPTION_KEY,\n'
    printf '    #   keep the value EXACTLY as it is, and delete the old line:\n'
    printf '    #     -N8N_SECRET=<your current value>\n'
    printf '    #     +N8N_ENCRYPTION_KEY=<the same value, unchanged>\n'
    if [ -n "${N8N_SECRET:-}" ] && ! is_placeholder "$N8N_SECRET"; then
        printf '    #   (N8N_SECRET is set in your env files right now)\n'
    fi
    if [ -e "${N8N_DIR}/config" ]; then
        printf '    # n8n has already run on this host: reuse the encryptionKey in %s/config. Do NOT generate a new key —\n' "$N8N_DIR"
        printf '    #   n8n either refuses to start or every existing credential becomes undecryptable.\n'
        printf '    #   Put it into N8N_ENCRYPTION_KEY in %s (delete the line from %s/.env if it is there — it overrides the stack .env).\n' "$ENV_FILE" "$SCRIPT_DIR"
        # config belongs to uid 1000 and the operator cannot read it, so the hint reads it with sudo by hand.
        printf '    sudo grep -o '"'"'"encryptionKey":[[:space:]]*"[^"]*"'"'"' "%s/config"\n' "$N8N_DIR"
        printf '    # If that key is the literal CHANGE_ME: n8n 2.x cannot change its key in place. Do not just edit .env — n8n then refuses to start\n'
        printf '    #   ("Deployment key '"'"'signing.hmac'"'"' cannot be read with this instance encryption key": the deployment_key table is encrypted with the old key).\n'
        printf '    #   The only path is a new, empty n8n database with a new key, importing credentials and workflows exported beforehand.\n'
        printf '    #   That is a lossy migration (users, executions, variables and more are not carried over) and has to be planned by hand.\n'
        printf '    #   Keep the --decrypted export (plaintext) outside %s, in a directory only root can read, and delete it afterwards:\n' "$N8N_DIR"
        printf '    #   %s is chmod 775, readable by n8n workflows, and packed by 08-backup.\n' "$N8N_DIR"
    else
        printf '    # No %s/config. A fresh key is safe ONLY if n8n has never run against this postgres. n8n records every start-up\n' "$N8N_DIR"
        printf '    #   schema migration in its migrations table (1.x and 2.x alike), even with no credentials. Check:\n'
        if [[ "$db_ctr$db_user$db_name" =~ ^[A-Za-z0-9_.-]+$ ]] && [[ "$db_schema" =~ ^[A-Za-z0-9_]+$ ]]; then
            printf '    sudo docker exec %s psql -U %s -d %s -tAc '"'"'SELECT count(*) FROM "%s".migrations;'"'"'\n' "$db_ctr" "$db_user" "$db_name" "$db_schema"
        else
            printf '    #   (the postgres container / user / database / schema name has unusual characters: run that check manually)\n'
        fi
        printf '    #   Only "database "%s" does not exist" or "relation "%s.migrations" does not exist" means never run.\n' "$db_name" "$db_schema"
        # 05 compose does not pass DB_TABLE_PREFIX to n8n, so the table name is unaffected.
        if [ -n "${DB_TABLE_PREFIX:-}" ]; then
            printf '    #   (DB_TABLE_PREFIX is set in your env files, but 05 compose does not pass it to n8n: the table is still migrations)\n'
        fi
        printf '    #   Any count (even 0) means it has run: recover the old key from a backup of the config file or an old .env.\n'
        printf '    #   If it cannot be found, the only path is a new, empty n8n database with a new key — a lossy migration\n'
        printf '    #   (credentials and workflows exported beforehand; users, executions, variables and more are not carried over).\n'
        printf '    #   Keep the --decrypted export (plaintext) outside %s, in a directory only root can read, and delete it afterwards:\n' "$N8N_DIR"
        printf '    #   %s is chmod 775, readable by n8n workflows, and packed by 08-backup.\n' "$N8N_DIR"
        printf '    # Never run (or a new, empty database): generate one (writes %s; delete the line from %s/.env if it is there). It must never change afterwards.\n' "$ENV_FILE" "$SCRIPT_DIR"
        printf '    if grep -q "^N8N_ENCRYPTION_KEY=" "%s"; then sed -i "s|^N8N_ENCRYPTION_KEY=.*|N8N_ENCRYPTION_KEY=$(openssl rand -hex 32)|" "%s"; else { echo; echo "N8N_ENCRYPTION_KEY=$(openssl rand -hex 32)"; } >> "%s"; fi\n' \
            "$ENV_FILE" "$ENV_FILE" "$ENV_FILE"
    fi
fi

# --- Database password -------------------------------------------------------
# Same chain as deploy.sh: DB_POSTGRESDB_PASSWORD -> PG_PASS -> CHANGE_ME.
# Both empty therefore means CHANGE_ME, which is blocked. The message does not
# name which of the two was used: deploy.sh exports DB_POSTGRESDB_PASSWORD with
# that fallback already applied before calling this script.
if is_placeholder "${DB_POSTGRESDB_PASSWORD:-${PG_PASS:-}}"; then
    missing=$((missing + 1))
    printf '[MISSING] %s/DB_POSTGRESDB_PASSWORD — the effective value (DB_POSTGRESDB_PASSWORD, else PG_PASS) is not set or still a placeholder; n8n would log in to postgres with the literal CHANGE_ME\n' "$MOD"
    printf '    # DB_POSTGRESDB_PASSWORD falls back to PG_PASS: delete its line (or set it to the same value as PG_PASS)\n'
    printf '    sed -i '"'"'/^DB_POSTGRESDB_PASSWORD=/d'"'"' "%s"\n' "$ENV_FILE"
    printf '    # Then make sure PG_PASS is real (02-database pre-deploy prints how). A line in %s/.env overrides the stack .env — delete it there too.\n' "$SCRIPT_DIR"
fi

# --- COMPOSE_PROFILES ---------------------------------------------------------
# lib/common.sh loads the env files with `set -a`, and compose also reads
# COMPOSE_PROFILES from --env-file, so a COMPOSE_PROFILES=sandbox,searxng line
# would start the sandbox / searxng containers with the master switch off and
# skip the key check below. Blocked whenever it is non-empty; the switch is the
# only supported way in. `down` is unaffected: it does not run this script.
# Only 05 uses compose profiles today, so the check lives here alone; a module
# that adds profiles later needs the same check.
if [ -n "${COMPOSE_PROFILES:-}" ]; then
    missing=$((missing + 1))
    printf '[MISSING] %s/COMPOSE_PROFILES — set to "%s"; do not set it: it enables compose profiles directly, bypassing N8N_AI_ASSISTANT_ENABLED and its key check. Use N8N_AI_ASSISTANT_ENABLED=true instead\n' "$MOD" "$COMPOSE_PROFILES"
    printf '    # Delete the line from the stack .env and from %s/.env (it overrides the stack .env) if it is there:\n' "$SCRIPT_DIR"
    printf '    sed -i '"'"'/^COMPOSE_PROFILES=/d'"'"' "%s"\n' "$ENV_FILE"
    printf '    if [ -f "%s/.env" ]; then sed -i '"'"'/^COMPOSE_PROFILES=/d'"'"' "%s/.env"; fi\n' "$SCRIPT_DIR" "$SCRIPT_DIR"
    printf '    # If it is exported in your shell instead (the deploy inherits it): unset COMPOSE_PROFILES\n'
fi

# --- SearXNG secret and AI Assistant sandbox keys ----------------------------
# Freshly generated keys, not decryption keys for existing data, so generating
# new ones is safe (unlike N8N_ENCRYPTION_KEY above).
gen_cmd() {
    printf '    # Writes %s; delete the line from %s/.env if it is there — it overrides the stack .env\n' "$ENV_FILE" "$SCRIPT_DIR"
    printf '    if grep -q "^%s=" "%s"; then sed -i "s|^%s=.*|%s=$(openssl rand -hex 32)|" "%s"; else { echo; echo "%s=$(openssl rand -hex 32)"; } >> "%s"; fi\n' \
        "$1" "$ENV_FILE" "$1" "$1" "$ENV_FILE" "$1" "$ENV_FILE"
}

# SearXNG always runs, so its secret is always checked. CHANGE_ME_searxng_secret is an older example's placeholder.
if is_placeholder "${SEARXNG_SECRET:-}" || [ "${SEARXNG_SECRET:-}" = CHANGE_ME_searxng_secret ]; then
    missing=$((missing + 1))
    printf '[MISSING] %s/SEARXNG_SECRET — unset or placeholder (SearXNG always starts)\n' "$MOD"
    printf '    # A fresh key; it decrypts no existing data\n'
    gen_cmd SEARXNG_SECRET
fi

# Same switch semantics as deploy.sh: default true; only recognised true values count.
# Keep is_true identical to the copy in deploy.sh, which turns the switch into
# compose profiles.
is_true() { case "${1:-}" in true|TRUE|True|1|yes|on) return 0 ;; *) return 1 ;; esac; }
if is_true "${N8N_AI_ASSISTANT_ENABLED:-true}"; then
    for k in SANDBOX_API_KEYS SANDBOX_REGISTRATION_TOKEN SANDBOX_RUNNER_API_KEY; do
        is_placeholder "${!k:-}" || continue
        missing=$((missing + 1))
        printf '[MISSING] %s/%s — N8N_AI_ASSISTANT_ENABLED is true (also when unset), the sandbox needs it\n' "$MOD" "$k"
        gen_cmd "$k"
        sb_missing=1
    done
    [ -z "${sb_missing:-}" ] ||
        printf '    # No sandbox (privileged DinD) wanted? Set N8N_AI_ASSISTANT_ENABLED=false in %s and none of the three is needed\n' "$ENV_FILE"
fi

# Data directories: the container writes as uid 1000; N8N_DIR's parent belongs to the operator.
# Missing or wrongly owned points at host-setup.
dir_miss() {
    missing=$((missing + 1))
    printf '[MISSING] %s/%s — %s\n' "$MOD" "$1" "$2"
    printf '    sudo bash %s/master-deploy.sh host-setup %s\n' "$TIGER_STACK_DIR" "$MOD"
}
# Normalised as host-setup does (.. and // removed, symlinks kept), so both use the same parent.
N8N_DIR="$(realpath -ms -- "$N8N_DIR")"; FILES_DIR="$(realpath -ms -- "$FILES_DIR")"
for d in "$N8N_DIR" "$FILES_DIR"; do
    if _note="$(tiger_dir_link_note "$d" 1000:1000)"; then
        # host-setup leaves a symlink and its target alone, so pointing at it would not help.
        if [ -n "$_note" ]; then
            missing=$((missing + 1))
            printf '[MISSING] %s/data-dir — %s\n' "$MOD" "$_note"
        fi
    elif [ ! -d "$d" ] && _note="$(tiger_dir_blocked_note "${SUDO_USER:-$(id -un)}" "$d")"; then
        missing=$((missing + 1))
        printf '[MISSING] %s/data-dir — %s\n' "$MOD" "$_note"
    elif [ ! -d "$d" ]; then
        dir_miss data-dir "$d does not exist"
    elif [ "$(stat -L -c %u:%g "$d")" != 1000:1000 ]; then
        dir_miss data-dir "$d is owned by $(stat -L -c %u:%g "$d"); the n8n container (1000:1000) cannot write to it"
    fi
done
parent="$(dirname "$N8N_DIR")"
# Run as root directly (no SUDO_USER) the operator is unknown: only check that it exists.
op="${SUDO_USER:-$(id -un)}"
if [ ! -d "$parent" ]; then
    dir_miss parent-dir "$parent does not exist"
elif [ "$op" != root ]; then
    if ! op_uid="$(id -u "$op" 2>/dev/null)"; then
        printf '[%s] cannot find the uid of the operator account %s; cannot check the owner of %s\n' "$MOD" "$op" "$parent" >&2
        exit 2
    fi
    [ "$(stat -L -c %u "$parent")" = "$op_uid" ] ||
        dir_miss parent-dir "$parent is owned by uid $(stat -L -c %u "$parent"), not the operator $op ($op_uid)"
fi

printf 'PRE-DEPLOY %s: %d missing\n' "$MOD" "$missing"
[ "$missing" -eq 0 ] || exit 1
