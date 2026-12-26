#!/usr/bin/env bash
# =====================================================================
# OpenGenie Compose Stack — in-place update
# Path: deployments/compose-stack/update.sh
#
# Usage (as the operator, no sudo):
#   bash deployments/compose-stack/update.sh [vX.Y.Z]        fetch the release from upstream and update (no version = latest)
#   bash deployments/compose-stack/update.sh resume          continue after filling a missing value or the root step
#   bash deployments/compose-stack/update.sh --rollback      return to the commit before the last update (code and images only)
#   sudo bash deployments/compose-stack/update.sh host-setup the root step: only the modules the operator step listed
#
# Exit codes: 0 done / 1 stopped, needs a person / 2 a check could not run / 3 run the root step / 10 reboot (root step)
# =====================================================================
# shellcheck disable=SC2015  # A && B || upd_die: upd_die always exits
set -uo pipefail

UPD_STACK="compose-stack"
UPD_00="00-system-setup-gpu-driver-and-docker"
UPD_MIN_FROM="v6.0.0"
UPD_URL="${TIGER_UPDATE_URL:-https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git}"
# Kept apart from refs/remotes: the operator's origin may be a fork.
UPD_MAIN_REF="refs/tigerai-update/main"
UPD_STAMP_DIR="${TIGER_HOST_SETUP_STAMP_DIR:-/etc/tigerai/host-setup}"
# One small page: the full /simple/ index is about 50 MB and times out on slower links.
UPD_NET_URLS=(https://registry-1.docker.io/v2/ https://pypi.org/simple/pip/ https://ghcr.io/v2/)

upd_log()  { printf '[OpenGenie update] %s\n' "$*" >&2; }
upd_warn() { printf '[OpenGenie update WARN] %s\n' "$*" >&2; }
upd_die()  { local rc="${2:-1}"; printf '[OpenGenie update STOP] %s\n' "$1" >&2; upd_state_abort; exit "$rc"; }

upd_tag_ok()    { [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
upd_ts_ok()     { [[ "$1" =~ ^[0-9]{8}-[0-9]{6}$ ]]; }
upd_commit_ok() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }
upd_mod_ok()    { [[ "$1" =~ ^[0-9][0-9A-Za-z._-]*$ ]]; }

# $1 >= $2 (vX.Y.Z).
upd_ver_ge() {
    local -a a b
    local i
    IFS=. read -r -a a <<<"${1#v}"
    IFS=. read -r -a b <<<"${2#v}"
    for i in 0 1 2; do
        if ((10#${a[i]} > 10#${b[i]})); then return 0; fi
        if ((10#${a[i]} < 10#${b[i]})); then return 1; fi
    done
    return 0
}

upd_git() { git -C "$REPO" "$@"; }

# Run from a temporary copy (the fetch step, or a first update), the script has no place of its own: use the repo of cwd.
upd_locate() {
    local here
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
    if [ -f "${here}/master-deploy.sh" ] && [ "${here##*/}" = "$UPD_STACK" ]; then
        REPO="$(cd "${here}/../.." && pwd -P)"
    else
        REPO="$(git rev-parse --show-toplevel 2>/dev/null)" || upd_die "The current directory is not inside a git repo." 2
        REPO="$(cd "$REPO" && pwd -P)"
    fi
    STACK_DIR="${REPO}/deployments/${UPD_STACK}"
    [ -f "${STACK_DIR}/master-deploy.sh" ] || upd_die "${REPO} has no deployments/${UPD_STACK}/master-deploy.sh." 2
}

upd_home_of() { getent passwd "$1" | cut -d: -f6; }

upd_operator_init() {
    [ "$(id -u)" -ne 0 ] || upd_die "Run this step as the operator, without sudo: bash ${STACK_DIR}/update.sh ${1-resume}"
    local home
    home="$(upd_home_of "$(id -un)")"
    [ -n "$home" ] || upd_die "Cannot find the home directory of $(id -un)." 2
    STATE_DIR="${home}/.local/state/tigerai/update"
    [ -s "${UPD_STAMP_DIR}/${UPD_00}" ] \
        || upd_die "No ${UPD_STAMP_DIR}/${UPD_00} — this host has not run host-setup yet."
}

upd_state_get() { sed -n "s/^$1=//p" "$2" | head -n 1; }

upd_state_write() {
    local f="${STATE_DIR}/current"
    ( umask 077
      printf 'UPD_STACK=%s\nMODE=%s\nFROM_TAG=%s\nTARGET_TAG=%s\nTARGET_COMMIT=%s\nRECORD=%s\nMODULES=%s\n' \
          "$UPD_STACK" "$S_MODE" "$S_FROM_TAG" "$S_TARGET_TAG" "$S_TARGET_COMMIT" "$S_RECORD" "$S_MODULES" > "${f}.tmp" \
      && mv -f "${f}.tmp" "$f" ) || upd_die "Cannot write the state file ${f}." 2
}

upd_state_load() {
    local f="${STATE_DIR}/current"
    [ -f "$f" ] || upd_die "No update in progress (${f} does not exist)." 1
    [ "$(upd_state_get UPD_STACK "$f")" = "$UPD_STACK" ] || upd_die "${f} is not a ${UPD_STACK} update: check it, delete ${f} and start again." 2
    S_MODE="$(upd_state_get MODE "$f")"
    S_FROM_TAG="$(upd_state_get FROM_TAG "$f")"
    S_TARGET_TAG="$(upd_state_get TARGET_TAG "$f")"
    S_TARGET_COMMIT="$(upd_state_get TARGET_COMMIT "$f")"
    S_RECORD="$(upd_state_get RECORD "$f")"
    S_MODULES="$(upd_state_get MODULES "$f")"
    upd_commit_ok "$S_TARGET_COMMIT" || upd_die "TARGET_COMMIT in ${f} is invalid (corrupt file): check the repo, delete ${f} and start again." 2
    upd_ts_ok "$S_RECORD" || upd_die "RECORD in ${f} is invalid (corrupt file): check the repo, delete ${f} and start again." 2
}

# current is written before the checkout, so an interruption after it is not mistaken for "already on this version".
UPD_STATE_PENDING=0
upd_state_begin() {
    rm -f "${STATE_DIR}/current.prev"
    [ ! -f "${STATE_DIR}/current" ] || cp -p "${STATE_DIR}/current" "${STATE_DIR}/current.prev" \
        || upd_die "Cannot back up ${STATE_DIR}/current." 2
    upd_state_write
    UPD_STATE_PENDING=1
}
upd_state_commit() { UPD_STATE_PENDING=0; rm -f "${STATE_DIR}/current.prev"; }
# After a successful checkout the repo has changed: later stops keep current, and --rollback must find this record.
upd_state_checked_out() {
    UPD_STATE_PENDING=0
    [ "$S_MODE" != update ] || printf '%s\n' "$S_RECORD" > "${STATE_DIR}/last" \
        || upd_warn "Cannot write ${STATE_DIR}/last (--rollback will not find this update)."
}
upd_state_abort() {
    [ "${UPD_STATE_PENDING:-0}" -eq 1 ] || return 0
    UPD_STATE_PENDING=0
    if [ -f "${STATE_DIR}/current.prev" ]; then
        mv -f "${STATE_DIR}/current.prev" "${STATE_DIR}/current"
    else
        rm -f "${STATE_DIR}/current"
    fi
}

# .env and tiger-tuning.env are gitignored; any modified tracked file stops the update.
upd_local_changes() {
    local changed
    changed="$(upd_git diff --name-only HEAD --)" || upd_die "git diff failed." 2
    [ -n "$changed" ] || return 0
    upd_warn "These tracked files have local changes:"
    printf '%s\n' "$changed" | sed 's/^/    /' >&2
    upd_die "Deal with them first (commit elsewhere, git stash or restore) and start again; nothing was changed."
}

# Back to the old commit: onto the branch if it was on one that has not moved, otherwise detached.
upd_checkout_back() {
    local ref="$1" old="$2"
    if [ -n "$ref" ] && [ "$(upd_git rev-parse -q --verify "refs/heads/${ref}")" = "$old" ]; then
        upd_git checkout -q -f "$ref"
    else
        upd_git checkout -q -f --detach "$old"
    fi
}

# upd_switch <target commit> <old ref> <old commit>
upd_switch() {
    local target="$1" old_ref="$2" old="$3"
    upd_local_changes
    if ! upd_git checkout -q --detach "$target" || [ "$(upd_git rev-parse HEAD)" != "$target" ]; then
        upd_checkout_back "$old_ref" "$old"
        upd_die "Checking out ${target} failed; back on the original commit." 2
    fi
    upd_state_checked_out
}

upd_net_check() {
    local u code bad=0
    command -v curl >/dev/null 2>&1 || upd_die "curl not found; cannot check outbound access." 2
    for u in "${UPD_NET_URLS[@]}"; do
        code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$u" 2>/dev/null)" || code=000
        if [ "$code" = 000 ]; then upd_warn "Cannot reach ${u}"; bad=1; fi
    done
    [ "$bad" -eq 0 ] || upd_die "Outbound check failed; nothing was changed."
    upd_log "Reminder: hosts sharing one public IP should not update at the same time (Docker Hub anonymous pulls: 100 per 6 hours)."
}

upd_root_cmd() { printf 'sudo bash %s/update.sh host-setup' "$STACK_DIR"; }

# The modules to run are the stamps plus the host-setup lines pre-deploy prints (a missing image does not change a stamp).
upd_continue() {
    local f mod rc out full=0 m fails
    local -a mods=()
    # shellcheck source=/dev/null
    source "${STACK_DIR}/lib/host-setup.sh" || upd_die "Cannot read ${STACK_DIR}/lib/host-setup.sh." 2
    for f in "${STACK_DIR}/${UPD_00}" "${STACK_DIR}"/[0-9]*/host-setup.sh; do
        case "$f" in */host-setup.sh) mod="$(basename "$(dirname "$f")")" ;; *) mod="$UPD_00" ;; esac
        rc=0
        tiger_host_setup_check "$STACK_DIR" "$mod" >/dev/null || rc=$?
        case "$rc" in 0) ;; 1) mods+=("$mod") ;; *) upd_die "Cannot check the host-setup stamp of ${mod}." 2 ;; esac
    done
    out="$(mktemp)" || upd_die "Cannot create a temporary file." 2
    upd_log "pre-deploy checks"
    rc=0
    bash "${STACK_DIR}/master-deploy.sh" pre-deploy 2>&1 | tee "$out" || rc=$?
    while IFS= read -r m; do
        if [ -z "$m" ]; then full=1; else mods+=("$m"); fi
    done < <(sed -n 's#^ *sudo bash [^ ]*/master-deploy\.sh host-setup\( \([0-9][A-Za-z0-9._-]*\)\)\{0,1\} *$#\2#p' "$out")
    rm -f "$out"
    if [ "$full" -eq 1 ]; then
        upd_warn "A full host-setup is needed; the root step does not run it. Ask an administrator to run:"
        printf '    sudo bash %s/master-deploy.sh host-setup\n' "$STACK_DIR" >&2
        upd_die "Then, as the operator: bash ${STACK_DIR}/update.sh resume" 3
    fi
    if [ "${#mods[@]}" -gt 0 ]; then
        S_MODULES="$(printf '%s\n' "${mods[@]}" | sort -u | tr '\n' ' ')"
        S_MODULES="${S_MODULES% }"
        upd_state_write
        upd_warn "These modules need host-setup: ${S_MODULES}"
        if [ "$S_MODE" = rollback ] && [ ! -f "${STACK_DIR}/update.sh" ]; then
            # The old version has no update.sh: run master-deploy directly and deploy by hand; a leftover state file would block the next update.
            mv -f "${STATE_DIR}/current" "${STATE_DIR}/${S_RECORD}/rollback-manual" 2>/dev/null || rm -f "${STATE_DIR}/current"
            upd_warn "Ask an administrator to run:"
            for m in $S_MODULES; do printf '    sudo bash %s/master-deploy.sh host-setup %s\n' "$STACK_DIR" "$m" >&2; done
            upd_die "Then, as the operator: bash ${STACK_DIR}/master-deploy.sh pre-deploy && bash ${STACK_DIR}/master-deploy.sh all" 3
        fi
        upd_warn "Ask an administrator to run: $(upd_root_cmd)"
        upd_die "Then, as the operator: bash ${STACK_DIR}/update.sh resume" 3
    fi
    case "$rc" in
        0) ;;
        1) upd_die "Fill in the [MISSING] items above, then run: bash ${STACK_DIR}/update.sh resume" 1 ;;
        *) upd_die "pre-deploy could not finish its checks (exit ${rc})." 2 ;;
    esac
    upd_log "Deploying (all)"
    if ! bash "${STACK_DIR}/master-deploy.sh" all; then
        upd_warn "Deployment failed. Fix it and run bash ${STACK_DIR}/update.sh resume; to return to the previous version: bash ${STACK_DIR}/update.sh --rollback"
        exit 1
    fi
    upd_log "Health check"
    out="$(mktemp)" || upd_die "Cannot create a temporary file." 2
    rc=0
    bash "${STACK_DIR}/master-deploy.sh" check 2>&1 | tee "$out" || rc=$?
    # Count FAIL lines too: not every check reflects them in its exit code.
    fails="$(sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -c '\[FAIL\]')"
    rm -f "$out"
    if [ "$rc" -ne 0 ]; then
        upd_warn "Health check failed (exit ${rc}). To return to the previous version: bash ${STACK_DIR}/update.sh --rollback"
        exit 1
    fi
    # A rollback gets its own file so it does not overwrite the update's done.
    f='done'; [ "$S_MODE" != rollback ] || f='rollback-done'
    mv -f "${STATE_DIR}/current" "${STATE_DIR}/${S_RECORD}/${f}" 2>/dev/null || rm -f "${STATE_DIR}/current"
    if [ "$fails" -gt 0 ]; then
        upd_warn "Deployed ${S_TARGET_TAG} (${S_TARGET_COMMIT}), but the health check has ${fails} FAIL item(s) (see above). To return to the previous version: bash ${STACK_DIR}/update.sh --rollback"
    else
        upd_log "Done: ${S_TARGET_TAG} (${S_TARGET_COMMIT}). Look over the health check output above once more for FAIL lines."
    fi
}

# Fetch step: resolve and verify the release, then run the target version's own update.sh.
upd_cmd_fetch() {
    local tag="${1:-}" tags rl rc_commit lc_commit commit tmpd rc=0
    local -a unshallow=()
    if [ -n "$tag" ]; then upd_tag_ok "$tag" || upd_die "Bad version format: '${tag}' (only vX.Y.Z)." 2; fi
    upd_operator_init "$tag"
    # Ignore user and system git config (url.insteadOf, credential helpers) for the fetch; the repo's own config is checked below.
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
    [ "$(upd_git ls-remote --get-url "$UPD_URL")" = "$UPD_URL" ] \
        || upd_die "git would rewrite ${UPD_URL} to $(upd_git ls-remote --get-url "$UPD_URL") (check url.*.insteadOf in ${REPO}/.git/config); refusing to update."
    if [ -z "$tag" ]; then
        tags="$(upd_git ls-remote --tags "$UPD_URL")" || upd_die "Cannot reach ${UPD_URL}."
        tag="$(printf '%s\n' "$tags" | awk '{ print $2 }' | sed -n 's#^refs/tags/\(v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$#\1#p' \
            | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
        [ -n "$tag" ] || upd_die "The upstream repo has no vX.Y.Z tag."
        tag="v${tag}"
    fi
    upd_log "Target version: ${tag}"
    # A shallow clone gives wrong ancestry answers. --no-tags: auto-followed tags clashing with local ones fail the whole fetch.
    if [ "$(upd_git rev-parse --is-shallow-repository)" = true ]; then
        upd_log "The repo is a shallow clone; fetching its full history."
        unshallow=(--unshallow)
    fi
    upd_git fetch -q --no-tags ${unshallow[@]+"${unshallow[@]}"} "$UPD_URL" "+refs/heads/main:${UPD_MAIN_REF}" \
        || upd_die "Fetching main from ${UPD_URL} failed — check the network."
    [ "$(upd_git rev-parse --is-shallow-repository)" != true ] || upd_die "Could not complete the repo history (still shallow)."
    tmpd="$(mktemp -d)" || upd_die "Cannot create a temporary directory." 2
    # shellcheck disable=SC2064  # expand now: tmpd is local
    trap "rm -rf -- '$tmpd'" EXIT
    # No + on tags: an existing local tag is not overwritten, so the next step can tell which side changed.
    if ! upd_git fetch -q --no-tags "$UPD_URL" 'refs/tags/*:refs/tags/*' 2>"${tmpd}/fetch-tags.err"; then
        upd_git rev-parse -q --verify "refs/tags/${tag}" >/dev/null || { cat "${tmpd}/fetch-tags.err" >&2; upd_die "Fetching tags failed."; }
        upd_log "Some tags were rejected (a local tag has the same name); comparing upstream and local next."
    fi
    # The tag's value comes from upstream; a lightweight tag has no ^{} and is rejected.
    rl="$(upd_git ls-remote "$UPD_URL" "refs/tags/${tag}" "refs/tags/${tag}^{}")" || upd_die "Cannot reach ${UPD_URL}."
    rc_commit="$(printf '%s\n' "$rl" | awk -v r="refs/tags/${tag}^{}" '$2 == r { print $1 }')"
    lc_commit="$(upd_git rev-parse -q --verify "refs/tags/${tag}^{commit}" 2>/dev/null || true)"
    if [ -z "$rc_commit" ]; then
        if [ -n "$rl" ]; then upd_die "Upstream ${tag} is not an annotated tag; not accepted."; fi
        upd_die "Upstream has no ${tag}."
    fi
    if [ "$rc_commit" != "$lc_commit" ]; then
        upd_warn "${tag} differs: upstream ${rc_commit}, local ${lc_commit:-(none)}."
        upd_die "If upstream is right, delete the local tag (git -C ${REPO} tag -d ${tag}) and run this again."
    fi
    commit="$rc_commit"
    upd_git merge-base --is-ancestor "$commit" "$UPD_MAIN_REF" \
        || upd_die "${tag} (${commit}) is not on the history of main; refusing to update."
    # Write a file and run it: with git show | bash, a missing path gives empty input and exit 0.
    upd_git show "${commit}:deployments/${UPD_STACK}/update.sh" > "${tmpd}/update.sh" 2>/dev/null && [ -s "${tmpd}/update.sh" ] \
        || upd_die "${tag} has no deployments/${UPD_STACK}/update.sh (that version cannot be updated to this way)."
    upd_log "Verified: ${tag} = ${commit}"
    # The git config isolation is only for the verification; the deployment runs with the operator's usual config.
    ( cd -- "$REPO" && unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM && bash "${tmpd}/update.sh" "$tag" "$commit" ) || rc=$?
    exit "$rc"
}

# Apply step: update.sh <vX.Y.Z> <commit>, run by the fetch step from the target version's copy.
upd_cmd_update() {
    local tag="$1" commit="$2" cur ts rec old old_ref v d
    upd_tag_ok "$tag" || upd_die "Bad version format: '${tag}'" 2
    upd_commit_ok "$commit" || upd_die "Bad commit format: '${commit}'" 2
    upd_operator_init
    upd_git cat-file -e "${commit}^{commit}" 2>/dev/null || upd_die "${commit} is not in the local repo." 2
    if [ -f "${STATE_DIR}/current" ]; then
        upd_state_load
        if [ "$(upd_git rev-parse HEAD)" != "$S_TARGET_COMMIT" ] && [ "$S_MODE" = update ] \
            && [ "$(upd_state_get OLD_COMMIT "${STATE_DIR}/${S_RECORD}/info" 2>/dev/null)" = "$(upd_git rev-parse HEAD)" ]; then
            # Stopped after writing current and before the checkout: the repo never moved, drop that state and start again.
            upd_warn "The last update (${S_TARGET_TAG}) stopped before the checkout and the repo did not change; discarding that state."
            rm -f "${STATE_DIR}/current"
        else
            upd_die "The last update (${S_TARGET_TAG}) has not finished: continue with bash ${STACK_DIR}/update.sh resume, or go back with bash ${STACK_DIR}/update.sh --rollback"
        fi
    fi
    cur="$(upd_git describe --tags --exact-match --match 'v[0-9]*.[0-9]*.[0-9]*' HEAD 2>/dev/null)" || {
        upd_warn "HEAD is not on a release tag (git describe --tags: $(upd_git describe --tags 2>/dev/null || echo none))."
        upd_die "Sort it out by hand (for example check out the release tag you deployed) and update again."
    }
    upd_tag_ok "$cur" || upd_die "The current tag '${cur}' is not vX.Y.Z."
    upd_ver_ge "$cur" "$UPD_MIN_FROM" \
        || upd_die "This host is on ${cur}, older than ${UPD_MIN_FROM}: upgrade by hand first (docs/v6.0.0/RELEASE-NOTE.md; the rootless migration needs sudo and a new login)."
    if [ "$cur" = "$tag" ]; then upd_log "Already on ${tag}; nothing to do."; exit 0; fi
    upd_ver_ge "$tag" "$cur" || upd_die "${tag} is older than the current ${cur}; no downgrades (use --rollback to go back)."
    upd_log "${cur} → ${tag}. Read the release notes of every version crossed (after the update they are in the repo):"
    while IFS= read -r d; do
        v="${d##*/}"
        upd_tag_ok "$v" || continue
        if ! upd_ver_ge "$cur" "$v" && upd_ver_ge "$tag" "$v"; then upd_log "    ${d}/RELEASE-NOTE.md"; fi
    done < <(upd_git ls-tree -d --name-only "${commit}" docs/ | sort -V)
    upd_log "Scripts in deployments/${UPD_STACK}/migrations/ are one-off: run one only when a release note says so."
    upd_local_changes
    upd_net_check
    old="$(upd_git rev-parse HEAD)"
    old_ref="$(upd_git symbolic-ref -q --short HEAD || true)"
    ts="$(date +%Y%m%d-%H%M%S)"
    rec="${STATE_DIR}/${ts}"
    ( umask 077; mkdir -p "$rec" ) || upd_die "Cannot create ${rec}." 2
    printf 'OLD_COMMIT=%s\nOLD_REF=%s\nFROM_TAG=%s\nTARGET_TAG=%s\nTARGET_COMMIT=%s\n' \
        "$old" "$old_ref" "$cur" "$tag" "$commit" > "${rec}/info" || upd_die "Cannot write ${rec}/info." 2
    # For reference only: the old commit is what the rollback needs.
    docker ps -aq 2>/dev/null | xargs -r docker inspect -f '{{.Name}}{{"\t"}}{{.Config.Image}}{{"\t"}}{{.Image}}' \
        > "${rec}/images" 2>/dev/null || upd_warn "Cannot read the container images (rollback notes are incomplete)."
    upd_log "Rollback notes: ${rec}"
    S_MODE=update S_FROM_TAG="$cur" S_TARGET_TAG="$tag" S_TARGET_COMMIT="$commit" S_RECORD="$ts" S_MODULES=""
    upd_state_begin
    upd_switch "$commit" "$old_ref" "$old"
    upd_state_commit
    upd_continue
}

upd_cmd_resume() {
    upd_operator_init resume
    upd_state_load
    [ "$(upd_git rev-parse HEAD)" = "$S_TARGET_COMMIT" ] \
        || upd_die "The repo is not on this update's commit (${S_TARGET_COMMIT}); not continuing. Check the repo first."
    upd_continue
}

upd_cmd_rollback() {
    local ts rec old old_ref target
    upd_operator_init --rollback
    ts="$(cat "${STATE_DIR}/last" 2>/dev/null)" && upd_ts_ok "$ts" \
        || upd_die "No rollback notes for the last update (${STATE_DIR}/last)."
    rec="${STATE_DIR}/${ts}"
    old="$(upd_state_get OLD_COMMIT "${rec}/info")"
    old_ref="$(upd_state_get OLD_REF "${rec}/info")"
    target="$(upd_state_get TARGET_COMMIT "${rec}/info")"
    upd_commit_ok "$old" && upd_commit_ok "$target" || upd_die "${rec}/info is invalid." 2
    if [ -n "$old_ref" ]; then git check-ref-format --branch "$old_ref" >/dev/null 2>&1 || old_ref=""; fi
    if [ -f "${STATE_DIR}/current" ] && [ "$(upd_state_get MODE "${STATE_DIR}/current")" = rollback ]; then
        if [ "$(upd_git rev-parse HEAD)" != "$target" ] || [ "$(upd_state_get RECORD "${STATE_DIR}/current")" != "$ts" ]; then
            upd_die "The rollback has already started: continue with bash ${STACK_DIR}/update.sh resume (or the command it printed last)."
        fi
        # HEAD is still the updated commit: the rollback stopped before the checkout and the repo did not move.
        upd_warn "The last rollback stopped before the checkout and the repo did not change; restoring the state and starting again."
        if [ -f "${STATE_DIR}/current.prev" ]; then
            mv -f "${STATE_DIR}/current.prev" "${STATE_DIR}/current"
        else
            rm -f "${STATE_DIR}/current"
        fi
    fi
    [ "$(upd_git rev-parse HEAD)" = "$target" ] \
        || upd_die "The repo is not on the last update's commit (${target}); not rolling back automatically. Handle it by hand."
    upd_log "Rolling back to ${old} ($(upd_state_get FROM_TAG "${rec}/info")); code and images only, database migrations are not undone."
    S_MODE=rollback S_FROM_TAG="$(upd_state_get TARGET_TAG "${rec}/info")"
    S_TARGET_TAG="$(upd_state_get FROM_TAG "${rec}/info")" S_TARGET_COMMIT="$old" S_RECORD="$ts" S_MODULES=""
    upd_state_begin
    upd_switch "$old" "" "$target"
    upd_state_commit
    if [ -n "$old_ref" ] && [ "$(upd_git rev-parse -q --verify "refs/heads/${old_ref}")" = "$old" ]; then
        upd_git checkout -q "$old_ref" || upd_warn "Cannot get back onto branch ${old_ref}; staying on a detached HEAD."
    fi
    upd_continue
}

# Root step: reads the state file only, runs git as the operator, and leaves no root-owned file in the repo.
upd_cmd_root() {
    local op uid home sdir f perm head dirty mod rc=0 left
    [ "$(id -u)" -eq 0 ] || upd_die "The root step needs sudo: sudo bash ${STACK_DIR}/update.sh host-setup" 2
    op="${SUDO_USER:-}"
    case "$op" in ''|root) upd_die "Cannot tell the operator (SUDO_USER is empty or root) — log in as the operator and run it with sudo." 2 ;; esac
    uid="$(id -u -- "$op" 2>/dev/null)" || upd_die "SUDO_USER=${op} is not a local account." 2
    home="$(upd_home_of "$op")"
    [ -n "$home" ] || upd_die "Cannot find the home directory of ${op}." 2
    left="$(find "$REPO" ! -user "$op" -print 2>/dev/null | head -n 20)"
    [ -z "$left" ] || { upd_warn "Files in the repo not owned by ${op}:"; printf '    %s\n' "$left" >&2
        upd_die "Hand them back to the operator first (sudo chown -R ${op}: <path>)." 2; }
    sdir="${home}/.local/state/tigerai/update"
    f="${sdir}/current"
    for perm in "$sdir" "$f"; do
        [ -e "$perm" ] && [ ! -L "$perm" ] || upd_die "No update in progress (${f}), or it is a symlink." 2
        [ "$(stat -c %u -- "$perm")" = "$uid" ] || upd_die "${perm} is not owned by ${op}." 2
        (( (8#$(stat -c %a -- "$perm") & 8#022) == 0 )) || upd_die "${perm} is writable by others." 2
    done
    STATE_DIR="$sdir"
    upd_state_load
    [ -n "$S_MODULES" ] || upd_die "The state file lists no modules; as the operator run bash ${STACK_DIR}/update.sh resume." 1
    for mod in $S_MODULES; do upd_mod_ok "$mod" || upd_die "Invalid module name in the state file: '${mod}'" 2; done
    # Check HEAD and the work tree before sourcing the repo's lib; git runs as the operator so .git gets no root files.
    cd "$REPO" || upd_die "Cannot enter ${REPO}." 2
    head="$(runuser -u "$op" -- git -C "$REPO" rev-parse HEAD)" || upd_die "Cannot read the repo HEAD as ${op}." 2
    [ "$head" = "$S_TARGET_COMMIT" ] || upd_die "The repo HEAD (${head}) is not this update's commit (${S_TARGET_COMMIT})." 2
    dirty="$(runuser -u "$op" -- git -C "$REPO" status --porcelain --untracked-files=all)" \
        || upd_die "Cannot run git status as ${op}." 2
    if [ -n "$dirty" ]; then
        upd_warn "The work tree has changes or untracked files beyond HEAD (root runs scripts from it):"
        printf '%s\n' "$dirty" | head -n 20 | sed 's/^/    /' >&2
        upd_die "Clear them before the root step." 2
    fi
    # shellcheck source=/dev/null
    source "${STACK_DIR}/lib/host-setup.sh" || upd_die "Cannot read ${STACK_DIR}/lib/host-setup.sh." 2
    [ "$(tiger_operator_user)" = "$op" ] || upd_die "The operator does not match." 2
    for mod in $S_MODULES; do
        [ -f "$(tiger_host_setup_src "$STACK_DIR" "$mod")" ] || upd_die "Module ${mod} has no host-setup." 2
    done
    for mod in $S_MODULES; do
        upd_log "host-setup ${mod}"
        bash "${STACK_DIR}/master-deploy.sh" host-setup "$mod" || { rc=$?; break; }
    done
    left="$(find "$REPO" -user 0 -print 2>/dev/null | head -n 50)"
    if [ -n "$left" ]; then
        upd_warn "host-setup left root-owned files in the repo:"
        printf '    %s\n' "$left" >&2
        upd_die "Hand them back to the operator (sudo chown ${op}: <path>) and report it." 1
    fi
    [ "$rc" -ne 10 ] || upd_die "The driver was just installed and needs a reboot: sudo reboot, then run $(upd_root_cmd) again" 10
    [ "$rc" -eq 0 ] || upd_die "host-setup ${mod} failed (exit ${rc}). Fix it and run $(upd_root_cmd) again" "$rc"
    upd_log "Root step done. As the operator run: bash ${STACK_DIR}/update.sh resume"
}

upd_main() {
    upd_locate
    case "${1:-}" in
        resume)     upd_cmd_resume ;;
        --rollback) upd_cmd_rollback ;;
        host-setup) upd_cmd_root ;;
        ''|v*)      case $# in
                        0|1) upd_cmd_fetch "${1:-}" ;;
                        2)   upd_cmd_update "$1" "$2" ;;
                        *)   upd_die "Usage: update.sh [vX.Y.Z]" 2 ;;
                    esac ;;
        *)          sed -n '6,10p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
    esac
}

# Read the whole file before running: --rollback rewrites (or deletes) this file during the checkout.
upd_main "$@"; exit $?
