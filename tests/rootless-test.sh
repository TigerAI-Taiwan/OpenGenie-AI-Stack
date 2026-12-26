#!/bin/bash
# =====================================================================
# TigerAI Rootless Deployment Test Script
# Path: tests/rootless-test.sh
# Purpose: Exercise the rootless split (host-setup as root, deploy as the operator)
#          with stubbed docker / crontab / systemctl / loginctl / apt-get / python3:
#            - lib/host-setup.sh: stamps, operator crontab and systemd --user helpers
#            - master-deploy.sh: permission split, DEPLOY_STEPS, host-setup, init
#            - each module's host-setup.sh / pre-deploy.sh / operator-layer installers
#            - 03-ai-core/lemonade compose: allowed_origins and HF_HOME
#            - migrations/rootless-migrate.sh
# Needs root and a throwaway Linux (it creates a user and writes under /etc), e.g.:
#   docker run --rm -v "$PWD":/w -w /w ubuntu:24.04 bash tests/rootless-test.sh
# The stack is copied into a temp directory first, so no real .env is read or written.
# =====================================================================
# shellcheck disable=SC2016  # yes_ assertions are single-quoted on purpose: they are eval'd later

set -u

if [ "$(id -u)" -ne 0 ] || [ ! -f /.dockerenv ]; then
    echo "Run this as root inside a throwaway container (it adds a user and writes under /etc):" >&2
    echo "  docker run --rm -v \"\$PWD\":/w -w /w ubuntu:24.04 bash tests/rootless-test.sh" >&2
    exit 2
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SRC_STACK="${REPO_DIR}/deployments/compose-stack"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# The operator must be able to walk into the copy.
chmod 755 "$WORK"

STACK="${WORK}/stack"
STATE="${WORK}/state"
STUB="${WORK}/bin"
cp -a "$SRC_STACK" "$STACK"
find "$STACK" -name '.env' -delete
rm -f "$STACK/tiger-tuning.env"

OP=tigerop
id -u "$OP" >/dev/null 2>&1 || useradd -m -U -s /bin/bash "$OP"
OP_UID="$(id -u "$OP")"
OP_HOME="$(getent passwd "$OP" | cut -d: -f6)"
# After the upgrade the operator owns the checkout (rootless-migrate.sh hands it over).
chown -R "$OP:$OP" "$STACK"

PASS=0
FAILED=0
ok()   { PASS=$((PASS + 1)); echo -e "\033[0;32m  PASS\033[0m $1"; }
bad()  { FAILED=$((FAILED + 1)); echo -e "\033[0;31m  FAIL\033[0m $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/        | /'; }
has()  { if printf '%s' "$1" | grep -qF -- "$2"; then ok "$3"; else bad "$3 (missing: $2)" "$1"; fi; }
hasnt(){ if printf '%s' "$1" | grep -qF -- "$2"; then bad "$3 (unexpected: $2)" "$1"; else ok "$3"; fi; }
rc_is(){ if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (exit $1, want $2)" "${4:-}"; fi; }
yes_() { if eval "$1"; then ok "$2"; else bad "$2 (false: $1)" "${3:-}"; fi; }
section() { echo; echo -e "\033[1;34m== $1\033[0m"; }

# --- Stubs --------------------------------------------------------------------
# State: $STATE/calls logs every stubbed call (with the calling user);
#        $STATE/cron/<user> is that user's crontab; $STATE/nodocker makes `docker info` fail;
#        $STATE/driver_ready makes nvidia-smi succeed; $STATE/novenv makes `python3 -m venv` fail;
#        $STATE/nomanager keeps loginctl from bringing up the user manager socket;
#        $STATE/pg_up makes `docker ps` list the postgres container; $STATE/pg_fail makes `docker exec` fail;
#        $STATE/cronfail makes `crontab -l` fail with an error other than "no crontab for".
mkdir -p "$STUB"
cat > "$STUB/docker" <<'EOF'
#!/bin/bash
S="${TEST_STATE:?}"
echo "$(id -un) docker $*" >> "$S/calls"
case "$1" in
    info) [ -e "$S/nodocker" ] && exit 1; exit 0 ;;
    image) [ -e "$S/docker_image" ] && exit 0; exit 1 ;;
    ps) [ -e "$S/pg_up" ] && echo postgres; exit 0 ;;
    exec) [ -e "$S/pg_fail" ] && exit 1; exit 0 ;;
    inspect) exit 0 ;;
esac
exit 0
EOF
cat > "$STUB/crontab" <<'EOF'
#!/bin/bash
S="${TEST_STATE:?}"
user="$(id -un)"
if [ "${1:-}" = -u ]; then user="$2"; shift 2; fi
f="$S/cron/$user"
case "${1:-}" in
    -l) [ -e "$S/cronfail" ] && { echo "crontab: cannot open crontab spool" >&2; exit 1; }
        [ -f "$f" ] || { echo "no crontab for $user" >&2; exit 1; }; cat "$f" ;;
    -)  echo "$(id -un) crontab-write $user" >> "$S/calls"
        t="$f.tmp.$$"; cat > "$t"; mv -f "$t" "$f"; chmod 666 "$f" ;;
    *)  exit 2 ;;
esac
EOF
cat > "$STUB/systemctl" <<'EOF'
#!/bin/bash
echo "$(id -un) systemctl $* XDG=${XDG_RUNTIME_DIR:-}" >> "${TEST_STATE:?}/calls"
exit 0
EOF
cat > "$STUB/loginctl" <<'EOF'
#!/bin/bash
S="${TEST_STATE:?}"
echo "$(id -un) loginctl $*" >> "$S/calls"
[ "$1" = enable-linger ] || exit 0
touch "${TIGER_LINGER_DIR:?}/$2"
[ -e "$S/nomanager" ] && exit 0
d="${TIGER_RUN_USER_DIR:?}/$(id -u "$2")/systemd"
mkdir -p "$d"
perl -MSocket -e 'socket(S, PF_UNIX, SOCK_STREAM, 0) or die; bind(S, sockaddr_un($ARGV[0])) or die' "$d/private"
EOF
cat > "$STUB/apt-get" <<'EOF'
#!/bin/bash
echo "$(id -un) apt-get $*" >> "${TEST_STATE:?}/calls"
EOF
cat > "$STUB/python3" <<'EOF'
#!/bin/bash
S="${TEST_STATE:?}"
echo "$(id -un) python3 $*" >> "$S/calls"
if [ "${1:-}" = -m ] && [ "${2:-}" = venv ]; then
    [ -e "$S/novenv" ] && exit 1
    mkdir -p "$3/bin" && touch "$3/bin/activate" && cp "$0" "$3/bin/python3"
fi
exit 0
EOF
printf '#!/bin/bash\n[ -e "${TEST_STATE:?}/driver_ready" ]\n' > "$STUB/nvidia-smi"
printf '#!/bin/bash\nexit 1\n' > "$STUB/rocm-smi"
printf '#!/bin/bash\nexit 0\n' > "$STUB/git"
printf '#!/bin/bash\nexit 0\n' > "$STUB/make"
chmod 755 "$STUB" "$STUB"/*
# mosquitto_pub lives in its own directory so a test can leave it off PATH.
MQ="${WORK}/mqbin"
mkdir -p "$MQ"
printf '#!/bin/bash\nexit 0\n' > "$MQ/mosquitto_pub"
chmod 755 "$MQ" "$MQ/mosquitto_pub"

BASE="${WORK}/base"
reset_state() {
    rm -rf "$STATE" "$BASE"
    mkdir -p "$STATE/cron" "$STATE/stamps" "$STATE/linger" "$STATE/run"
    : > "$STATE/calls"; : > "$STATE/steps"
    chmod -R 777 "$STATE"
    find "$STACK" -name '.env' -delete
}
calls() { cat "$STATE/calls"; }
mkbase() { mkdir -p "$BASE"; chown "$OP:$OP" "$BASE"; }
stamp() { printf '%s\n' "$2" > "$STATE/stamps/$1"; chmod 644 "$STATE/stamps/$1"; }

# Common environment; PATH puts the stubs first.
TENV=(TEST_STATE="$STATE" TIGER_HOST_SETUP_STAMP_DIR="$STATE/stamps" TIGER_LINGER_DIR="$STATE/linger"
      TIGER_RUN_USER_DIR="$STATE/run" TIGER_USER_MANAGER_WAIT=2 BASE_DIR="$BASE"
      PATH="$STUB:$MQ:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
# as_root <cmd...>: root via sudo from the operator.  as_rootd: root logged in directly.  as_op: the operator.
as_root()  { env -i "${TENV[@]}" TIGER_PLATFORM="${PLAT:-nvidia}" HOME=/root SUDO_USER="$OP" "$@" 2>&1; }
as_rootd() { env -i "${TENV[@]}" TIGER_PLATFORM="${PLAT:-nvidia}" HOME=/root "$@" 2>&1; }
as_op()    { runuser -u "$OP" -- env -i "${TENV[@]}" TIGER_PLATFORM="${PLAT:-nvidia}" HOME="$OP_HOME" USER="$OP" "$@" 2>&1; }

# hs_lib <runner> <code>: source lib/host-setup.sh (and log.sh) in a fresh bash and eval code.
hs_lib() {
    local runner="$1"; shift
    "$runner" bash -c 'source "$1/lib/log.sh"; source "$1/lib/host-setup.sh"; shift; eval "$*"' _ "$STACK" "$@"
}

# =====================================================================
section "lib/host-setup.sh: versions and stamps"
reset_state
printf 'x\nHOST_SETUP_VERSION=3\n' > "$WORK/v-ok"
printf 'HOST_SETUP_VERSION=3\nHOST_SETUP_VERSION=4\n' > "$WORK/v-two"
printf 'HOST_SETUP_VERSION=abc\n' > "$WORK/v-bad"
out="$(hs_lib as_root "tiger_host_setup_version $WORK/v-ok")"; rc=$?
rc_is "$rc" 0 "version: one valid line"; has "$out" "3" "  prints 3"
out="$(hs_lib as_root "tiger_host_setup_version $WORK/v-two")"; rc=$?; rc_is "$rc" 2 "version: two lines -> 2"
out="$(hs_lib as_root "tiger_host_setup_version $WORK/v-bad")"; rc=$?; rc_is "$rc" 2 "version: non-numeric -> 2"
out="$(hs_lib as_root "tiger_host_setup_version $WORK/nope")"; rc=$?; rc_is "$rc" 2 "version: missing file -> 2"
out="$(hs_lib as_root 'echo "00=[$TIGER_HOST_SETUP_00]"')"
has "$out" "00=[00-system-setup-gpu-driver-and-docker]" "TIGER_HOST_SETUP_00 names Phase 00"

out="$(hs_lib as_op "tiger_host_setup_check $STACK 05-automation-n8n")"; rc=$?
rc_is "$rc" 1 "check: no stamp -> 1"
has "$out" "[MISSING] 05-automation-n8n/host-setup" "  prints [MISSING]"
has "$out" "sudo bash $STACK/master-deploy.sh host-setup 05-automation-n8n" "  with the host-setup command"
stamp 05-automation-n8n 0
out="$(hs_lib as_op "tiger_host_setup_check $STACK 05-automation-n8n")"; rc=$?
rc_is "$rc" 1 "check: stamp older than required -> 1"; has "$out" "re-run" "  says to re-run"
stamp 05-automation-n8n 99
out="$(hs_lib as_op "tiger_host_setup_check $STACK 05-automation-n8n")"; rc=$?
rc_is "$rc" 0 "check: stamp >= required -> 0"
out="$(hs_lib as_op "tiger_host_setup_check $STACK 07-validation-stack")"; rc=$?
rc_is "$rc" 2 "check: no HOST_SETUP_VERSION to compare with -> 2"
out="$(hs_lib as_op "tiger_host_setup_check $STACK 00-system-setup-gpu-driver-and-docker")"; rc=$?
rc_is "$rc" 1 "check: Phase 00 reads its version from deploy.sh"

rm -rf "$STATE/stamps"
out="$(hs_lib as_root 'tiger_host_setup_stamp_write 05-automation-n8n 7 && echo WROTE')"
has "$out" "WROTE" "stamp_write succeeds as root"
yes_ '[ "$(cat "$STATE/stamps/05-automation-n8n")" = 7 ]' "  stamp holds the version"
yes_ '[ "$(stat -c %a "$STATE/stamps/05-automation-n8n")" = 644 ]' "  stamp is 0644"
yes_ '[ "$(stat -c %a "$STATE/stamps")" = 755 ]' "  stamp dir is 0755"
out="$(hs_lib as_root 'tiger_host_setup_stamp_write lib 1; echo "rc=$?"')"
has "$out" "rc=2" "stamp_write refuses a non-module name"

# =====================================================================
section "lib/host-setup.sh: operator and crontab"
reset_state
out="$(hs_lib as_root 'tiger_operator_user')"; has "$out" "$OP" "operator under sudo is SUDO_USER"
out="$(hs_lib as_op 'tiger_operator_user')"; has "$out" "$OP" "operator as a plain account is itself"
out="$(hs_lib as_rootd 'tiger_operator_user; echo "rc=$?"')"
has "$out" "rc=1" "root logged in directly has no operator"

printf '1 1 * * * keep-me\n0 5 * * * old-line # tigerai:demo\n0 6 * * * other # tigerai:demo2\n' > "$STATE/cron/$OP"
chmod 666 "$STATE/cron/$OP"
out="$(hs_lib as_root 'tiger_op_cron_install demo "0 5 * * * new-line"; echo "rc=$?"')"
has "$out" "rc=0" "cron_install (root, SUDO_USER) succeeds"
cur="$(cat "$STATE/cron/$OP")"
has "$cur" "1 1 * * * keep-me" "  keeps unrelated lines"
has "$cur" "0 6 * * * other # tigerai:demo2" "  keeps another mark's line"
has "$cur" "0 5 * * * new-line # tigerai:demo" "  installs the marked line"
hasnt "$cur" "old-line" "  replaces only its own marked line"
yes_ '[ ! -e "$STATE/cron/root" ]' "  root's crontab untouched"
n_before="$(grep -c crontab-write "$STATE/calls")"
out="$(hs_lib as_root 'tiger_op_cron_install demo "0 5 * * * new-line"; echo "rc=$?"')"
n_after="$(grep -c crontab-write "$STATE/calls")"
has "$out" "rc=0" "cron_install again succeeds"
rc_is "$n_after" "$n_before" "  idempotent: no second write"
out="$(hs_lib as_op 'tiger_op_cron_install demo2 "0 7 * * * mine"; echo "rc=$?"')"
has "$(cat "$STATE/cron/$OP")" "0 7 * * * mine # tigerai:demo2" "cron_install as the operator writes its own crontab"
out="$(hs_lib as_root 'tiger_op_cron_install "bad mark" "x"; echo "rc=$?"')"
has "$out" "rc=2" "cron_install rejects a bad mark"
out="$(hs_lib as_root 'tiger_op_cron_remove demo; echo "rc=$?"')"
yes_ '! grep -q "# tigerai:demo$" "$STATE/cron/$OP"' "cron_remove drops the marked line" "$(cat "$STATE/cron/$OP")"
has "$(cat "$STATE/cron/$OP")" "# tigerai:demo2" "  keeps the other mark"
has "$(cat "$STATE/cron/$OP")" "keep-me" "  and keeps the rest"

rm -f "$STATE/cron/$OP"
out="$(hs_lib as_root 'tiger_op_cron_install demo "0 5 * * * fresh"; echo "rc=$?"')"
yes_ '[ "$(cat "$STATE/cron/$OP")" = "0 5 * * * fresh # tigerai:demo" ]' "cron_install on an empty crontab adds no blank line" "$(cat "$STATE/cron/$OP")"

printf '@reboot cd /x && monitor_device.py\n1 1 * * * keep-me\n' > "$STATE/cron/root"
out="$(hs_lib as_root 'tiger_host_setup_cron_remove root monitor_device.py; echo "rc=$?"')"
has "$out" "rc=0" "host_setup_cron_remove succeeds"
hasnt "$(cat "$STATE/cron/root")" "monitor_device.py" "  removes the legacy root line"
has "$(cat "$STATE/cron/root")" "keep-me" "  keeps the others"
out="$(hs_lib as_op 'tiger_host_setup_cron_remove root x; echo "rc=$?"')"
has "$out" "rc=1" "host_setup_cron_remove needs root"

# A crontab that cannot be read must not be taken as empty and overwritten.
printf '1 1 * * * keep-me\n0 5 * * * x # tigerai:demo\n' > "$STATE/cron/$OP"; chmod 666 "$STATE/cron/$OP"
printf '@reboot monitor_device.py\n' > "$STATE/cron/root"
touch "$STATE/cronfail"
n_before="$(grep -c crontab-write "$STATE/calls")"
out="$(hs_lib as_root 'tiger_op_cron_install demo "0 5 * * * new"; echo "rc=$?"')"
hasnt "$out" "rc=0" "crontab read failure: cron_install fails"
out="$(hs_lib as_root 'tiger_op_cron_remove demo; echo "rc=$?"')"
hasnt "$out" "rc=0" "crontab read failure: cron_remove fails"
out="$(hs_lib as_root 'tiger_host_setup_cron_remove root monitor_device.py; echo "rc=$?"')"
hasnt "$out" "rc=0" "crontab read failure: host_setup_cron_remove fails"
rm -f "$STATE/cronfail"
rc_is "$(grep -c crontab-write "$STATE/calls")" "$n_before" "  and none of them writes a crontab"
has "$(cat "$STATE/cron/$OP")" "keep-me" "  the operator's crontab is intact"
has "$(cat "$STATE/cron/root")" "monitor_device.py" "  root's crontab is intact"

section "lib/host-setup.sh: path guards"
pu() { hs_lib as_root "tiger_path_unsafe $(printf '%q' "$1") ${2:-}; echo \"rc=\$?\""; }
for p in /opt/tigerai/backups /srv/tigerai/backups /var/tmp/tigerai /data/x/y; do
    has "$(pu "$p" "$OP")" "rc=1" "path guard accepts $p"
done
for p in / // /home /opt /srv /opt/ /var/lib /var/lib/x /etc/tigerai /usr/local/x /lib64/x /root/b /boot/x /opt/../etc/x relative; do
    has "$(pu "$p" "$OP")" "rc=0" "path guard refuses $p"
done
has "$(pu "$OP_HOME" "$OP")" "home directory" "path guard refuses the operator's home itself"
has "$(pu "$OP_HOME/backups" "$OP")" "rc=1" "  but accepts a directory below it"
has "$(pu /var/lib/x)" "system directory /var/lib" "  the reason names the system directory"
for p in /var/spool /var/spool/cron /var/cache/x /var/backups /var/mail/x; do
    has "$(pu "$p" "$OP")" "rc=0" "path guard refuses $p"
done

# BACKUP_ROOT: also never BASE_DIR (equal, above or below) nor any account's home or a parent of one.
id -u other >/dev/null 2>&1 || { mkdir -p /srv/people; useradd -m -d /srv/people/other -u 1500 other; }
bu() { hs_lib as_root "tiger_backup_root_unsafe $(printf '%q' "$1") $OP $(printf '%q' "$BASE"); echo \"rc=\$?\""; }
has "$(bu /opt/tigerai/backups)" "rc=1" "backup-root guard accepts the default /opt/tigerai/backups"
has "$(bu "$OP_HOME/tigerai-backups")" "rc=1" "  accepts a dedicated directory below a home"
has "$(bu /srv/people/other/backups)" "rc=1" "  and below another account's home"
for p in "$BASE" "$BASE/backups" "$BASE/build/bk" "$BASE/x/../backups" "$WORK" "$OP_HOME" /srv/people /srv/people/other /var/lib/x /var/backups; do
    has "$(bu "$p")" "rc=0" "backup-root guard refuses $p"
done
has "$(bu "$BASE/backups")" "BASE_DIR" "  the reason names BASE_DIR"
has "$(bu /srv/people)" "home" "  the reason names the home directory"

# DOCLING_BUILD_DIR: one rule for 06's host-setup and the migration.
db() { hs_lib as_root "tiger_docling_build_unsafe $(printf '%q' "$1") $(printf '%q' "$BASE"); echo \"rc=\$?\""; }
for p in "$BASE/build/docling-serve" "$WORK/bld/docling-serve" /opt/tigerai/docling-serve; do
    has "$(db "$p")" "rc=1" "docling build guard accepts $p"
done
for p in "$BASE/docling-serve" "$BASE/build" "$BASE" "$WORK" /opt/docling-serve /var/lib/docling/x /srv/aa/..; do
    has "$(db "$p")" "rc=0" "docling build guard refuses $p"
done
mkdir -p /mnt/t/dlsrc; ln -sfn /mnt/t/dlsrc /opt/dl-link
has "$(db /opt/dl-link)" "its parent /opt:" "docling build guard checks the parent as written of a symlink"
rm -f /opt/dl-link

# The suggested default is refused too when it lies inside BASE_DIR.
bh() { hs_lib as_root "tiger_backup_root_hint $OP $1"; }
has "$(bh "$BASE")" "(default /opt/tigerai/backups)" "backup-root hint suggests the default"
has "$(bh /opt/tigerai)" "the default /opt/tigerai/backups cannot be used here" "  but not when it is refused on this host"

# A symlink to an unsafe target must not come with a chown command to paste.
mkdir -p "$WORK/nf"
for p in /models /etc "$OP_HOME"; do
    ln -sfn "$p" "$WORK/nf/unsafe"
    out="$(hs_lib as_root "tiger_dir_link_note $WORK/nf/unsafe 4242:4242")"
    has "$out" "must not be handed to a service account" "symlink to $p: says it is unsafe"
    hasnt "$out" "sudo" "  and prints no command"
done

# sshd reminder; ss / dpkg-query / sshd are shell functions here.
sm() { hs_lib as_root "dpkg-query() { printf '%s' '$1'; }; sshd() { echo 'port $3'; }; ss() { printf 'H\nLISTEN 0 1 %s x\n' '$2'; }; tiger_sshd_missing; echo \"rc=\$?\""; }
I="install ok installed"
has "$(sm "" 0.0.0.0:22 22)" "openssh-server is not installed" "sshd reminder: not installed"
for p in 0.0.0.0:22 '[::]:22' '*:22'; do has "$(sm "$I" "$p" 22)" "rc=1" "  none when listening on $p"; done
has "$(sm "$I" 0.0.0.0:2222 2222)" "rc=1" "  none on the port sshd -T reports"
for p in 127.0.0.1:22 '[::1]:22'; do has "$(sm "$I" "$p" 22)" "sshd listens on loopback only" "  loopback only: $p"; done
has "$(sm "$I" 0.0.0.0:80 22)" "no sshd is listening on TCP" "  nothing on the ssh port"

# Data directories that host-setup chowns: normalised without following a symlink.
mkdir -p "$WORK/nf"; ln -sfn /models "$WORK/nf/models"
pn() { hs_lib as_root "tiger_path_unsafe_nofollow $(printf '%q' "$1"); echo \"rc=\$?.\""; }
has "$(pn "$WORK/nf/models")" "rc=1." "nofollow guard accepts a symlink to a top-level directory"
for p in /srv/aa/.. // /srv /var/lib/x "$WORK/nf/models/../../../../etc"; do
    has "$(pn "$p")" "rc=0." "nofollow guard refuses $p"
done

# tiger_path_blocked_parent names the permission class that matters.
mkdir -p "$WORK/bpu/x" "$WORK/bpg/x"
chown "$OP:root" "$WORK/bpu"; chmod 600 "$WORK/bpu"
chown "root:$OP" "$WORK/bpg"; chmod 700 "$WORK/bpg"
out="$(hs_lib as_root "tiger_path_blocked_parent $OP $WORK/bpu/x/y")"
has "$out" "$WORK/bpu	$OP:root 600	u+x" "blocked parent owned by the operator -> u+x"
out="$(hs_lib as_root "tiger_path_blocked_parent $OP $WORK/bpg/x/y")"
has "$out" "$WORK/bpg	root:$OP 700	g+x" "blocked parent in the operator's group -> g+x"

# =====================================================================
section "lib/host-setup.sh: linger and systemd --user"
reset_state
out="$(hs_lib as_op "tiger_op_linger_check $STACK 09-monitoring-alerting")"; rc=$?
rc_is "$rc" 1 "linger_check: not enabled -> 1"; has "$out" "[MISSING] 09-monitoring-alerting/linger" "  prints [MISSING]"
printf '[Unit]\nDescription=t\n' > "$WORK/unit"
out="$(hs_lib as_root "tiger_op_unit_install demo.service $WORK/unit; echo rc=\$?")"
has "$out" "rc=1" "unit_install without linger fails"
has "$out" "linger" "  says linger is missing"
out="$(hs_lib as_root "TIGER_HOST_SETUP_HINT=HINT-X; tiger_op_unit_install demo.service $WORK/unit; echo rc=\$?")"
has "$out" "HINT-X" "  points at TIGER_HOST_SETUP_HINT"
out="$(hs_lib as_root "tiger_host_setup_enable_linger $OP && echo LINGER_OK")"
has "$out" "LINGER_OK" "enable_linger succeeds once the user manager is up"
yes_ '[ -e "$STATE/linger/$OP" ]' "  linger file exists"
out="$(hs_lib as_op "tiger_op_linger_check $STACK 09-monitoring-alerting && echo LCHK_OK")"
has "$out" "LCHK_OK" "linger_check: enabled -> 0"
out="$(hs_lib as_root "tiger_op_unit_install demo.service $WORK/unit; echo rc=\$?")"
has "$out" "rc=0" "unit_install succeeds with linger"
U="$OP_HOME/.config/systemd/user/demo.service"
yes_ '[ -f "$U" ]' "  unit written under ~/.config/systemd/user"
yes_ '[ "$(stat -c %U "$U")" = "$OP" ]' "  unit owned by the operator"
has "$(calls)" "$OP systemctl --user daemon-reload XDG=$STATE/run/$OP_UID" "  daemon-reload as the operator with its XDG_RUNTIME_DIR"
has "$(calls)" "$OP systemctl --user enable demo.service" "  enable"
has "$(calls)" "$OP systemctl --user restart demo.service" "  restart"
out="$(hs_lib as_root "tiger_op_unit_remove demo.service; echo rc=\$?")"
has "$out" "rc=0" "unit_remove succeeds"
yes_ '[ ! -e "$U" ]' "  unit file removed"
has "$(calls)" "$OP systemctl --user disable --now demo.service" "  disable --now"
out="$(hs_lib as_root "tiger_op_unit_remove demo.service; echo rc=\$?")"
has "$out" "rc=0" "unit_remove when absent is a no-op"
rm -rf "${OP_HOME:?}/.config"
reset_state
touch "$STATE/nomanager"
out="$(hs_lib as_root "tiger_host_setup_enable_linger $OP; echo rc=\$?")"
has "$out" "rc=1" "enable_linger fails if the user manager never comes up"

# =====================================================================
# master-deploy.sh against a stack whose modules are stubs.
MS="${WORK}/mstack"
rm -rf "${MS:?}"; cp -a "$STACK" "$MS"
for f in "$MS"/*/deploy.sh "$MS"/*/*/deploy.sh; do
    case "$f" in */00-system-setup-gpu-driver-and-docker/deploy.sh) continue ;; esac
    rel="${f#"$MS"/}"; rel="${rel%/deploy.sh}"
    printf '#!/bin/bash\necho "STEP %s $*" >> "${TEST_STATE:?}/steps"\n' "$rel" > "$f"
done
for f in "$MS"/*/pre-deploy.sh "$MS"/*/*/pre-deploy.sh; do [ -f "$f" ] && printf '#!/bin/bash\nexit 0\n' > "$f"; done
rm -f "$MS"/[0-9]*/host-setup.sh
printf 'HOST_SETUP_VERSION=1\necho "HS 05 $(id -un) op=$TIGER_HOST_SETUP_OPERATOR args=$*" >> "$TEST_STATE/steps"\nexit "${HS05_RC:-0}"\n' > "$MS/05-automation-n8n/host-setup.sh"
printf '#!/bin/bash\nexit "${PD05_RC:-0}"\n' > "$MS/05-automation-n8n/pre-deploy.sh"
printf 'HOST_SETUP_VERSION=4\necho "HS 09 $(id -un) op=$TIGER_HOST_SETUP_OPERATOR" >> "$TEST_STATE/steps"\n' > "$MS/09-monitoring-alerting/host-setup.sh"
printf '#!/bin/bash\necho "INSTALL $(id -un) $*" >> "${TEST_STATE:?}/steps"\nexit "${INSTALL_RC:-0}"\n' > "$MS/00-system-setup-gpu-driver-and-docker/resource/nvidia/install.sh"
chmod -R a+rX "$MS"
steps() { cat "$STATE/steps" 2>/dev/null; }
M="$MS/master-deploy.sh"

section "master-deploy.sh: DEPLOY_STEPS"
d="$(sed -n '/^DEPLOY_STEPS=(/,/^)/p' "$SRC_STACK/master-deploy.sh")"
hasnt "$d" '"00-system-setup-gpu-driver-and-docker"' "DEPLOY_STEPS no longer lists Phase 00"
has "$d" '"01-infra-webssh-portainer"' "DEPLOY_STEPS lists 01"
hasnt "$(cat "$SRC_STACK/master-deploy.sh")" '"${DEPLOY_STEPS[@]:1}"' "no loop skips the first entry"
hasnt "$(cat "$SRC_STACK/master-deploy.sh")" 'i>=1;' "clean's reverse loop reaches index 0"

section "master-deploy.sh: permission split"
reset_state
for a in host-setup system backup restore; do
    out="$(as_op bash "$M" "$a")"; rc=$?
    rc_is "$rc" 1 "$a as the operator stops"; has "$out" "sudo bash $M $a" "  says to use sudo"
done
touch "$STATE/nodocker"
for a in pre-deploy all app restart status check clean; do
    out="$(as_op bash "$M" "$a")"; rc=$?
    rc_is "$rc" 1 "$a without usable docker stops"
    has "$out" "docker info" "  explains docker is not usable"
done
rm -f "$STATE/nodocker"
out="$(as_rootd bash "$M" host-setup)"; rc=$?
rc_is "$rc" 1 "host-setup as root logged in directly stops"
has "$out" "SUDO_USER" "  asks for sudo from the operator account"
out="$(as_op bash "$M")"; rc=$?
rc_is "$rc" 1 "no action prints usage and exits 1"
has "$out" "sudo bash $M {host-setup [<module>] | system | backup | restore}" "  usage has the root line"
has "$out" "bash $M {init | pre-deploy | all | restart | app | status | check | clean}" "  usage has the operator line"
has "$out" "Phase 01 → 10" "  all/app describe OpenGenie's own range"

section "master-deploy.sh: host-setup"
reset_state
out="$(as_root bash "$M" host-setup)"; rc=$?
rc_is "$rc" 10 "driver just installed -> exit 10" "$out"
has "$out" "reboot" "  prints the reboot steps"
has "$out" "bash $M init && bash $M all" "  then the operator's commands"
yes_ '[ ! -e "$STATE/stamps/00-system-setup-gpu-driver-and-docker" ]' "  no Phase 00 stamp"
hasnt "$(steps)" "HS 05" "  module host-setups not run"
has "$(steps)" "INSTALL root" "  install script ran as root"
yes_ '[ -d "$BASE" ] && [ "$(stat -c %U:%G "$BASE")" = "$OP:$OP" ]' "  BASE_DIR created and owned by the operator"

reset_state
touch "$STATE/driver_ready"
out="$(as_root env INSTALL_RC=3 bash "$M" host-setup)"; rc=$?
rc_is "$rc" 3 "install script failure -> its exit code"
yes_ '[ ! -e "$STATE/stamps/00-system-setup-gpu-driver-and-docker" ]' "  no Phase 00 stamp"

reset_state
touch "$STATE/driver_ready"
out="$(as_root bash "$M" host-setup)"; rc=$?
rc_is "$rc" 0 "driver ready -> exit 0" "$out"
has "$out" "openssh-server is not installed" "  full host-setup ends with the sshd reminder"
yes_ '[ "$(cat "$STATE/stamps/00-system-setup-gpu-driver-and-docker")" = 2 ]' "  Phase 00 stamp = its HOST_SETUP_VERSION (2)"
yes_ '[ "$(cat "$STATE/stamps/05-automation-n8n")" = 1 ]' "  05 stamped with 1"
yes_ '[ "$(cat "$STATE/stamps/09-monitoring-alerting")" = 4 ]' "  09 stamped with 4"
has "$(steps)" "HS 05 root op=$OP" "  module host-setup runs as root with TIGER_HOST_SETUP_OPERATOR"
yes_ '[ "$(steps | grep -n "HS 05" | cut -d: -f1)" -lt "$(steps | grep -n "HS 09" | cut -d: -f1)" ]' "  modules run in directory order"

reset_state
out="$(as_root bash "$M" host-setup 05-automation-n8n extra)"; rc=$?
rc_is "$rc" 0 "host-setup <module> -> exit 0" "$out"
has "$(steps)" "HS 05 root op=$OP args=extra" "  runs that module with its arguments"
hasnt "$(steps)" "INSTALL" "  does not run Phase 00"
hasnt "$(steps)" "HS 09" "  does not run other modules"
yes_ '[ -e "$STATE/stamps/05-automation-n8n" ] && [ ! -e "$STATE/stamps/09-monitoring-alerting" ]' "  stamps only that module"
reset_state
out="$(as_root bash "$M" host-setup 05-automation-n8n/)"; rc=$?
rc_is "$rc" 0 "host-setup <module>/ (trailing slash) -> exit 0" "$out"
has "$(steps)" "HS 05 root" "  runs that module"
yes_ '[ -e "$STATE/stamps/05-automation-n8n" ]' "  and stamps it under its plain name"

reset_state
touch "$STATE/driver_ready"
out="$(as_root env HS05_RC=4 bash "$M" host-setup)"; rc=$?
yes_ '[ "$rc" -ne 0 ]' "a module host-setup failing -> non-zero" "rc=$rc $out"
yes_ '[ ! -e "$STATE/stamps/05-automation-n8n" ]' "  no stamp for the failed module"
hasnt "$(steps)" "HS 09" "  later modules are not run"
yes_ '[ ! -e "$STATE/stamps/09-monitoring-alerting" ]' "  and not stamped"
out="$(as_root bash "$M" host-setup 07-validation-stack)"; rc=$?
rc_is "$rc" 1 "host-setup of a module without host-setup.sh stops"
out="$(as_root bash "$M" host-setup lib)"; rc=$?
rc_is "$rc" 1 "host-setup lib stops"

reset_state
touch "$STATE/driver_ready"
out="$(as_root bash "$M" system)"; rc=$?
rc_is "$rc" 0 "system -> exit 0"
has "$(steps)" "INSTALL root" "  runs Phase 00"
yes_ '[ -e "$STATE/stamps/00-system-setup-gpu-driver-and-docker" ]' "  and stamps it"
rm -f "$STATE/driver_ready"
out="$(as_root bash "$M" system)"; rc=$?
rc_is "$rc" 10 "system with the driver just installed -> exit 10"

section "master-deploy.sh: init / pre-deploy / all / app / clean as the operator"
reset_state
mkbase
out="$(as_root bash "$M" init)"; rc=$?
rc_is "$rc" 1 "init as root stops"; has "$out" "bash $M init" "  says to run it as the operator"
out="$(as_op bash "$M" init)"; rc=$?
rc_is "$rc" 1 "init without the Phase 00 stamp stops"; has "$out" "host-setup" "  points at host-setup"
hasnt "$(steps)" "00-pre-flight-advisor" "  advisor not run"
stamp 00-system-setup-gpu-driver-and-docker 2
out="$(as_op bash "$M" init)"; rc=$?
rc_is "$rc" 0 "init with the stamp -> exit 0" "$out"
has "$(steps)" "STEP 00-pre-flight-advisor" "  runs the advisor"
hasnt "$(steps)" "INSTALL" "  does not install drivers"

reset_state
mkbase
out="$(as_op bash "$M" pre-deploy)"; rc=$?
rc_is "$rc" 1 "pre-deploy without the Phase 00 stamp -> exit 1"
has "$out" "[MISSING] 00-system-setup-gpu-driver-and-docker/host-setup" "  reports the missing stamp"
has "$out" "bash $M pre-deploy" "  FATAL hint uses bash, not sudo"
hasnt "$out" "sudo $M pre-deploy" "  no sudo in the confirm hint"
stamp 00-system-setup-gpu-driver-and-docker 2
chown root:root "$BASE"
out="$(as_op bash "$M" pre-deploy)"; rc=$?
rc_is "$rc" 1 "pre-deploy with BASE_DIR owned by root -> exit 1"
has "$out" "[MISSING] master/BASE_DIR" "  reports BASE_DIR"
chown "$OP:$OP" "$BASE"
out="$(as_op bash "$M" pre-deploy)"; rc=$?
rc_is "$rc" 0 "pre-deploy with stamp and BASE_DIR -> exit 0" "$out"
rm -f "$STATE/stamps/00-system-setup-gpu-driver-and-docker"
out="$(as_op bash "$M" all)"; rc=$?
rc_is "$rc" 1 "all without the Phase 00 stamp deploys nothing"
yes_ '[ -z "$(steps)" ]' "  no module ran" "$(steps)"

stamp 00-system-setup-gpu-driver-and-docker 2
: > "$STATE/steps"
out="$(as_op env PD05_RC=2 bash "$M" all)"; rc=$?
yes_ '[ "$rc" -ne 0 ]' "a module pre-deploy that cannot check (exit 2) aborts all" "rc=$rc $out"
has "$out" "05-automation-n8n/pre-deploy.sh could not complete its check (exit 2)" "  names the module"
yes_ '[ -z "$(steps)" ]' "  nothing deployed" "$(steps)"
out="$(as_op env PD05_RC=2 bash "$M" pre-deploy)"; rc=$?
yes_ '[ "$rc" -ne 0 ]' "  pre-deploy alone also stops" "rc=$rc"
has "$out" "cannot tell whether anything is missing. Aborting" "  as an abort, not as a missing item"
for a in all app restart; do
    out="$(as_root bash "$M" "$a")"
    has "$out" "'$a' does not need root" "$a under sudo warns to run it as the operator"
done
out="$(as_op bash "$M" status)"
hasnt "$out" "does not need root" "  no warning as the operator"
: > "$STATE/steps"
out="$(as_op bash "$M" app)"; rc=$?
rc_is "$rc" 0 "app -> exit 0" "$out"
s="$(steps)"
yes_ '[ "$(printf "%s\n" "$s" | head -n 1)" = "STEP 01-infra-webssh-portainer all" ]' "app starts at 01" "$s"
has "$s" "STEP 10-observability-grafana all" "app ends at 10"
hasnt "$s" "00-system" "app never runs Phase 00"
: > "$STATE/steps"
out="$(as_op bash "$M" all)"; rc=$?
rc_is "$rc" 0 "all -> exit 0" "$out"
s="$(steps)"
yes_ '[ "$(printf "%s\n" "$s" | head -n 1)" = "STEP 01-infra-webssh-portainer all" ]' "all starts at 01" "$s"
has "$s" "STEP 08-backup-recovery cron" "all installs the 08 cron"
has "$s" "STEP 06-rag-stack-docling-qdrant-mosquitto cron" "all installs the 06 cron"
hasnt "$s" "INSTALL" "all never installs drivers"
has "$out" "host-setup" "all warns that Phase 00 moved to host-setup"
hasnt "$out" "please reboot" "all no longer asks for a reboot"
: > "$STATE/steps"
out="$(as_op bash "$M" clean)"; rc=$?
rc_is "$rc" 0 "clean -> exit 0"
s="$(steps)"
has "$s" "STEP 01-infra-webssh-portainer down" "clean reaches 01"
yes_ '[ "$(printf "%s\n" "$s" | head -n 1)" = "STEP 10-observability-grafana down" ]' "clean starts at 10" "$s"
hasnt "$s" "00-system" "clean never touches Phase 00"

# =====================================================================
printf '#!/bin/bash\nexec "$@"\n' > "$STUB/sudo"; chmod 755 "$STUB/sudo"
L="$STACK/03-ai-core"
section "03-ai-core: host-setup / lemonade pre-deploy / lemonade deploy guard"
reset_state
PLAT=amd
out="$(as_op env INFERENCE_BACKEND=lemonade bash "$L/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup as the operator stops"; has "$out" "needs root" "  says it needs root"
out="$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models" bash "$L/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup with BASE_DIR missing stops"
yes_ '[ ! -e "$BASE/models" ]' "  MODELS_DIR not created"
mkbase
out="$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models" bash "$L/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup (amd, lemonade) -> exit 0" "$out"
yes_ '[ "$(stat -c %U:%G "$BASE/models")" = "$OP:$OP" ]' "  MODELS_DIR owned by the operator"
out="$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models" bash "$L/host-setup.sh" extra)"; rc=$?
rc_is "$rc" 1 "host-setup takes no arguments"
for p in /srv /var/spool/models /srv/aa/.. /etc/models; do
    out="$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$p" bash "$L/host-setup.sh")"; rc=$?
    rc_is "$rc" 1 "host-setup: MODELS_DIR=$p stops"
    has "$out" "MODELS_DIR=$p is refused" "  says why"
done
yes_ '[ "$(stat -c %U /srv)" = root ] && [ ! -e /var/spool/models ] && [ ! -e /etc/models ]' "  nothing created or handed over"
# The operator's home, BASE_DIR itself or above it: the whole tree would be handed over.
for p in "$OP_HOME" "$BASE" "$WORK"; do
    has "$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$p" bash "$L/host-setup.sh")" "MODELS_DIR=$p is refused" "host-setup: MODELS_DIR=$p is refused"
    for v in N8N_DIR FILES_DIR; do
        has "$(as_root env "$v=$p" bash "$STACK/05-automation-n8n/host-setup.sh")" "$v=$p is refused" "  $v too"
    done
    has "$(as_root env MQTT_HOST_DIR="$p" bash "$STACK/06-rag-stack-docling-qdrant-mosquitto/host-setup.sh")" "$p is refused" "  MQTT_HOST_DIR too"
done
# MODELS_DIR a symlink to another disk: host-setup leaves the target alone and says what to do.
mkdir -p /mnt/t/models; chown root:root /mnt/t/models; chmod 755 /mnt/t/models; ln -sfn /mnt/t/models "$BASE/models-l"
out="$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models-l" bash "$L/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup: MODELS_DIR=<BASE>/models-l -> /mnt/t/models passes" "$out"
yes_ '[ "$(stat -c %U:%a /mnt/t/models)" = root:755 ]' "  leaves the target alone"
has "$out" "chown the target yourself: sudo chown -R $OP:$OP /mnt/t/models" "  says to chown the target by hand"
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models-l" bash "$L/lemonade/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "lemonade pre-deploy: symlinked MODELS_DIR with the wrong target owner -> 1"
has "$out" "$BASE/models-l is a symlink to /mnt/t/models" "  says it is a symlink"
has "$out" "sudo chown -R $OP:$OP /mnt/t/models" "  with the chown hint"
hasnt "$out" "master-deploy.sh host-setup 03-ai-core" "  instead of pointing at host-setup"
chown "$OP:$OP" /mnt/t/models
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models-l" bash "$L/lemonade/pre-deploy.sh")"; rc=$?
rc_is "$rc" 0 "lemonade pre-deploy: symlinked MODELS_DIR with the right target owner -> 0" "$out"
out="$(as_root env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models-l" bash "$L/host-setup.sh")"
hasnt "$out" "chown the target yourself" "  host-setup no longer warns"
rm -f "$BASE/models-l"
PLAT=nvidia
out="$(as_root env INFERENCE_BACKEND=ollama MODELS_DIR="$BASE/m2" bash "$L/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup (nvidia, ollama) -> exit 0"; yes_ '[ ! -e "$BASE/m2" ]' "  nothing created"
out="$(as_op env INFERENCE_BACKEND=ollama bash "$L/lemonade/pre-deploy.sh")"; rc=$?
rc_is "$rc" 0 "lemonade pre-deploy on nvidia/ollama -> 0"
PLAT=amd
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/none" bash "$L/lemonade/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "lemonade pre-deploy: MODELS_DIR missing -> 1"
has "$out" "[MISSING] 03-ai-core/lemonade/MODELS_DIR" "  prints [MISSING]"
has "$out" "host-setup 03-ai-core" "  points at host-setup 03-ai-core"
mkdir -p "$BASE/rootm"
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/rootm" bash "$L/lemonade/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "lemonade pre-deploy: MODELS_DIR owned by root -> 1"
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models" bash "$L/lemonade/pre-deploy.sh")"; rc=$?
rc_is "$rc" 0 "lemonade pre-deploy: MODELS_DIR owned by the operator -> 0" "$out"
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/none" bash "$L/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "03-ai-core/pre-deploy.sh chains to lemonade -> 1"
has "$out" "[MISSING] 03-ai-core/lemonade/MODELS_DIR" "  lemonade's [MISSING] is reported"
out="$(as_op env INFERENCE_BACKEND=bogus MODELS_DIR="$BASE/none" bash "$L/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "03-ai-core/pre-deploy.sh with a bad backend -> 1"
hasnt "$out" "03-ai-core/lemonade/MODELS_DIR" "  stops before lemonade"
: > "$STATE/calls"
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/none" bash "$L/lemonade/deploy.sh" all)"; rc=$?
rc_is "$rc" 1 "lemonade deploy.sh all without MODELS_DIR stops"
hasnt "$(calls)" "docker compose" "  no compose call"
yes_ '[ ! -e "$BASE/none" ]' "  MODELS_DIR not created by the deploy"
out="$(as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/none" bash "$L/lemonade/deploy.sh" down)"; rc=$?
rc_is "$rc" 0 "lemonade deploy.sh down does not check MODELS_DIR"
for f in ollama lemonade; do hasnt "$(as_op bash "$L/$f/deploy.sh")" "sudo" "$f usage has no sudo"; done
PLAT=nvidia

# =====================================================================
N="$STACK/05-automation-n8n"
section "05-automation-n8n: host-setup / pre-deploy"
reset_state
mkbase
NE=(N8N_DIR="$BASE/node/n8n" FILES_DIR="$BASE/node/n8n/files")
out="$(as_op env "${NE[@]}" bash "$N/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy before host-setup -> 1"
has "$out" "[MISSING] 05-automation-n8n/data-dir — $BASE/node/n8n does not exist" "  reports N8N_DIR"
has "$out" "[MISSING] 05-automation-n8n/parent-dir" "  reports the parent dir"
has "$out" "sudo bash $STACK/master-deploy.sh host-setup 05-automation-n8n" "  points at host-setup 05"
out="$(as_op env "${NE[@]}" bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup as the operator stops"
out="$(as_root env "${NE[@]}" bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup -> exit 0" "$out"
yes_ '[ "$(stat -c %u:%g:%a "$BASE/node/n8n")" = 1000:1000:775 ]' "  N8N_DIR 1000:1000 775"
yes_ '[ "$(stat -c %u:%g:%a "$BASE/node/n8n/files")" = 1000:1000:775 ]' "  FILES_DIR 1000:1000 775"
yes_ '[ "$(stat -c %U "$BASE/node")" = "$OP" ]' "  parent owned by the operator"
out="$(as_op env "${NE[@]}" bash "$N/pre-deploy.sh")"
hasnt "$out" "05-automation-n8n/data-dir" "pre-deploy after host-setup: data dirs pass"
hasnt "$out" "05-automation-n8n/parent-dir" "  parent dir passes"
chown root "$BASE/node"
out="$(as_op env "${NE[@]}" bash "$N/pre-deploy.sh")"
has "$out" "[MISSING] 05-automation-n8n/parent-dir" "pre-deploy: parent owned by root -> MISSING"
out="$(as_rootd env "${NE[@]}" bash "$N/pre-deploy.sh")"
hasnt "$out" "parent-dir" "pre-deploy as root directly only checks the parent exists"
out="$(env -i "${TENV[@]}" TIGER_PLATFORM=nvidia SUDO_USER=nosuchuser "${NE[@]}" bash "$N/pre-deploy.sh" 2>&1)"; rc=$?
rc_is "$rc" 2 "pre-deploy with an unknown operator -> 2"
hasnt "$(grep -n 'sudo' "$N/deploy.sh")" "sudo" "05 deploy.sh has no sudo left"
# Data dirs that are symlinks: the owner check follows the link.
chown "$OP" "$BASE/node"
mv "$BASE/node/n8n" "$BASE/n8n-real"; ln -s "$BASE/n8n-real" "$BASE/node/n8n"
out="$(as_op env "${NE[@]}" bash "$N/pre-deploy.sh")"
hasnt "$out" "05-automation-n8n/data-dir" "pre-deploy: N8N_DIR a symlink to a 1000:1000 dir passes"
rm "$BASE/node/n8n"; mv "$BASE/n8n-real" "$BASE/node/n8n"
out="$(as_root env N8N_DIR=/srv/n8n FILES_DIR=/srv/n8n/files bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: N8N_DIR under a top-level dir (parent /srv) stops"
has "$out" "N8N_DIR's parent /srv is refused" "  says why"
yes_ '[ ! -e /srv/n8n ] && [ "$(stat -c %U /srv)" = root ]' "  creates and hands over nothing"
out="$(as_root env N8N_DIR=/var/lib/n8n FILES_DIR=/var/lib/n8n/files bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: N8N_DIR's parent a system dir (/var/lib) stops"
out="$(as_root env N8N_DIR=/srv/aa/.. FILES_DIR=/srv/aa/../files bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: N8N_DIR=/srv/aa/.. (really /srv) stops"
has "$out" "N8N_DIR=/srv/aa/.. is refused" "  checked after normalising"
yes_ '[ ! -e /srv/aa ] && [ ! -e /srv/files ] && [ "$(stat -c %U /srv)" = root ]' "  creates and hands over nothing"
out="$(as_root env N8N_DIR="$BASE/node/n8n" FILES_DIR=/var/spool bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: FILES_DIR=/var/spool stops"
has "$out" "FILES_DIR=/var/spool is refused" "  says why"
yes_ '[ "$(stat -c %u:%a /var/spool)" = 0:755 ]' "  /var/spool untouched"
# A symlinked data dir with the wrong owner: host-setup cannot fix it, say so.
mkdir -p "$WORK/n8n-target"; chown root:root "$WORK/n8n-target"
mv "$BASE/node/n8n" "$BASE/n8n-keep"; ln -s "$WORK/n8n-target" "$BASE/node/n8n"
out="$(as_op env N8N_DIR="$BASE/node/n8n" FILES_DIR="$BASE/n8n-keep/files" bash "$N/pre-deploy.sh")"
has "$out" "host-setup does not follow symlinks; chown the target yourself: sudo chown -R 1000:1000 $WORK/n8n-target" "pre-deploy: symlinked N8N_DIR with the wrong owner -> chown the target"
hasnt "$out" "master-deploy.sh host-setup 05-automation-n8n" "  instead of pointing at host-setup"
rm "$BASE/node/n8n"; mv "$BASE/n8n-keep" "$BASE/node/n8n"
# N8N_DIR a symlink to another disk (/mnt/n8ndata, already 1000:1000): host-setup passes,
# hands the link's own parent to the operator and leaves the target and /mnt alone.
mkdir -p /mnt/n8ndata "$BASE/node2"; chown root:root /mnt "$BASE/node2"; chmod 755 /mnt
# 755, not 775: the mode shows whether host-setup chmod'ed the target.
chown 1000:1000 /mnt/n8ndata; chmod 755 /mnt/n8ndata
ln -sfn /mnt/n8ndata "$BASE/node2/n8n"
NS=(N8N_DIR="$BASE/node2/n8n" FILES_DIR="$BASE/node2/n8n/files")
out="$(as_root env "${NS[@]}" bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup: N8N_DIR=<BASE>/node2/n8n -> /mnt/n8ndata passes" "$out"
yes_ '[ "$(stat -c %u:%g:%a /mnt/n8ndata)" = 1000:1000:755 ]' "  target owner and mode untouched"
yes_ '[ "$(stat -c %U:%a /mnt)" = root:755 ]' "  target's parent /mnt untouched"
yes_ '[ "$(stat -c %U "$BASE/node2")" = "$OP" ]' "  the link's own parent goes to the operator"
out="$(as_op env "${NS[@]}" bash "$N/pre-deploy.sh")"
hasnt "$out" "05-automation-n8n/data-dir" "  pre-deploy: data dirs pass"
hasnt "$out" "05-automation-n8n/parent-dir" "  pre-deploy: parent dir passes (same parent as host-setup)"
chown root:root /mnt/n8ndata
out="$(as_root env "${NS[@]}" bash "$N/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup: symlinked N8N_DIR with the wrong target owner still passes"
has "$out" "chown the target yourself: sudo chown -R 1000:1000 /mnt/n8ndata" "  and warns to chown the target by hand"
yes_ '[ "$(stat -c %u /mnt/n8ndata)" = 0 ]' "  without changing it"
out="$(as_op env "${NS[@]}" bash "$N/pre-deploy.sh")"
has "$out" "sudo chown -R 1000:1000 /mnt/n8ndata" "  pre-deploy reports it with the same hint"
# Target 1000:1000 750 and the operator is not uid 1000: it cannot traverse the target, so
# FILES_DIR (<link>/files) looks missing. Say so, with chmod; host-setup changes no modes.
chown 1000:1000 /mnt/n8ndata; chmod 750 /mnt/n8ndata
yes_ '[ "$(id -u "$OP")" != 1000 ]' "  (the operator is not uid 1000)"
out="$(as_op env "${NS[@]}" bash "$N/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy: operator cannot traverse the symlink target -> 1"
has "$out" "operator $OP cannot traverse /mnt/n8ndata (1000:1000 750)" "  names the directory it cannot traverse"
has "$out" "sudo chmod o+x /mnt/n8ndata" "  with the chmod hint"
hasnt "$out" "$BASE/node2/n8n/files does not exist" "  instead of 'does not exist'"
hasnt "$out" "master-deploy.sh host-setup 05-automation-n8n" "  and without pointing at host-setup"
chmod 755 /mnt/n8ndata
rm -f "$BASE/node2/n8n"
yes_ '[ "$(stat -c %U /var/lib)" = root ]' "  /var/lib untouched"

# =====================================================================
R="$STACK/06-rag-stack-docling-qdrant-mosquitto"
section "06-rag-stack: host-setup / pre-deploy / setup-cron"
reset_state
out="$(as_root bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup without BASE_DIR stops"
mkbase
touch "$STATE/novenv"
mkdir -p "$R/.venv"; touch "$R/device_monitor.log"; chown root:root "$R/.venv" "$R/device_monitor.log"
printf '@reboot cd /x && /x/.venv/bin/python3 monitor_device.py\n1 1 * * * keep\n' > "$STATE/cron/root"
out="$(as_root bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup (nvidia) -> exit 0" "$out"
out="$(as_root env MQTT_HOST_DIR=/var/lib/mosq bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: MQTT_HOST_DIR=/var/lib/mosq stops"
has "$out" "/var/lib/mosq is refused" "  says why"
yes_ '[ ! -e /var/lib/mosq ]' "  nothing created"
# Data dirs that are symlinks to another disk: passes, targets untouched.
mkdir -p /qdrant /mnt/t/dl; chown root:root /qdrant /mnt/t/dl; chmod 755 /qdrant /mnt/t/dl
mv "$BASE/qdrant" "$BASE/qdrant-keep"; mv "$BASE/docling" "$BASE/docling-keep"
ln -s /qdrant "$BASE/qdrant"; ln -s /mnt/t/dl "$BASE/docling"
out="$(as_root bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup: <BASE>/qdrant -> /qdrant and <BASE>/docling -> /mnt/t/dl pass" "$out"
yes_ '[ "$(stat -c %U:%a /qdrant)" = root:755 ] && [ "$(stat -c %U:%a /mnt/t/dl)" = root:755 ]' "  targets untouched"
has "$out" "chown the target yourself: sudo chown -R 1001:1001 /mnt/t/dl" "  warns about the docling target's owner"
hasnt "$out" "/qdrant, owned by" "  no warning for qdrant (owner not checked)"
rm "$BASE/qdrant" "$BASE/docling"; mv "$BASE/qdrant-keep" "$BASE/qdrant"; mv "$BASE/docling-keep" "$BASE/docling"
# MQTT_HOST_DIR a symlink: the operator owns its target, so data/ and log/ below it are neither
# created nor checked (here the operator cannot even traverse it).
mkdir -p /mq; chown 1883:1883 /mq; chmod 700 /mq; ln -sfn /mq "$BASE/mqlink"
out="$(as_root env MQTT_HOST_DIR="$BASE/mqlink" bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup: MQTT_HOST_DIR=<BASE>/mqlink -> /mq passes" "$out"
yes_ '[ -z "$(ls -A /mq)" ] && [ "$(stat -c %u:%g:%a /mq)" = 1883:1883:700 ]' "  creates nothing below the target and leaves it alone"
out="$(as_op env MQTT_HOST_DIR="$BASE/mqlink" bash "$R/pre-deploy.sh")"
has "$out" "PRE-DEPLOY 06-rag-stack:" "06 pre-deploy: symlinked MQTT_HOST_DIR, checks run to the end"
hasnt "$out" "$BASE/mqlink" "  and report nothing about it or data / log below it"
rm -f "$BASE/mqlink"
# Symlink targets on a disk whose mount point the operator cannot traverse (/mnt/disk root 700):
# the targets exist with the right owners, so all three pre-deploys must say chmod, not
# "not a directory".
mkdir -p /mnt/disk/models /mnt/disk/n8n/files /mnt/disk/docling "$BASE/node3"
chown "$OP:$OP" /mnt/disk/models "$BASE/node3"; chown -R 1000:1000 /mnt/disk/n8n; chown 1001:1001 /mnt/disk/docling
chown root:root /mnt/disk; chmod 700 /mnt/disk
ln -sfn /mnt/disk/models "$BASE/models-d"; ln -sfn /mnt/disk/n8n "$BASE/node3/n8n"
mv "$BASE/docling" "$BASE/docling-keep"; ln -s /mnt/disk/docling "$BASE/docling"
out="$(PLAT=amd as_op env INFERENCE_BACKEND=lemonade MODELS_DIR="$BASE/models-d" bash "$L/lemonade/pre-deploy.sh")"
has "$out" "sudo chmod o+x /mnt/disk" "03 pre-deploy: symlink target behind an untraversable mount -> chmod hint"
hasnt "$out" "not a directory" "  not 'not a directory'"
out="$(as_op env N8N_DIR="$BASE/node3/n8n" FILES_DIR="$BASE/node3/n8n/files" bash "$N/pre-deploy.sh")"
has "$out" "sudo chmod o+x /mnt/disk" "05 pre-deploy: symlink target behind an untraversable mount -> chmod hint"
hasnt "$out" "not a directory" "  not 'not a directory'"
out="$(as_op bash "$R/pre-deploy.sh")"
has "$out" "sudo chmod o+x /mnt/disk" "06 pre-deploy: symlink target behind an untraversable mount -> chmod hint"
hasnt "$out" "not a directory" "  not 'not a directory'"
rm "$BASE/docling" "$BASE/models-d" "$BASE/node3/n8n"; mv "$BASE/docling-keep" "$BASE/docling"; chmod 755 /mnt/disk
yes_ '[ "$(stat -c %u:%g "$BASE/docling")" = 1001:1001 ]' "  docling 1001:1001"
yes_ '[ "$(stat -c %U:%G "$BASE/qdrant")" = "$OP:$OP" ]' "  qdrant owned by the operator"
yes_ '[ "$(stat -c %u:%g "$BASE/mosquitto/data")" = 1883:1883 ]' "  mosquitto/data 1883:1883"
yes_ '[ "$(stat -c %u:%g "$BASE/mosquitto/log")" = 1883:1883 ]' "  mosquitto/log 1883:1883"
has "$(calls)" "apt-get install -y python3-venv" "  installs python3-venv when venv is unusable"
hasnt "$(cat "$STATE/cron/root")" "monitor_device.py" "  removes the legacy root monitor line"
has "$(cat "$STATE/cron/root")" "keep" "  keeps the rest of root's crontab"
yes_ '[ "$(stat -c %U "$R/.venv")" = "$OP" ] && [ "$(stat -c %U "$R/device_monitor.log")" = "$OP" ]' "  old .venv and device_monitor.log handed to the operator"
hasnt "$(calls)" "loginctl" "  no linger for 06"
hasnt "$out" "polkit" "  no polkit"
rm -rf "${R:?}/.venv" "${R:?}/device_monitor.log"
PLAT=amd
out="$(as_root env DOCLING_BUILD_DIR="$WORK/bld/docling-serve" bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup (amd) -> exit 0" "$out"
yes_ '[ "$(stat -c %U "$WORK/bld")" = "$OP" ]' "  DOCLING_BUILD_DIR parent owned by the operator"
out="$(as_root env DOCLING_BUILD_DIR=/opt/docling-serve bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup (amd): DOCLING_BUILD_DIR's parent a top-level dir (/opt) stops"
has "$out" "DOCLING_BUILD_DIR=/opt/docling-serve is refused" "  says why"
yes_ '[ "$(stat -c %U /opt)" = root ]' "  /opt untouched"
out="$(as_root env DOCLING_BUILD_DIR="$BASE/docling-serve" bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup (amd): DOCLING_BUILD_DIR directly under BASE_DIR stops (same rule as the migration)"
out="$(as_root bash "$R/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup (amd): default DOCLING_BUILD_DIR passes" "$out"
PLAT=nvidia

reset_state
mkbase
out="$(as_op bash "$R/pre-deploy.sh" bogus)"; rc=$?
rc_is "$rc" 2 "pre-deploy with an unknown scope -> 2"
touch "$STATE/novenv"
out="$(as_op bash "$R/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy (all) before host-setup -> 1"
has "$out" "[MISSING] 06-rag-stack/data-dir — $BASE/docling" "  reports the docling dir"
has "$out" "[MISSING] 06-rag-stack-docling-qdrant-mosquitto/host-setup" "  reports the 06 stamp"
has "$out" "[MISSING] 06-rag-stack/python3-venv" "  reports python3 -m venv"
hasnt "$out" "linger" "  no linger check"
hasnt "$out" "DEVICE_UUID" "  no hardware UUID check"
hasnt "$out" "power" "  no power agent mention"
out="$(as_op bash "$R/pre-deploy.sh" services)"; rc=$?
hasnt "$out" "06-rag-stack-docling-qdrant-mosquitto/host-setup" "pre-deploy services: no host layer"
hasnt "$out" "python3-venv" "  no venv check"
has "$out" "data-dir" "  still checks the data dirs"
as_root bash "$R/host-setup.sh" >/dev/null 2>&1
rm -f "$STATE/novenv"
stamp 06-rag-stack-docling-qdrant-mosquitto 99
out="$(as_op bash "$R/pre-deploy.sh")"
hasnt "$out" "data-dir" "pre-deploy after host-setup: data dirs pass"
hasnt "$out" "host-setup —" "  stamp passes"
has "$out" "systemctl --user restart tiger-monitor" "  MQTT hint restarts tiger-monitor as the operator"
hasnt "$out" "landing" "  MQTT hint names no private component"
mv "$BASE/qdrant" "$BASE/qdrant-real"; ln -s "$BASE/qdrant-real" "$BASE/qdrant"
out="$(as_op bash "$R/pre-deploy.sh")"
hasnt "$out" "data-dir" "pre-deploy: a data dir that is a symlink to the right owner passes"
rm "$BASE/qdrant"; mv "$BASE/qdrant-real" "$BASE/qdrant"
mkdir -p "$WORK/docling-target"; chown root:root "$WORK/docling-target"
mv "$BASE/docling" "$BASE/docling-keep"; ln -s "$WORK/docling-target" "$BASE/docling"
out="$(as_op bash "$R/pre-deploy.sh")"
has "$out" "host-setup does not follow symlinks; chown the target yourself: sudo chown -R 1001:1001 $WORK/docling-target" "pre-deploy: symlinked docling dir with the wrong owner -> chown the target"
rm "$BASE/docling"; mv "$BASE/docling-keep" "$BASE/docling"

# setup-cron
reset_state
mkdir -p "$R/.venv/bin"; cp "$STUB/python3" "$R/.venv/bin/python3"; chmod -R a+rX "$R/.venv"
out="$(as_op bash "$R/resource/_shared/setup-cron.sh")"; rc=$?
rc_is "$rc" 1 "setup-cron without the 06 stamp stops (legacy root jobs may remain)"
stamp 06-rag-stack-docling-qdrant-mosquitto 99
out="$(as_op bash "$R/resource/_shared/setup-cron.sh")"; rc=$?
rc_is "$rc" 0 "setup-cron as the operator -> 0" "$out"
has "$(cat "$STATE/cron/$OP")" "monitor_device.py > $R/device_monitor.log 2>&1 # tigerai:rag-monitor" "  monitor @reboot line in the operator's crontab"
yes_ '[ "$(grep -c "monitor_device.py" "$STATE/cron/$OP")" = 1 ]' "  exactly one line"
yes_ '[ ! -e "$STATE/cron/root" ]' "  root's crontab untouched"
out="$(as_op bash "$R/resource/_shared/setup-cron.sh")"
yes_ '[ "$(grep -c "monitor_device.py" "$STATE/cron/$OP")" = 1 ]' "  re-run keeps one line"
printf '@reboot cd /old && python3 monitor_device.py\n' >> "$STATE/cron/$OP"
out="$(as_op bash "$R/resource/_shared/setup-cron.sh")"
has "$out" "unmarked monitor_device.py lines" "  warns about an unmarked operator line"
has "$out" "@reboot cd /old && python3 monitor_device.py" "  and shows it"
printf '@reboot monitor_device.py\n' > "$STATE/cron/root"
out="$(as_root bash "$R/resource/_shared/setup-cron.sh")"; rc=$?
rc_is "$rc" 1 "setup-cron as root with the legacy root line stops"
hasnt "$(cat "$R/resource/_shared/setup-cron.sh")" "register" "06 setup-cron has no register job"
rm -rf "${R:?}/.venv"
d="$(sed -n '/^usage()/,/^}/p' "$R/deploy.sh")"
hasnt "$d" "sudo" "06 deploy.sh usage has no sudo"; hasnt "$d" "power-agent" "  and no power-agent"

# =====================================================================
B="$STACK/08-backup-recovery"
section "08-backup-recovery: host-setup / pre-deploy / backup owner / vram cron"
reset_state
mkdir -p /etc/cron.d
rm -f /etc/cron.d/tigerai-backup
BR="$WORK/backups"
out="$(as_op env BACKUP_ROOT="$BR" bash "$B/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy before host-setup -> 1"
has "$out" "[MISSING] 08-backup-recovery/BACKUP_ROOT" "  reports BACKUP_ROOT"
has "$out" "[MISSING] 08-backup-recovery/backup-cron" "  reports the backup cron"
has "$out" "[MISSING] 08-backup-recovery/host-setup" "  reports the stamp"
printf '0 5 * * * /bin/bash /old/vram-purge.sh >> /x 2>&1\n1 1 * * * keep\n' > "$STATE/cron/root"
touch "$B/maintenance.log"; chown root:root "$B/maintenance.log"
out="$(as_root env BACKUP_ROOT="$BR" bash "$B/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup -> exit 0" "$out"
yes_ '[ "$(stat -c %U:%a "$BR")" = "$OP:700" ]' "  BACKUP_ROOT owned by the operator, 0700"
C="$(cat /etc/cron.d/tigerai-backup 2>/dev/null)"
has "$C" "TIGER_BACKUP_OWNER=$OP" "  cron.d file hands the backup to the operator"
has "$C" "0 2 * * * root /bin/bash $B/resource/_shared/backup-tigerai.sh >> /var/log/tigerai-backup.log 2>&1" "  daily 02:00 root job runs this checkout's backup-tigerai.sh"
yes_ '[ "$(stat -c %U:%a /etc/cron.d/tigerai-backup)" = root:644 ]' "  cron.d file root 0644"
hasnt "$(cat "$STATE/cron/root")" "vram-purge.sh" "  removes the legacy root vram-purge line"
has "$(cat "$STATE/cron/root")" "keep" "  keeps the rest"
yes_ '[ "$(stat -c %U "$B/maintenance.log")" = "$OP" ]' "  maintenance.log handed to the operator"
stamp 08-backup-recovery 99
out="$(as_op env BACKUP_ROOT="$BR" bash "$B/pre-deploy.sh")"; rc=$?
rc_is "$rc" 0 "pre-deploy after host-setup -> 0" "$out"
mkdir -p "$WORK/locked"; chmod 700 "$WORK/locked"
out="$(as_root env BACKUP_ROOT="$WORK/locked/b" bash "$B/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: operator cannot reach BACKUP_ROOT's parent -> stops"
has "$out" "sudo chmod o+x $WORK/locked" "  suggests chmod o+x on that parent"
has "$out" "re-run the full host-setup" "  and to re-run the full host-setup, not only 08"
out="$(as_op env BACKUP_ROOT="$WORK/locked/b" bash "$B/pre-deploy.sh")"
has "$out" "sudo chmod o+x $WORK/locked" "pre-deploy reports the blocked parent too"
out="$(as_root env BACKUP_ROOT=relative bash "$B/host-setup.sh")"; rc=$?
rc_is "$rc" 1 "host-setup: relative BACKUP_ROOT stops"
home_mode="$(stat -c %a "$OP_HOME")"; export home_mode   # read inside yes_'s eval
for p in / // /home /srv /var/lib /var/lib/tigerai /etc/tigerai /usr/local/b /root/b /opt/../var/log/x "$OP_HOME" "$OP_HOME/" "$BASE" "$BASE/backups" /srv/people /var/backups /var/spool/cron; do
    out="$(as_root env BACKUP_ROOT="$p" bash "$B/host-setup.sh")"; rc=$?
    rc_is "$rc" 1 "host-setup: BACKUP_ROOT=$p stops"
    has "$out" "BACKUP_ROOT=$p is refused" "  says why and what to change"
done
yes_ '[ "$(stat -c %U:%a /var/lib)" = root:755 ] && [ "$(stat -c %U /srv)" = root ]' "  system dirs untouched"
yes_ '[ "$(stat -c %a "$OP_HOME")" = "$home_mode" ]' "  operator home mode untouched"
out="$(as_root bash "$B/host-setup.sh" bogus)"; rc=$?
rc_is "$rc" 1 "host-setup with an argument stops"
has "$out" "Takes no arguments" "  says so"
out="$(as_root bash "$B/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup with the default BACKUP_ROOT (/opt/tigerai/backups) -> 0" "$out"
out="$(as_op bash "$B/pre-deploy.sh")"
hasnt "$out" "08-backup-recovery/BACKUP_ROOT" "pre-deploy with the default BACKUP_ROOT passes"
out="$(as_op env BACKUP_ROOT="$BASE/backups" bash "$B/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy: BACKUP_ROOT inside BASE_DIR -> 1"
has "$out" "[MISSING] 08-backup-recovery/BACKUP_ROOT — $BASE/backups is refused" "  says why"
out="$(as_op env BACKUP_ROOT=/var/lib bash "$B/pre-deploy.sh")"
has "$out" "[MISSING] 08-backup-recovery/BACKUP_ROOT — /var/lib is refused" "pre-deploy: BACKUP_ROOT=/var/lib -> [MISSING]"
yes_ '[ "$(stat -c %U:%a /opt/tigerai/backups)" = "$OP:700" ]' "  default BACKUP_ROOT owned by the operator"
# maintenance.log as a symlink: say so instead of pointing at host-setup again
rm -f "$B/maintenance.log"; printf 'x\n' > "$WORK/rootfile"; chmod 600 "$WORK/rootfile"
ln -s "$WORK/rootfile" "$B/maintenance.log"
out="$(as_op env BACKUP_ROOT="$BR" bash "$B/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy: maintenance.log a symlink the operator cannot write -> 1"
has "$out" "is a symlink (to $WORK/rootfile)" "  says it is a symlink"
has "$out" "rm $B/maintenance.log" "  and how to fix it"
yes_ '[ "$(stat -c %U "$WORK/rootfile")" = root ]' "  host-setup never followed it" 
as_root env BACKUP_ROOT="$BR" bash "$B/host-setup.sh" >/dev/null 2>&1
yes_ '[ "$(stat -c %U "$WORK/rootfile")" = root ]' "  re-running host-setup does not chown the target"
rm -f "$B/maintenance.log"
# backup-tigerai.sh hands the result to the operator
mkdir -p "$WORK/data/x"; echo hi > "$WORK/data/x/f"
out="$(as_op env BACKUP_ROOT="$BR" DATA_DIRS="$WORK/data/x" bash "$B/resource/_shared/backup-tigerai.sh")"; rc=$?
rc_is "$rc" 1 "backup as the operator stops"
yes_ '[ -z "$(ls -A "$BR")" ]' "  and leaves no empty date directory"
out="$(as_rootd env BACKUP_ROOT="$BR" DATA_DIRS="$WORK/data/x" TIGER_BACKUP_OWNER="$OP" bash "$B/resource/_shared/backup-tigerai.sh")"
d="$(find "$BR" -mindepth 1 -maxdepth 1 -type d | sort | head -n 1)"
yes_ '[ -n "$d" ] && [ "$(stat -c %U "$d")" = "$OP" ]' "backup from cron (TIGER_BACKUP_OWNER) hands the date dir to the operator" "$out"
yes_ '[ -z "$(find "$d" ! -user "$OP")" ]' "  and everything inside it"
rm -rf "${BR:?}"/*
out="$(as_rootd env BACKUP_ROOT="$BR" DATA_DIRS="$WORK/data/x" TIGER_BACKUP_OWNER=nosuchuser bash "$B/resource/_shared/backup-tigerai.sh")"; rc=$?
rc_is "$rc" 1 "backup with an unknown TIGER_BACKUP_OWNER stops"
# tar exit codes, aborts and the owner handover. A tar wrapper fails on the data_x archive.
TS="$WORK/tarstub"; mkdir -p "$TS"
cat > "$TS/tar" <<'EOF'
#!/bin/bash
/usr/bin/tar "$@" || exit
case "$*" in *data_x.tar.gz*) [ -f "${TEST_STATE:?}/tar_rc" ] && exit "$(cat "$TEST_STATE/tar_rc")" ;; esac
exit 0
EOF
printf '#!/bin/bash\n[ -e "${TEST_STATE:?}/chownfail" ] && exit 1\nexec /usr/bin/chown "$@"\n' > "$TS/chown"
chmod 755 "$TS" "$TS"/*
mkdir -p "$WORK/data/y"; echo hi > "$WORK/data/y/f"
bk() { as_rootd env PATH="$TS:$STUB:/usr/sbin:/usr/bin:/sbin:/bin" BACKUP_ROOT="$BR" DATA_DIRS="$WORK/data/x $WORK/data/y" TIGER_BACKUP_OWNER="$OP" "$@" bash "$B/resource/_shared/backup-tigerai.sh"; }
lastd() { find "$BR" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1; }
touch "$STATE/pg_up"
# The nightly job refuses a dangerous BACKUP_ROOT before creating anything.
for p in "$BASE/nightly" /var/backups "$OP_HOME"; do
    out="$(bk BACKUP_ROOT="$p")"; rc=$?
    rc_is "$rc" 1 "backup: BACKUP_ROOT=$p stops"
    has "$out" "BACKUP_ROOT=$p is refused" "  says why"
done
yes_ '[ ! -e "$BASE/nightly" ] && [ -z "$(find /var/backups "$OP_HOME" -maxdepth 1 -name "20[0-9]*_*")" ]' "  and creates nothing"
out="$(bk BACKUP_ROOT=/opt/tigerai/backups)"
hasnt "$out" "is refused" "backup: the default BACKUP_ROOT passes"
yes_ '[ -n "$(find /opt/tigerai/backups -mindepth 1 -maxdepth 1 -name "20*_*")" ]' "  and writes a dated backup"
# Retention only deletes first-level YYYYMMDD_HHMMSS directories, never BACKUP_ROOT itself.
rm -rf "${BR:?}"/*
mkdir -p "$BR/20000101_000000" "$BR/keepme" "$BR/2000010_000000" "$BR/x/20000101_000000"
touch -d '30 days ago' "$BR/20000101_000000" "$BR/keepme" "$BR/2000010_000000" "$BR/x" "$BR/x/20000101_000000" "$BR"
out="$(bk)"
yes_ '[ ! -e "$BR/20000101_000000" ]' "retention deletes an old dated backup" "$out"
yes_ '[ -d "$BR/keepme" ] && [ -d "$BR/2000010_000000" ] && [ -d "$BR/x/20000101_000000" ]' "  keeps other names and anything deeper"
yes_ '[ -d "$BR" ]' "  keeps BACKUP_ROOT itself"
# Hard failures keep the old backups.
rm -rf "${BR:?}"/*
mkdir -p "$BR/20000101_000000"; touch -d '30 days ago' "$BR/20000101_000000"
echo 2 > "$STATE/tar_rc"
out="$(bk)"; rc=$?
rc_is "$rc" 1 "backup: tar exit 2 -> exit 1"
yes_ '[ -d "$BR/20000101_000000" ]' "  keeps the old backup (retention skipped)"
has "$out" "skipped retention because" "  says retention was skipped"
rm -f "$STATE/tar_rc"
touch "$STATE/pg_fail"
out="$(bk)"
yes_ '[ -d "$BR/20000101_000000" ]' "backup: DB dump failure keeps the old backup" "$out"
has "$out" "skipped retention because" "  says retention was skipped"
rm -f "$STATE/pg_fail" "$STATE/pg_up"
out="$(bk)"
yes_ '[ -d "$BR/20000101_000000" ]' "backup: postgres not running keeps the old backup" "$out"
touch "$STATE/pg_up"
out="$(bk DATA_DIRS="$WORK/data/x $WORK/data/missing")"
yes_ '[ -d "$BR/20000101_000000" ]' "backup: a missing DATA_DIRS entry keeps the old backup" "$out"
has "$out" "skipped retention because $WORK/data/missing" "  says which directory"
# A directory symlink inside a data dir that points outside it is not packed: warn, only.
mkdir -p "$WORK/extdir/sub" "$WORK/data/x/inner"; echo e > "$WORK/extdir/f"
ln -sfn "$WORK/extdir" "$WORK/data/x/ext"; ln -sfn "$WORK/data/x/inner" "$WORK/data/x/in-link"; ln -sfn "$WORK/extdir/f" "$WORK/data/x/flink"
out_c="$(bk DATA_DIRS="$WORK/data/x $WORK/extdir")"
out_l="$(bk)"; rc_l=$?
rm -f "$WORK/data/x/ext" "$WORK/data/x/in-link" "$WORK/data/x/flink"
out_n="$(bk)"; rc_n=$?
has "$out_l" "$WORK/data/x/ext -> $WORK/extdir is not backed up; add $WORK/extdir to DATA_DIRS" "backup: warns about a directory symlink pointing outside the data dir"
hasnt "$out_l" "in-link ->" "  not about a symlink that stays inside it"
hasnt "$out_l" "flink ->" "  nor about a file symlink"
hasnt "$out_c" "is not backed up" "  nor when the target is listed in DATA_DIRS too"
hasnt "$out_n" "is not backed up" "  the default layout (no outside symlinks) warns about nothing"
# BASE_DIR itself a symlink (BASE_DIR -> /data): its contents are still scanned.
mkdir -p "$WORK/realbase" /qdrant2; ln -sfn /qdrant2 "$WORK/realbase/qdrant"; ln -sfn "$WORK/realbase" "$WORK/baselink"
out="$(bk DATA_DIRS="$WORK/baselink")"
has "$out" "$WORK/baselink/qdrant -> /qdrant2 is not backed up" "backup: DATA_DIRS entry that is a symlink is scanned too"
rm -f "$WORK/baselink" "$WORK/realbase/qdrant"
rc_is "$rc_l" "$rc_n" "  the exit code is the same as without the symlink"
res_l="$(printf '%s\n' "$out_l" | grep "Result:")"; res_n="$(printf '%s\n' "$out_n" | grep "Result:")"
rc_is "$res_l" "$res_n" "  and so is the Result line"
# Signals: the Result line names the signal, and the exit code stays 143 / 130.
printf '#!/bin/bash\ntouch "${TEST_STATE:?}/tar_started"; sleep 3\n/usr/bin/tar "$@"\n' > "$TS/tar-slow"; chmod 755 "$TS/tar-slow"
for sig in TERM INT; do
    rm -rf "${BR:?}"/*; rm -f "$STATE/tar_started"; cp "$TS/tar" "$TS/tar-fast"; cp "$TS/tar-slow" "$TS/tar"
    perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; exec @ARGV' env -i "${TENV[@]}" PATH="$TS:$STUB:/usr/sbin:/usr/bin:/sbin:/bin" HOME=/root \
        BACKUP_ROOT="$BR" DATA_DIRS="$WORK/data/x" TIGER_BACKUP_OWNER="$OP" bash "$B/resource/_shared/backup-tigerai.sh" >"$WORK/sig.out" 2>&1 &
    pid=$!
    for _ in $(seq 50); do [ -e "$STATE/tar_started" ] && break; sleep 0.1; done
    kill -s "$sig" "$pid"; wait "$pid"; rc=$?
    cp "$TS/tar-fast" "$TS/tar"
    want=143; [ "$sig" = INT ] && want=130
    rc_is "$rc" "$want" "backup interrupted by SIG$sig -> exit $want" "$(cat "$WORK/sig.out")"
    has "$(cat "$WORK/sig.out")" "Result: FAILED" "  prints Result: FAILED"
    hasnt "$(cat "$WORK/sig.out")" "(exit 0)" "  not with exit 0"
    has "$(cat "$WORK/sig.out")" "SIG$sig" "  names the signal"
    d="$(lastd)"; yes_ '[ -n "$d" ] && [ -z "$(find "$d" ! -user "$OP")" ]' "  hands the backup to the operator"
done
rm -rf "${BR:?}"/*
mkdir -p "$BR/20000101_000000"; touch -d '30 days ago' "$BR/20000101_000000"
echo 1 > "$STATE/tar_rc"
out="$(bk)"; rc=$?; d="$(lastd)"
rc_is "$rc" 1 "backup: tar exit 1 (file changed as we read it) -> INCOMPLETE, exit 1" "$out"
has "$out" "changed while $WORK/data/x was being read" "  warns about the changed files"
has "$out" "Result: INCOMPLETE" "  prints the Result line"
yes_ '[ -f "$d/data_x.tar.gz" ] && grep -q "^data_x.tar.gz=" "$d/data-paths.manifest"' "  keeps and records that archive"
yes_ '[ -f "$d/data_y.tar.gz" ]' "  goes on with the next directory"
yes_ '[ ! -e "$BR/20000101_000000" ]' "  still applies retention (same as a complete run)"
yes_ '[ -z "$(find "$d" ! -user "$OP")" ]' "  hands the backup to the operator"
rm -rf "${BR:?}"/*
echo 2 > "$STATE/tar_rc"
out="$(bk)"; rc=$?; d="$(lastd)"
rc_is "$rc" 1 "backup: tar exit 2 -> INCOMPLETE, exit 1" "$out"
has "$out" "tar failed for $WORK/data/x (exit 2)" "  says tar failed"
yes_ '[ ! -e "$d/data_x.tar.gz" ] && ! grep -q "^data_x.tar.gz=" "$d/data-paths.manifest"' "  removes and does not record the partial archive"
yes_ '[ -f "$d/data_y.tar.gz" ]' "  goes on with the next directory"
has "$out" "Result: INCOMPLETE" "  prints the Result line"
yes_ '[ -z "$(find "$d" ! -user "$OP")" ]' "  hands the backup to the operator"
rm -f "$STATE/tar_rc"; rm -rf "${BR:?}"/*
out="$(bk RETENTION_DAYS=notanumber)"; rc=$?; d="$(lastd)"
yes_ '[ "$rc" -ne 0 ]' "backup aborting midway (find fails) -> non-zero" "rc=$rc $out"
has "$out" "Result: FAILED" "  the EXIT trap still prints a Result line"
yes_ '[ -n "$d" ] && [ -z "$(find "$d" ! -user "$OP")" ]' "  and hands what was written to the operator"
rm -rf "${BR:?}"/*
touch "$STATE/chownfail"
out="$(bk)"; rc=$?
rm -f "$STATE/chownfail" "$STATE/pg_up"
rc_is "$rc" 1 "backup: handing over to the operator fails -> exit 1" "$out"
has "$out" "Cannot hand" "  says so"
has "$out" "Result: INCOMPLETE" "  and marks the backup INCOMPLETE"
rm -rf "${BR:?}"/*
# vram-purge cron in the operator's crontab
reset_state
P="$B/resource/nvidia/vram-purge.sh"
out="$(as_op bash "$B/resource/_shared/setup-cron.sh" "$P" ollama)"; rc=$?
rc_is "$rc" 1 "vram cron as the operator without the 08 stamp stops"
stamp 08-backup-recovery 99
out="$(as_op bash "$B/resource/_shared/setup-cron.sh" "$P" ollama)"; rc=$?
rc_is "$rc" 0 "vram cron as the operator -> 0" "$out"
has "$(cat "$STATE/cron/$OP")" "0 5 * * * /bin/bash $P ollama >> $B/maintenance.log 2>&1 # tigerai:vram-purge" "  marked line in the operator's crontab"
yes_ '[ ! -e "$STATE/cron/root" ]' "  root's crontab untouched"
printf '0 5 * * * /bin/bash /old/vram-purge.sh\n' > "$STATE/cron/root"
out="$(as_root bash "$B/resource/_shared/setup-cron.sh" "$P" ollama)"; rc=$?
rc_is "$rc" 1 "vram cron under sudo with the legacy root line stops"
printf '1 1 * * * /bin/bash /x/vram-purge.sh manual\n' >> "$STATE/cron/$OP"
out="$(as_op bash "$B/resource/_shared/setup-cron.sh" "$P" ollama)"
has "$out" "unmarked vram-purge" "  warns about an unmarked operator line"
rm -f "$B/maintenance.log"
# A path with whitespace or % cannot be written in a cron line.
for sp in "$WORK/sp ace" "$WORK/pct%dir"; do
    rm -rf "$sp"; mkdir -p "$sp"; cp -a "$STACK" "$sp/stack"; chown -R "$OP:$OP" "$sp"; chmod -R a+rX "$sp"
    mkdir -p "$sp/stack/06-rag-stack-docling-qdrant-mosquitto/.venv/bin"; cp "$STUB/python3" "$sp/stack/06-rag-stack-docling-qdrant-mosquitto/.venv/bin/python3"
    stamp 06-rag-stack-docling-qdrant-mosquitto 99
    out="$(as_op bash "$sp/stack/08-backup-recovery/resource/_shared/setup-cron.sh" "$sp/stack/08-backup-recovery/resource/nvidia/vram-purge.sh" ollama)"; rc=$?
    rc_is "$rc" 1 "08 setup-cron under '$sp' stops"; has "$out" "whitespace or %" "  says why"
    out="$(as_op bash "$sp/stack/06-rag-stack-docling-qdrant-mosquitto/resource/_shared/setup-cron.sh")"; rc=$?
    rc_is "$rc" 1 "06 setup-cron under '$sp' stops"; has "$out" "whitespace or %" "  says why"
    hasnt "$(cat "$STATE/cron/$OP" 2>/dev/null)" "$sp" "  nothing written to the crontab"
    rm -rf "$sp"
done

# =====================================================================
G="$STACK/09-monitoring-alerting"
section "09-monitoring-alerting: host-setup / pre-deploy / systemd --user unit"
reset_state
LEG=/etc/systemd/system/tiger-monitor.service
mkdir -p /etc/systemd/system; printf '[Unit]\n' > "$LEG"
out="$(as_op bash "$G/pre-deploy.sh")"; rc=$?
rc_is "$rc" 1 "pre-deploy before host-setup -> 1"
has "$out" "[MISSING] 09-monitoring-alerting/linger" "  reports linger"
has "$out" "[MISSING] 09-monitoring-alerting/legacy-unit" "  reports the legacy root unit"
out="$(runuser -u "$OP" -- env -i "${TENV[@]}" PATH="$STUB:/usr/bin:/bin" HOME="$OP_HOME" bash "$G/pre-deploy.sh" 2>&1)"
has "$out" "[MISSING] 09-monitoring-alerting/mosquitto-clients" "  reports a missing mosquitto_pub"
out="$(as_op env INFERENCE_BACKEND=ollama bash "$G/deploy.sh")"; rc=$?
rc_is "$rc" 1 "deploy with the legacy root unit still there stops"
out="$(as_root bash "$G/host-setup.sh" bogus)"; rc=$?
rc_is "$rc" 1 "host-setup with an argument stops"
has "$out" "Takes no arguments" "  says so"
out="$(as_root bash "$G/host-setup.sh")"; rc=$?
rc_is "$rc" 0 "host-setup -> exit 0" "$out"
has "$(calls)" "root systemctl disable --now tiger-monitor.service" "  disables the legacy root unit"
yes_ '[ ! -e "$LEG" ]' "  legacy unit file removed"
has "$(calls)" "loginctl enable-linger $OP" "  enables linger for the operator"
hasnt "$(calls)" "apt-get" "  no apt when mosquitto_pub exists"
out="$(env -i "${TENV[@]}" PATH="$STUB:/usr/bin:/bin" SUDO_USER="$OP" TIGER_PLATFORM=nvidia bash "$G/host-setup.sh" 2>&1)"
has "$(calls)" "apt-get install -y mosquitto-clients" "host-setup without mosquitto_pub installs mosquitto-clients"
out="$(as_op bash "$G/pre-deploy.sh")"; rc=$?
rc_is "$rc" 0 "pre-deploy after host-setup -> 0" "$out"
out="$(as_op env INFERENCE_BACKEND=ollama bash "$G/deploy.sh")"; rc=$?
rc_is "$rc" 0 "deploy as the operator -> 0" "$out"
U="$OP_HOME/.config/systemd/user/tiger-monitor.service"
yes_ '[ -f "$U" ] && [ "$(stat -c %U "$U")" = "$OP" ]' "  unit in ~/.config/systemd/user, owned by the operator"
has "$(cat "$U" 2>/dev/null)" "WantedBy=default.target" "  WantedBy=default.target"
hasnt "$(cat "$U" 2>/dev/null)" "User=root" "  no User=root"
hasnt "$(cat "$U" 2>/dev/null)" "After=" "  no After= on system units"
has "$(cat "$U" 2>/dev/null)" "Environment=TIGER_MONITOR_BACKEND=ollama" "  carries the backend"
has "$(calls)" "$OP systemctl --user restart tiger-monitor.service" "  restarted with systemctl --user"
hasnt "$(calls)" "root systemctl --user" "  never as root"
out="$(as_op bash "$G/deploy.sh" down)"; rc=$?
rc_is "$rc" 0 "deploy down -> 0"
yes_ '[ ! -e "$U" ]' "  unit removed"
rm -rf "${OP_HOME:?}/.config"

# =====================================================================
section "03-ai-core/lemonade compose: allowed_origins and HF cache"
Y="$SRC_STACK/03-ai-core/lemonade/docker-compose.base.yaml"
rc_is "$(grep -c 'TIGER_LEMONADE_ALLOWED_ORIGINS: ${LEMONADE_ALLOWED_ORIGINS:-}' "$Y")" 3 "three services pass LEMONADE_ALLOWED_ORIGINS"
rc_is "$(grep -c 'HF_HOME: /var/cache/lemonade/huggingface' "$Y")" 3 "three services set HF_HOME in the cache volume"
rc_is "$(grep -c '"allowed_origins": "$$TIGER_LEMONADE_ALLOWED_ORIGINS",' "$Y")" 3 "three config.json heredocs write allowed_origins"
rc_is "$(grep -c 'case "$$TIGER_LEMONADE_ALLOWED_ORIGINS" in' "$Y")" 3 "three start scripts validate the value"
has "$(cat "$SRC_STACK/.env.amd.example")" "LEMONADE_ALLOWED_ORIGINS=" ".env.amd.example documents LEMONADE_ALLOWED_ORIGINS"
hasnt "$(cat "$SRC_STACK/.env.nvidia.example" "$SRC_STACK/.env.arm64.example")" "LEMONADE_ALLOWED_ORIGINS" "  nvidia / arm64 do not"
# Run the first service's validation block under /bin/sh with compose's $$ unescaped.
VB="$(awk '/case "\$\$TIGER_LEMONADE_ALLOWED_ORIGINS" in/{p=1} p{print} p&&/esac/{exit}' "$Y" | sed 's/\$\$/$/g')"
chk() { TIGER_LEMONADE_ALLOWED_ORIGINS="$1" sh -c "$VB" >/dev/null 2>&1; }
chk 'http://10.0.0.5:8800,http://10.0.0.5:8801'; rc_is "$?" 0 "origins list accepted"
chk ''; rc_is "$?" 0 "empty value accepted"
chk 'http://a"b'; rc_is "$?" 1 "double quote rejected"
chk 'http://a\b'; rc_is "$?" 1 "backslash rejected"
chk "$(printf 'http://a\tb')"; rc_is "$?" 1 "control character rejected"

# =====================================================================
section "migrations/rootless-migrate.sh"
MG="${WORK}/mg"
cp -a "$SRC_STACK" "$MG"; find "$MG" -name .env -delete
chown -R "$OP:$OP" "$MG"; chmod 755 "$MG"
MIG="$MG/migrations/rootless-migrate.sh"
reset_state
mkbase
printf 'BASE_DIR=%s\n' "$BASE" > "$MG/.env"; chown "$OP:$OP" "$MG/.env"
mkdir -p "$MG/06-rag-stack-docling-qdrant-mosquitto/.venv"; touch "$MG/tiger-tuning.env"
chown root:root "$MG/06-rag-stack-docling-qdrant-mosquitto/.venv" "$MG/tiger-tuning.env"
printf 'BACKUP_ROOT=%s\n' "$WORK/mbk" > "$MG/08-backup-recovery/.env"; chown "$OP:$OP" "$MG/08-backup-recovery/.env"
mkdir -p "$WORK/mbk/20250101_000000"; chown -R root:root "$WORK/mbk"
printf '@reboot monitor_device.py\n' > "$STATE/cron/root"
out="$(as_op bash "$MIG")"; rc=$?
rc_is "$rc" 2 "as the operator -> 2"
out="$(as_rootd bash "$MIG")"; rc=$?
rc_is "$rc" 2 "as root logged in directly -> 2"
out="$(as_root bash "$MIG" --bogus)"; rc=$?
rc_is "$rc" 2 "unknown argument -> 2"
out="$(as_root bash "$MIG" --apply extra)"; rc=$?
rc_is "$rc" 2 "--apply with an extra argument -> 2"
snap() { find "$MG" "$BASE" "$WORK/mbk" "$STATE/cron" -printf '%p %U:%G %m %C@ %s\n' | sort; }
before="$(snap)"
out="$(as_root bash "$MIG")"; rc=$?
rc_is "$rc" 1 "dry-run with work to do -> 1" "$out"
after="$(snap)"
yes_ '[ "$before" = "$after" ]' "  dry-run: whole test tree identical before/after (owner, mode, ctime, size)" "$(diff <(echo "$before") <(echo "$after") | head -n 10)"
has "$out" "CHOWN" "  lists CHOWN items"
has "$out" "HOST" "  lists the legacy root cron line as HOST"
yes_ '[ "$(stat -c %U "$MG/tiger-tuning.env")" = root ]' "  dry-run changes nothing"
yes_ '[ "$(stat -c %U "$WORK/mbk/20250101_000000")" = root ]' "  dry-run leaves backups alone"
hasnt "$out" "98" "  no private-module items"
hasnt "$out" "proxy-tokens" "  no secret-file step"
out="$(as_root bash "$MIG" --apply)"; rc=$?
rc_is "$rc" 1 "--apply before host-setup -> 1 (stamps / HOST pending)" "$out"
has "$out" "CHOWNED" "  reports CHOWNED"
yes_ '[ "$(stat -c %U "$MG/tiger-tuning.env")" = "$OP" ]' "  tiger-tuning.env handed to the operator"
yes_ '[ "$(stat -c %U "$MG/06-rag-stack-docling-qdrant-mosquitto/.venv")" = "$OP" ]' "  06 .venv handed to the operator"
yes_ '[ "$(stat -c %U "$WORK/mbk/20250101_000000")" = "$OP" ]' "  existing backups handed to the operator"
: > "$STATE/cron/root"
for f in "$MG"/[0-9]*/host-setup.sh "$MG/00-system-setup-gpu-driver-and-docker/deploy.sh"; do
    [ -f "$f" ] || continue
    stamp "$(basename "$(dirname "$f")")" 99
done
out="$(as_root bash "$MIG" --apply)"; rc=$?
rc_is "$rc" 0 "re-run with nothing left -> 0" "$out"
mkdir -p "$BASE/backups"; chown root:root "$BASE/backups"
printf 'BACKUP_ROOT=%s\n' "$BASE/backups" > "$MG/08-backup-recovery/.env"
out="$(as_root bash "$MIG" --apply)"; rc=$?
rc_is "$rc" 1 "BACKUP_ROOT inside BASE_DIR -> 1"
has "$out" "CONFLICT" "  marked CONFLICT"
yes_ '[ "$(stat -c %U "$BASE/backups")" = root ]' "  and left untouched"
printf 'BACKUP_ROOT=/var/lib\n' > "$MG/08-backup-recovery/.env"
out="$(as_root bash "$MIG" --apply)"; rc=$?
rc_is "$rc" 1 "BACKUP_ROOT=/var/lib -> 1"
has "$out" "BACKUP_ROOT=/var/lib" "  reported"; has "$out" "system directory /var/lib" "  as a system directory"
yes_ '[ "$(stat -c %U /var/lib)" = root ] && [ -z "$(find /var/lib -maxdepth 1 -user "$OP")" ]' "  /var/lib untouched"
printf 'BACKUP_ROOT=%s\n' "$WORK/mbk" > "$MG/08-backup-recovery/.env"
mkdir -p /opt/docling-serve; chown root:root /opt /opt/docling-serve
printf 'DOCLING_BUILD_DIR=/opt/docling-serve\n' > "$MG/06-rag-stack-docling-qdrant-mosquitto/.env"
out="$(PLAT=amd as_root bash "$MIG" --apply)"; rc=$?
rc_is "$rc" 1 "DOCLING_BUILD_DIR=/opt/docling-serve -> 1"
has "$out" "its parent /opt: it is a top-level directory" "  its parent /opt is CONFLICT"
yes_ '[ "$(stat -c %U /opt)" = root ]' "  /opt untouched"
printf 'DOCLING_BUILD_DIR=%s\n' "$BASE/docling-serve" > "$MG/06-rag-stack-docling-qdrant-mosquitto/.env"
out="$(PLAT=amd as_root bash "$MIG")"; rc=$?
rc_is "$rc" 1 "DOCLING_BUILD_DIR directly under BASE_DIR -> 1 (same rule as 06 host-setup)"
has "$out" "DOCLING_BUILD_DIR=$BASE/docling-serve" "  reported as CONFLICT"
for pl in nvidia arm64; do
    out="$(PLAT=$pl as_root bash "$MIG")"; rc=$?
    rc_is "$rc" 0 "$pl: DOCLING_BUILD_DIR is not checked (06 host-setup does not either)" "$out"
    has "$out" "DOCLING_BUILD_DIR: only AMD builds Docling locally" "  prints a SKIP line"
done
rm -f "$MG/06-rag-stack-docling-qdrant-mosquitto/.env"; rm -rf /opt/docling-serve
printf 'BACKUP_ROOT=/srv/people\n' > "$MG/08-backup-recovery/.env"
out="$(as_root bash "$MIG")"; rc=$?
rc_is "$rc" 1 "BACKUP_ROOT a parent of another account's home -> 1"
has "$out" "BACKUP_ROOT=/srv/people" "  reported as CONFLICT"
printf 'BACKUP_ROOT=%s\n' "$WORK/mbk" > "$MG/08-backup-recovery/.env"
mkdir -p "$WORK/locked2/b"; chown root:root "$WORK/locked2"; chmod 700 "$WORK/locked2"
printf 'BACKUP_ROOT=%s\n' "$WORK/locked2/b" > "$MG/08-backup-recovery/.env"
out="$(as_root bash "$MIG")"; rc=$?
rc_is "$rc" 1 "BACKUP_ROOT under a dir the operator cannot traverse -> 1"
has "$out" "cannot traverse $WORK/locked2" "  lists that dir"
has "$out" "sudo chmod o+x $WORK/locked2" "  with the chmod hint"
yes_ '[ "$(stat -c %a "$WORK/locked2")" = 700 ]' "  and does not change it"
printf 'BACKUP_ROOT=%s\n' "$WORK/mbk" > "$MG/08-backup-recovery/.env"
out="$(as_root bash "$MIG")"; rc=$?
rc_is "$rc" 0 "back to a clean state -> 0" "$out"
touch "$STATE/cronfail"
out="$(as_root bash "$MIG")"; rc=$?
rm -f "$STATE/cronfail"
rc_is "$rc" 2 "root crontab unreadable (not 'no crontab') -> 2"
has "$out" "Cannot read root's crontab" "  says so"
NC="$WORK/nocron"; rm -rf "$NC"; cp -a "$STUB" "$NC"; rm -f "$NC/crontab"
out="$(as_root env PATH="$NC:/usr/sbin:/usr/bin:/sbin:/bin" bash "$MIG")"; rc=$?
rc_is "$rc" 0 "no crontab command on the host -> not an error" "$out"
has "$out" "no crontab command — no old root cron jobs to check" "  prints a SKIP line"
cp "$MG/.env" "$WORK/env.bak"
printf 'this is not a setting\n' >> "$MG/.env"
out="$(as_root bash "$MIG")"; rc=$?
cp "$WORK/env.bak" "$MG/.env"
rc_is "$rc" 2 ".env that does not source cleanly -> 2"
has "$out" "does not source cleanly" "  says which file"

# =====================================================================
section "docs"
hasnt "$(cat "$REPO_DIR"/skills/*.md)" "00-system-setup-rocm-docker" "skills name no old ROCm Phase 00 directory"
hasnt "$(cat "$REPO_DIR"/skills/*.md)" "00-system-setup-nvidia-docker" "skills name no old NVIDIA Phase 00 directory"
has "$(cat "$REPO_DIR/skills/01-deployment-state-machine.md")" "master-deploy.sh host-setup 00-system-setup-gpu-driver-and-docker" "skills/01 uses host-setup for Phase 00"
RN="$(cat "$REPO_DIR/docs/v6.0.0/RELEASE-NOTE.md")"
has "$RN" "master-deploy.sh clean\` 不會移除" "release note: clean does not remove the backup cron"
has "$RN" "BASE_DIR=/var/lib/tigerai" "release note: BASE_DIR under a system directory"
has "$RN" "BASE_DIR=/opt/tigerai" "release note: BASE_DIR=/opt/tigerai and the default BACKUP_ROOT"
has "$RN" "restore\` 看不到" "release note: old backups must be moved by hand"
has "$RN" "host-setup 不跟 symlink" "release note: symlinked data directories"
has "$RN" "symlink 的目標不會被備份" "release note: symlink targets are not backed up"
has "$RN" "DATA_DIRS='/home/wrt/TigerAI /qdrant /mnt/n8ndata'" "  with a DATA_DIRS example"
has "$RN" "basename 不可重複" "  and the basename rule"
has "$RN" "只就擁有者而言" "release note: same as the old chown -R only for the owner"
has "$RN" "sudo chmod o+x" "  and how to open a target the operator cannot traverse"
has "$RN" "<BASE_DIR>/node -> /nodedisk" "release note: a symlink in a middle component stops host-setup"
has "$RN" "只適用於最後一段" "  the top-level exemption applies to the last component only"
has "$RN" "sudo sh -c 'mv \"<舊 BACKUP_ROOT>\"/2* \"<新 BACKUP_ROOT>\"/'" "release note: move command expands the glob as root"
has "$RN" "先重跑 \`sudo bash master-deploy.sh host-setup 08-backup-recovery\`" "  after re-running host-setup 08 first"
yes_ '[ -z "$(grep -B1 "^   \*\*先處理上層目錄。\*\*" "$REPO_DIR/docs/v6.0.0/RELEASE-NOTE.md" | head -n 1)" ]' "release note: blank line before the paragraph after the list"

section "deployments/tiger-deploy.sh"
TD="$WORK/td"
mkdir -p "$TD"; cp "$REPO_DIR/deployments/tiger-deploy.sh" "$TD/"; ln -s "$MS" "$TD/compose-stack"
reset_state
mkbase
out="$(as_op bash "$TD/tiger-deploy.sh" host-setup)"; rc=$?
rc_is "$rc" 1 "host-setup as the operator is refused by master"
out="$(as_op bash "$TD/tiger-deploy.sh")"; rc=$?
rc_is "$rc" 1 "no stamp: init stops"
hasnt "$(steps)" "00-pre-flight-advisor" "  advisor not run before host-setup"
stamp 00-system-setup-gpu-driver-and-docker 2
out="$(as_op bash "$TD/tiger-deploy.sh")"; rc=$?
rc_is "$rc" 0 "with the stamp -> 0" "$out"
has "$(steps)" "STEP 00-pre-flight-advisor" "  runs the advisor through master init"
has "$out" "bash $TD/compose-stack/master-deploy.sh all" "  next step is all as the operator"
hasnt "$out" "sudo -E" "  no sudo -E"
touch "$STATE/driver_ready"
out="$(as_root bash "$TD/tiger-deploy.sh" host-setup)"; rc=$?
rc_is "$rc" 0 "sudo tiger-deploy.sh host-setup -> master host-setup" "$out"
rm -f "$STATE/driver_ready"
out="$(as_root bash "$TD/tiger-deploy.sh" host-setup)"; rc=$?
rc_is "$rc" 10 "  passes exit 10 through"
out="$(as_op bash "$TD/tiger-deploy.sh" bogus)"; rc=$?
rc_is "$rc" 1 "unknown argument -> usage, exit 1"
# A fresh x86 host has no nvidia-smi / rocm-smi yet: host-setup must not fall back to arm64.
reset_state
NOGPU="$WORK/nogpu"; mkdir -p "$NOGPU"; printf '#!/bin/bash\necho x86_64\n' > "$NOGPU/uname"; chmod 755 "$NOGPU" "$NOGPU/uname"
out="$(env -i TEST_STATE="$STATE" HOME=/root SUDO_USER="$OP" PATH="$NOGPU:/usr/sbin:/usr/bin:/sbin:/bin" bash "$TD/tiger-deploy.sh" host-setup 2>&1)"; rc=$?
rc_is "$rc" 1 "host-setup with an undetectable platform -> 1"
has "$out" "sudo TIGER_PLATFORM={amd|nvidia|arm64} bash" "  asks for TIGER_PLATFORM"
hasnt "$(steps)" "INSTALL" "  installs nothing"

echo
echo "Result: ${PASS} passed, ${FAILED} failed"
[ "$FAILED" -eq 0 ]
