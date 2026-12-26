#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — host-setup stamps and operator-layer helpers
# Path: deployments/compose-stack/lib/host-setup.sh
#
# No side effects (like lib/log.sh): it only defines functions and variables, so
# master-deploy.sh, pre-deploy.sh and host-setup.sh scripts can all source it.
#
#   tiger_host_setup_src <stack dir> <module>     print the file that holds HOST_SETUP_VERSION
#   tiger_host_setup_version <file>               print the version (a positive integer); 2 if unreadable
#   tiger_host_setup_operator                     print SUDO_USER; 1 if empty or root
#   tiger_host_setup_stamp_write <module> <ver>   write the stamp (root); non-zero on failure
#   tiger_host_setup_check <stack dir> <module>   for pre-deploy, no privileges needed:
#                                                 0 stamp >= required; 1 missing or older ([MISSING] printed);
#                                                 2 the required version cannot be read
#
# Operator layer (works whether the deploy runs under sudo or as a plain account):
#   tiger_operator_user / tiger_operator_uid      print the operator's name / uid (SUDO_USER under root,
#                                                 otherwise yourself); 1 for root logged in directly
#   tiger_op_run <cmd...>                         run a command as the operator (runuser under root)
#   tiger_op_cron_install <mark> <cron line>      put "<line> # tigerai:<mark>" in the operator's crontab; idempotent
#   tiger_op_cron_remove <mark>                   remove the lines carrying that mark
#   tiger_op_linger_enabled [user]                no privileges: 0 linger on, 1 off
#   tiger_op_linger_check <stack dir> <module>    for pre-deploy: prints [MISSING] and returns 1 when off
#   tiger_op_systemctl <args...>                  systemctl --user as the operator; 1 if linger / user manager is missing
#   tiger_op_unit_install <unit> <source file>    write to ~/.config/systemd/user, daemon-reload, enable, restart
#   tiger_op_unit_remove <unit>                   disable --now, delete the file, daemon-reload; 0 if absent
#   tiger_host_setup_enable_linger <user>         for host-setup (root): enable-linger and wait for the user manager
#   tiger_host_setup_cron_remove <user> <string>  for host-setup (root): drop lines containing that fixed string
#                                                 (old releases wrote unmarked lines)
#
# Path guards (for root steps that chown / chmod a directory taken from .env):
#   tiger_path_unsafe <path> [<operator>]         0 and the reason on stdout when root must not hand <path>
#                                                 to an account: not absolute, /, a top-level directory, a
#                                                 system directory or below one, or <operator>'s home itself
#   tiger_path_unsafe_nofollow <path> [<op>]      the same rules on the path as written (.. and // removed,
#                                                 symlinks not followed): for data directories that may be links
#   tiger_dir_link_note <dir> <owner>             0 when <dir> is a symlink host-setup must leave alone; prints
#                                                 what to do when its target is missing or has another owner
#   tiger_dir_blocked_note <operator> <dir>       for pre-deploy: 0 and one line when <dir> goes through a symlink
#                                                 and the operator cannot traverse a directory on the resolved path
#   tiger_backup_root_unsafe <path> <operator> <base dir>...
#                                                 tiger_path_unsafe, plus: a BASE_DIR, above or below one, or
#                                                 any account's home (uid >= 1000, and the operator) or above one
#   tiger_docling_build_unsafe <dir> <base dir>...  the Docling build directory and its parent (as written and
#                                                 physical): none may be unsafe, a BASE_DIR or above one, or
#                                                 below one outside <base>/build/
#   tiger_backup_root_hint <operator> <base dir>...  what to suggest when BACKUP_ROOT is refused (not the
#                                                 default when the default is refused on this host too)
#   tiger_path_blocked_parent <operator> <path>   0 and "dir<TAB>owner mode<TAB>chmod argument" for the first
#                                                 parent the operator cannot traverse; 1 when all pass
#
# sshd reminder (end of a full host-setup):
#   tiger_sshd_missing                            0 and the reason on stdout when openssh-server is not installed, or no
#                                                 sshd listens on TCP or only on loopback; 1 when fine or unknown
# =====================================================================

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "lib/host-setup.sh must be sourced, not executed" >&2
    exit 1
fi

TIGER_HOST_SETUP_STAMP_DIR="${TIGER_HOST_SETUP_STAMP_DIR:-/etc/tigerai/host-setup}"
# Phase 00 has no host-setup.sh; its version line lives in its entry script.
TIGER_HOST_SETUP_00="00-system-setup-gpu-driver-and-docker"
TIGER_HOST_SETUP_00_SCRIPT="deploy.sh"

tiger_host_setup_src() {
    local stack="$1" mod="$2"
    if [ "$mod" = "$TIGER_HOST_SETUP_00" ]; then
        printf '%s\n' "${stack}/${mod}/${TIGER_HOST_SETUP_00_SCRIPT}"
    else
        printf '%s\n' "${stack}/${mod}/host-setup.sh"
    fi
}

# Read with sed, never source: pre-deploy must not execute host-setup code.
tiger_host_setup_version() {
    local f="$1" v
    [ -r "$f" ] || return 2
    v="$(sed -n 's/^HOST_SETUP_VERSION=\([0-9][0-9]*\)$/\1/p' "$f")"
    # Empty or more than one line (a newline inside) is rejected.
    case "$v" in ''|*[!0-9]*) return 2 ;; esac
    printf '%s\n' "$v"
}

tiger_host_setup_operator() {
    case "${SUDO_USER:-}" in ''|root) return 1 ;; esac
    printf '%s\n' "$SUDO_USER"
}

# A module is a directory name starting with a digit; lib/ itself must never pass.
_tiger_host_setup_mod_ok() {
    case "$1" in ''|*/*|[!0-9]*) return 1 ;; esac
}

tiger_host_setup_stamp_write() {
    local mod="$1" ver="$2" dir="$TIGER_HOST_SETUP_STAMP_DIR"
    _tiger_host_setup_mod_ok "$mod" || return 2
    case "$ver" in ''|*[!0-9]*) return 2 ;; esac
    ( umask 022; mkdir -p "$dir" ) || return 1
    # The parent may have been created 700 under umask 077; the operator could not
    # walk through it and every check would report MISSING.
    chmod 0755 "${dir%/*}" "$dir" || return 1
    printf '%s\n' "$ver" > "${dir}/.${mod}.tmp" || return 1
    chmod 0644 "${dir}/.${mod}.tmp" || return 1
    mv -f "${dir}/.${mod}.tmp" "${dir}/${mod}"
}

tiger_host_setup_check() {
    local stack="$1" mod="$2" src want have="" f reason
    src="$(tiger_host_setup_src "$stack" "$mod")"
    if ! want="$(tiger_host_setup_version "$src")"; then
        echo "[${mod}] cannot read HOST_SETUP_VERSION from ${src} — the checkout is incomplete." >&2
        return 2
    fi
    f="${TIGER_HOST_SETUP_STAMP_DIR}/${mod}"
    if [ -r "$f" ]; then have="$(head -n 1 "$f" 2>/dev/null || true)"; fi
    case "$have" in ''|*[!0-9]*) have="" ;; esac
    if [ -n "$have" ] && [ "$have" -ge "$want" ]; then return 0; fi
    if [ -z "$have" ]; then
        reason="no host-setup stamp (${f}); this host has not run this module's host-setup yet"
    else
        reason="host-setup stamp version ${have} is older than the required ${want}; re-run it"
    fi
    printf '[MISSING] %s/host-setup — %s\n' "$mod" "$reason"
    printf '    sudo bash %s/master-deploy.sh host-setup %s\n' "$stack" "$mod"
    return 1
}

# ── Operator layer: crontab and systemd --user ────────────────────────────────
# Must work whether the deploy runs under sudo or as a plain account: under root it
# acts on the operator (crontab -u, runuser); as a plain account it acts directly.
TIGER_LINGER_DIR="${TIGER_LINGER_DIR:-/var/lib/systemd/linger}"
TIGER_RUN_USER_DIR="${TIGER_RUN_USER_DIR:-/run/user}"
TIGER_USER_MANAGER_WAIT="${TIGER_USER_MANAGER_WAIT:-30}"

tiger_operator_user() {
    if [ "$(id -u)" -ne 0 ]; then id -un; return; fi
    case "${SUDO_USER:-}" in
        ''|root)
            echo "Running as root directly, the operator account is unknown — run as the operator (or sudo from it)." >&2
            return 1 ;;
    esac
    if ! id -u -- "$SUDO_USER" >/dev/null 2>&1; then
        echo "SUDO_USER=${SUDO_USER} is not a local account." >&2
        return 1
    fi
    printf '%s\n' "$SUDO_USER"
}

tiger_operator_uid() {
    local op
    op="$(tiger_operator_user)" || return 1
    id -u -- "$op"
}

# Only root switches identity; as a plain account the operator is yourself.
_tiger_as_op() {
    local op="$1"; shift
    if [ "$(id -u)" -eq 0 ]; then runuser -u "$op" -- "$@"; else "$@"; fi
}

# Run a command as the operator (runuser under root) so what it creates belongs to the operator.
tiger_op_run() {
    local op
    op="$(tiger_operator_user)" || return 1
    _tiger_as_op "$op" "$@"
}

_tiger_cron_mark_ok() { case "$1" in ''|*[!A-Za-z0-9_.-]*) return 1 ;; esac; }

# "no crontab" prints nothing and returns 0; any other failure returns 1 —
# treating it as empty would let the next step overwrite the whole crontab.
_tiger_cron_read() {
    local user="$1" err rc=0
    err="$(mktemp)" || return 1
    if [ "$(id -u)" -eq 0 ]; then crontab -u "$user" -l 2>"$err" || rc=$?
    else crontab -l 2>"$err" || rc=$?; fi
    if [ "$rc" -ne 0 ]; then
        if grep -q '^no crontab for ' "$err"; then rc=0; else cat "$err" >&2; fi
    fi
    rm -f "$err"
    return "$rc"
}

_tiger_cron_write() {
    if [ "$(id -u)" -eq 0 ]; then crontab -u "$1" -; else crontab -; fi
}

# $1 content, $2 string, $3 tag (line ends with $2) or fixed (line contains $2); empty content prints no blank line.
_tiger_cron_filter() {
    [ -n "$1" ] || return 0
    printf '%s\n' "$1" | awk -v t="$2" -v mode="$3" '
        mode == "tag"   && length($0) >= length(t) && substr($0, length($0) - length(t) + 1) == t { next }
        mode == "fixed" && index($0, t) > 0 { next }
        { print }'
}

tiger_op_cron_install() {
    local mark="$1" line="${2-}" op cur keep new tag
    _tiger_cron_mark_ok "$mark" || { echo "invalid cron mark: '${mark}' (letters, digits, _ . - only)" >&2; return 2; }
    case "$line" in ''|*$'\n'*) echo "the cron line must be non-empty and single-line" >&2; return 2 ;; esac
    op="$(tiger_operator_user)" || return 1
    tag=" # tigerai:${mark}"
    cur="$(_tiger_cron_read "$op")" || { echo "cannot read ${op}'s crontab; not rewriting it." >&2; return 1; }
    keep="$(_tiger_cron_filter "$cur" "$tag" tag)"
    new="${keep:+${keep}$'\n'}${line}${tag}"
    [ "$new" != "$cur" ] || return 0
    printf '%s\n' "$new" | _tiger_cron_write "$op"
}

tiger_op_cron_remove() {
    local mark="$1" op cur new
    _tiger_cron_mark_ok "$mark" || { echo "invalid cron mark: '${mark}' (letters, digits, _ . - only)" >&2; return 2; }
    op="$(tiger_operator_user)" || return 1
    cur="$(_tiger_cron_read "$op")" || { echo "cannot read ${op}'s crontab; not rewriting it." >&2; return 1; }
    new="$(_tiger_cron_filter "$cur" " # tigerai:${mark}" tag)"
    [ "$new" != "$cur" ] || return 0
    { [ -z "$new" ] || printf '%s\n' "$new"; } | _tiger_cron_write "$op"
}

# Old releases wrote no mark, so the lines are found by a fixed string such as a path;
# only root can edit another account's crontab.
tiger_host_setup_cron_remove() {
    local user="$1" fixed="${2-}" cur new
    [ "$(id -u)" -eq 0 ] || { echo "tiger_host_setup_cron_remove needs root" >&2; return 1; }
    [ -n "$user" ] && [ -n "$fixed" ] || { echo "usage: tiger_host_setup_cron_remove <user> <fixed string>" >&2; return 2; }
    cur="$(_tiger_cron_read "$user")" || { echo "cannot read ${user}'s crontab; not rewriting it." >&2; return 1; }
    new="$(_tiger_cron_filter "$cur" "$fixed" fixed)"
    [ "$new" != "$cur" ] || return 0
    { [ -z "$new" ] || printf '%s\n' "$new"; } | _tiger_cron_write "$user"
}

# logind decides linger by whether this file exists (systemd v255 logind-user.c user_check_linger_file).
tiger_op_linger_enabled() {
    local op="${1:-}"
    [ -n "$op" ] || op="$(tiger_operator_user)" || return 2
    [ -e "${TIGER_LINGER_DIR}/${op}" ]
}

tiger_op_linger_check() {
    local stack="$1" mod="$2" op
    op="$(tiger_operator_user)" || return 2
    tiger_op_linger_enabled "$op" && return 0
    printf '[MISSING] %s/linger — operator %s has no linger; its systemd --user services will not run after boot or logout\n' "$mod" "$op"
    printf '    sudo bash %s/master-deploy.sh host-setup %s\n' "$stack" "$mod"
    return 1
}

_tiger_op_manager_up() { [ -S "${TIGER_RUN_USER_DIR}/$1/systemd/private" ]; }

# enable-linger queues user@UID.service but does not wait for it, so wait for the socket.
tiger_host_setup_enable_linger() {
    local op="$1" uid waited=0
    [ "$(id -u)" -eq 0 ] || { echo "tiger_host_setup_enable_linger needs root" >&2; return 1; }
    uid="$(id -u -- "$op" 2>/dev/null)" || { echo "no such account '${op}'" >&2; return 1; }
    [ "$uid" -ne 0 ] || { echo "not enabling linger for root" >&2; return 1; }
    loginctl enable-linger "$op" || return 1
    while ! _tiger_op_manager_up "$uid"; do
        if [ "$waited" -ge "$TIGER_USER_MANAGER_WAIT" ]; then
            echo "linger is on, but ${op}'s user manager did not come up within ${TIGER_USER_MANAGER_WAIT}s: systemctl status user@${uid}.service" >&2
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

_tiger_op_ready() {
    local op="$1" uid="$2" why=""
    if ! tiger_op_linger_enabled "$op"; then why="operator ${op} has no linger"
    elif ! _tiger_op_manager_up "$uid"; then why="operator ${op}'s user manager is not running (${TIGER_RUN_USER_DIR}/${uid}/systemd/private does not exist)"
    else return 0; fi
    echo "${why} — run the module's host-setup first: ${TIGER_HOST_SETUP_HINT:-sudo bash <stack>/master-deploy.sh host-setup <module>}" >&2
    return 1
}

# Always set XDG_RUNTIME_DIR: the one sudo or cron passes in is not the operator's,
# and systemctl uses it to find the user manager's socket.
tiger_op_systemctl() {
    local op uid
    op="$(tiger_operator_user)" || return 1
    uid="$(id -u -- "$op")" || return 1
    _tiger_op_ready "$op" "$uid" || return 1
    _tiger_as_op "$op" env XDG_RUNTIME_DIR="${TIGER_RUN_USER_DIR}/${uid}" systemctl --user "$@"
}

_tiger_unit_name_ok() {
    case "$1" in */*|.*|*[!A-Za-z0-9_.@-]*) return 1 ;; *.service|*.timer) return 0 ;; esac
    return 1
}

_tiger_op_unit_dir() {
    local home
    home="$(getent passwd "$1" | cut -d: -f6)"
    [ -n "$home" ] || { echo "cannot find $1's home directory" >&2; return 1; }
    printf '%s/.config/systemd/user\n' "$home"
}

tiger_op_unit_install() {
    local name="$1" src="${2-}" op uid dir
    _tiger_unit_name_ok "$name" || { echo "invalid unit name: '${name}'" >&2; return 2; }
    [ -r "$src" ] || { echo "cannot read the unit source file: '${src}'" >&2; return 2; }
    op="$(tiger_operator_user)" || return 1
    uid="$(id -u -- "$op")" || return 1
    _tiger_op_ready "$op" "$uid" || return 1
    dir="$(_tiger_op_unit_dir "$op")" || return 1
    # Written as the operator so the file and directories belong to it; the source goes
    # through stdin, so the operator does not need to read the repo.
    # shellcheck disable=SC2016  # $1 / $2 are expanded by the inner sh, not here
    _tiger_as_op "$op" sh -c 'umask 022 && mkdir -p "$1" && cat > "$1/.$2.tmp" && mv -f "$1/.$2.tmp" "$1/$2"' \
        sh "$dir" "$name" < "$src" || return 1
    tiger_op_systemctl daemon-reload || return 1
    tiger_op_systemctl enable "$name" || return 1
    tiger_op_systemctl restart "$name"
}

tiger_op_unit_remove() {
    local name="$1" op dir
    _tiger_unit_name_ok "$name" || { echo "invalid unit name: '${name}'" >&2; return 2; }
    op="$(tiger_operator_user)" || return 1
    dir="$(_tiger_op_unit_dir "$op")" || return 1
    [ -e "${dir}/${name}" ] || return 0
    tiger_op_systemctl disable --now "$name" || return 1
    _tiger_as_op "$op" rm -f "${dir}/${name}" || return 1
    tiger_op_systemctl daemon-reload
}

# ── Path guards ───────────────────────────────────────────────────────────────
# System directories: the path itself or anything below it is refused (prefix match).
TIGER_SYSTEM_DIRS="/etc /usr /bin /sbin /lib /lib32 /lib64 /libx32 /boot /dev /proc /sys /run /var/lib /var/log /var/run /var/spool /var/cache /var/backups /var/mail /root"

tiger_path_unsafe() {
    local p
    case "$1" in /*) ;; *) echo "it is not an absolute path"; return 0 ;; esac
    # readlink -m: resolve symlinks and .. / // even when the path does not exist yet.
    p="$(readlink -m -- "$1" 2>/dev/null)" || p="$1"
    _tiger_path_rules "$p" "${2:-}"
}

# Same rules on the path as written: .. and // are removed but a symlink is not followed
# (realpath -ms). For data directories whose last component may be a symlink to another disk:
# host-setup leaves such a link and its target alone (tiger_dir_link_note).
tiger_path_unsafe_nofollow() {
    local p
    case "$1" in /*) ;; *) echo "it is not an absolute path"; return 0 ;; esac
    p="$(realpath -ms -- "$1" 2>/dev/null)" || p="$1"
    _tiger_path_rules "$p" "${2:-}"
}

# _tiger_path_rules <normalised path> [<operator>]: the rules shared by the two above.
_tiger_path_rules() {
    local p="$1" op="${2:-}" home d
    [ "$p" != / ] || { echo "it is /"; return 0; }
    case "${p#/}" in */*) ;; *) echo "it is a top-level directory (${p})"; return 0 ;; esac
    for d in $TIGER_SYSTEM_DIRS; do
        case "$p/" in "$d/"*) echo "it is the system directory ${d} or below it"; return 0 ;; esac
    done
    if [ -n "$op" ]; then
        home="$(getent passwd "$op" | cut -d: -f6)"
        if [ -n "$home" ] && [ "$p" = "$(readlink -m -- "$home")" ]; then
            echo "it is ${op}'s home directory"; return 0
        fi
    fi
    return 1
}

# tiger_dir_link_note <dir> <owner>: 0 when the last component of <dir> is a symlink (host-setup
# then leaves the link and its target alone, as the old deploy did: chown -R does not follow it).
# Prints one line when the target is missing or not owned by <owner> (uid:gid, user:group or *).
tiger_dir_link_note() {
    local d="$1" want="$2" t fmt='%u:%g' have
    [ -L "$d" ] || return 1
    # -m: also gives an absolute path for a relative link or a target that is missing or
    # not traversable (readlink -f fails there).
    t="$(readlink -m -- "$d")"
    if [ ! -d "$d" ]; then
        # The target may exist behind a directory the caller (the operator, in pre-deploy)
        # cannot traverse: then the fix is chmod, not creating it.
        _tiger_link_target_unsafe_note "$d" "$t" && return 0
        tiger_dir_blocked_note "${SUDO_USER:-$(id -un)}" "$d" && return 0
        echo "$d is a symlink to ${t}, which is not a directory; host-setup does not follow symlinks: create the target yourself"
        return 0
    fi
    case "$want" in '*') return 0 ;; *[!0-9:]*) fmt='%U:%G' ;; esac
    have="$(stat -L -c "$fmt" "$d")"
    [ "$have" = "$want" ] && return 0
    _tiger_link_target_unsafe_note "$d" "$t" && return 0
    echo "$d is a symlink to $t, owned by $have; host-setup does not follow symlinks; chown the target yourself: sudo chown -R $want $t"
}

# When the target itself is unsafe, print no chown / chmod / create command: pasted as is, it
# would change a system directory, a home or the whole data root.
_tiger_link_target_unsafe_note() {
    local why
    why="$(tiger_path_unsafe "$2" "${SUDO_USER:-$(id -un)}")" \
        || why="$(_tiger_data_root_clash "$2" 2 "${BASE_DIR:-/home/wrt/TigerAI}")" || return 1
    echo "$1 goes through a symlink to $2, which must not be handed to a service account: ${why}; point the setting at a directory of its own"
}

# tiger_dir_blocked_note <operator> <dir>: when <dir> goes through a symlink and the operator cannot
# traverse a directory on the resolved path, print what to do. host-setup changes no modes
# through a symlink, so a hint at host-setup (or "does not exist") would not help.
tiger_dir_blocked_note() {
    local op="$1" d r blk bd bp bf
    d="$(realpath -ms -- "$2")"; r="$(readlink -m -- "$2")"
    [ "$d" != "$r" ] || return 1
    _tiger_link_target_unsafe_note "$d" "$r" && return 0
    blk="$(tiger_path_blocked_parent "$op" "$r")" || return 1
    IFS=$'\t' read -r bd _ bf <<<"$blk"
    # Numeric: container uids (1000, 1001, 1883) often have no name on the host.
    bp="$(stat -L -c '%u:%g %a' "$bd")"
    echo "$d goes through a symlink to $r, and operator $op cannot traverse $bd ($bp); host-setup does not change modes through a symlink: once you have confirmed it can be relaxed, run: sudo chmod $bf $bd"
}

# _tiger_data_root_clash <path> <allow below> <base dir>...: the reason when <path> is a BASE_DIR,
# above one, or below one (<allow below>: 0 nothing, 1 only <base>/build/, 2 anything below,
# for data directories). Data roots hold files owned by container uids, and a backup inside one would back itself up.
_tiger_data_root_clash() {
    local p b allow="$2"
    p="$(readlink -m -- "$1")"; shift 2
    for b in "$@"; do
        [ -n "$b" ] || continue
        b="$(readlink -m -- "$b")"
        case "$b/" in "$p/"*) echo "it is BASE_DIR ${b} or above it"; return 0 ;; esac
        [ "$allow" != 2 ] || continue
        # <base>/build itself is allowed too: it is the default Docling build directory's parent.
        if [ "$allow" = 1 ]; then case "$p/" in "$b/build/"*) continue ;; esac; fi
        case "$p/" in "$b/"*) echo "it is inside BASE_DIR ${b}"; return 0 ;; esac
    done
    return 1
}

tiger_backup_root_unsafe() {
    local p op="$2" h
    tiger_path_unsafe "$1" "$op" && return 0
    p="$(readlink -m -- "$1")"
    shift 2
    _tiger_data_root_clash "$p" 0 "$@" && return 0
    # The nightly job chmods 0700 and deletes old directories in it: never a home or a parent of one.
    while IFS=: read -r _ _ uid _ _ h _; do
        [ "$uid" -ge 1000 ] 2>/dev/null && [ "$uid" -ne 65534 ] || continue
        case "$h" in /?*) ;; *) continue ;; esac
        h="$(readlink -m -- "$h")"
        case "$h/" in "$p/"*) echo "it is the home directory ${h} or above it"; return 0 ;; esac
    done < <(getent passwd)
    return 1
}

# What to suggest when BACKUP_ROOT is refused; the default may be refused on this host too.
tiger_backup_root_hint() {
    local op="$1" why
    shift
    if why="$(tiger_backup_root_unsafe /opt/tigerai/backups "$op" "$@")"; then
        echo "a directory of its own outside BASE_DIR, not a home or a system directory (the default /opt/tigerai/backups cannot be used here: ${why})"
    else
        echo "a directory of its own (default /opt/tigerai/backups)"
    fi
}

tiger_docling_build_unsafe() {
    local d par lpar p why
    case "$1" in /*) ;; *) echo "it is not an absolute path"; return 0 ;; esac
    d="$(readlink -m -- "$1")"; par="$(dirname "$d")"
    lpar="$(dirname "$(realpath -ms -- "$1")")"; shift
    # deploy.sh removes and re-clones the directory. The parent as written is handed to the
    # operator (the one pre-deploy and deploy.sh check); when the directory is a symlink, its
    # target's parent is checked too.
    if why="$(tiger_path_unsafe "$d")" || why="$(_tiger_data_root_clash "$d" 1 "$@")"; then
        echo "$why"; return 0
    fi
    for p in "$lpar" "$par"; do
        if why="$(tiger_path_unsafe "$p")" || why="$(_tiger_data_root_clash "$p" 1 "$@")"; then
            echo "its parent ${p}: ${why}"; return 0
        fi
    done
    return 1
}

# Checked as the operator (runuser under root); a level that does not exist ends the walk.
tiger_path_blocked_parent() {
    local op="$1" d="$2" dirs=() u g c
    # A relative path's dirname converges on . rather than /, and the loop would never end.
    case "$d" in /*) ;; *) return 1 ;; esac
    while [ "$d" != / ]; do d="$(dirname "$d")"; dirs=("$d" "${dirs[@]}"); done
    for d in "${dirs[@]}"; do
        _tiger_as_op "$op" test -x "$d" && continue
        _tiger_as_op "$op" test -e "$d" || return 1
        read -r u g < <(stat -L -c '%u %g' "$d")
        # Only the matching permission class counts: o+x does nothing for the owner or the group.
        if [ "$u" = "$(id -u "$op")" ]; then c='u+x'
        elif id -G "$op" | tr ' ' '\n' | grep -qx "$g"; then c='g+x'
        else c='o+x'; fi
        printf '%s\t%s\t%s\n' "$d" "$(stat -L -c '%U:%G %a' "$d")" "$c"
        return 0
    done
    return 1
}

# ── sshd reminder (end of a full host-setup) ──────────────────────────────────
# 0 = remind, reason on stdout; 1 = fine or unknown (no dpkg-query / ss: that check is skipped,
# host-setup is never stopped).
tiger_sshd_missing() {
    local st out ports p a h lo=""
    if command -v dpkg-query >/dev/null 2>&1; then
        st="$(dpkg-query -W -f='${Status}' openssh-server 2>/dev/null || true)"
        case "$st" in
            *" installed") ;;
            *) echo "openssh-server is not installed"; return 0 ;;
        esac
    fi
    command -v ss >/dev/null 2>&1 || return 1
    out="$(ss -tln 2>/dev/null)" || return 1
    # Only sshd -T shows Port=2222 and a port inside ListenAddress; when it fails (no host key,
    # broken config, no sshd) fall back to grep.
    ports="$(sshd -T 2>/dev/null | awk '$1=="port" {print $2} $1=="listenaddress" {n=split($2,f,":"); print f[n]}' || true)"
    [ -n "$ports" ] || ports="$(grep -hiE '^[[:space:]]*Port[[:space:]]+[0-9]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null \
        | awk '{print $2}' || true)"
    # 22 always counts: when ssh.socket (Ubuntu 22.10+) overrides the port, sshd's config is wrong.
    ports="$( { echo 22; printf '%s\n' "$ports"; } | grep -E '^[0-9]+$' | sort -un | tr '\n' ' ')"
    while read -r a; do
        p="${a##*:}"; h="${a%:*}"; h="${h%%\%*}"
        case " $ports" in *" $p "*) ;; *) continue ;; esac
        # Loopback only cannot be reached remotely, so it does not count.
        case "$h" in 127.*|'[::1]') lo="${lo} ${a}" ;; *) return 1 ;; esac
    done < <(printf '%s\n' "$out" | awk 'NR>1 {print $4}')
    if [ -n "$lo" ]; then
        echo "sshd listens on loopback only (${lo# }) and cannot be reached remotely"
    else
        echo "no sshd is listening on TCP (port ${ports% })"
    fi
    return 0
}
