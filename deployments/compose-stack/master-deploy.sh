#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose-Stack Master Deployer （amd / nvidia / arm64 共用）
# Path: deployments/compose-stack/master-deploy.sh
# Version: v2.0.0 (unified)
#
# 取代原本三份 deployments/{amd,nvidia,arm64}-compose-stack/master-deploy.sh。
# 平台差異一律走 TIGER_PLATFORM，compose 檔差異走
#   docker-compose.base.yaml + docker-compose.<platform>.yaml。
#
# Usage:
#   sudo bash master-deploy.sh host-setup [<module> [args...]]   administrator; root steps
#   bash master-deploy.sh init && bash master-deploy.sh all      operator (docker group)
#   (or called by deployments/tiger-deploy.sh, which detects the hardware and exports TIGER_PLATFORM)
#   Updating an existing host to a new release: bash update.sh [vX.Y.Z] (see its header)
# =====================================================================

# --- 0) 平台判定（必須在 source lib 之前，lib 會驗證這個變數）---------------
# 順序：呼叫端已 export > 自動偵測。判不出來就直接停，不要猜。
detect_platform() {
    local arch; arch=$(uname -m)
    if [[ "$arch" == "aarch64" || "$arch" == "arm64" ]]; then
        echo arm64
    elif command -v nvidia-smi >/dev/null 2>&1; then
        echo nvidia
    elif command -v rocm-smi >/dev/null 2>&1 || command -v amd-smi >/dev/null 2>&1 || [ -e /dev/kfd ]; then
        echo amd
    fi
}

if [ -z "${TIGER_PLATFORM:-}" ]; then
    TIGER_PLATFORM=$(detect_platform)
fi
if [ -z "${TIGER_PLATFORM:-}" ]; then
    echo "[Master ERROR] Cannot determine TIGER_PLATFORM (uname -m=$(uname -m); no nvidia-smi / rocm-smi / /dev/kfd)." >&2
    # ${*:+ $*}: expands to nothing without arguments, so the command has no trailing space
    echo "               Set it explicitly: TIGER_PLATFORM={amd|nvidia|arm64} bash $0${*:+ $*} (host-setup / system / backup / restore need sudo)" >&2
    exit 1
fi
export TIGER_PLATFORM

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # 由 lib/common.sh 的 LOG/WARN/ERROR 讀取
TIGER_LOG_PREFIX="Master"
# lib 會設定 set -Eeo pipefail / ERR trap / LOG / WARN / ERROR / tiger_compose
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/host-setup.sh
source "${SCRIPT_DIR}/lib/host-setup.sh"

cd "$SCRIPT_DIR" || exit 1

# --- 1) Permissions ----------------------------------------------------------
# host-setup / system / backup / restore need root (backup-tigerai.sh and restore-tigerai.sh
# refuse to run without it); every other action runs as the operator and only needs a working docker.
require_root() {
    [ "$(id -u)" -eq 0 ] || ERROR "'$1' needs root: sudo bash $0 $1"
}

require_docker() {
    command -v docker >/dev/null 2>&1 \
        || ERROR "docker not found — this host has not run host-setup yet. Ask an administrator to run: sudo bash $0 host-setup"
    docker info >/dev/null 2>&1 && return 0
    ERROR "$(id -un) cannot use docker (docker info failed). After being added to the docker group, log out and in again (or newgrp docker); if the daemon is not running: sudo systemctl start docker."
}

case "${1:-}" in
    host-setup|system|backup|restore) require_root "$1" ;;
    pre-deploy|all|restart|app|status|check|clean) require_docker ;;
esac
# Run under sudo, the deploy still works, but whatever is not handed to the operator
# (for example the Docling build) is left owned by root.
case "${1:-}" in
    all|app|restart)
        if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
            WARN "'$1' does not need root; run it as the operator without sudo (bash $0 $1), or files it creates stay owned by root."
        fi
        ;;
esac

# --- 2) 部署順序 -------------------------------------------------------------
# 三平台共用同一份清單，這裡刻意不做任何平台篩選。
#
# 「這個模組在這個平台上要不要做事」由**模組自己**判斷 —— 每支 deploy.sh 都
# source lib/common.sh，那裡保證 TIGER_PLATFORM 已設定且合法（未設 / 不合法會
# 直接 ERROR 退出），所以模組拿得到平台資訊。不適用的模組印訊息後 exit 0。
#
# ⚠️ 不要在這裡加回 `[ "$TIGER_PLATFORM" = "..." ] && DEPLOY_STEPS+=(...)`。
#    那會讓「哪個平台有哪個模組」同時存在於兩個地方，而修改模組的人不會想到
#    要回來改這裡（07 的佈局註解就這樣過期過三次）。
#
# ⚠️ run_step 的呼叫沒有 `|| true`，配上 set -Eeo pipefail：模組回非 0 會中斷
#    整條 all。所以「平台不適用」必須 exit 0，只有「真的失敗」才回非 0。
#
# Phase 00 needs root and is not listed: host-setup / system call it through
# TIGER_HOST_SETUP_00 (lib/host-setup.sh).
DEPLOY_STEPS=(
    "01-infra-webssh-portainer"
    "02-database-postgres-pgadmin"
    # Entries are the directory holding deploy.sh; "03-ai-core" alone has none and would only WARN and skip.
    # Each backend decides from INFERENCE_BACKEND; exactly one deploys, so the order does not matter.
    "03-ai-core/ollama"
    "03-ai-core/lemonade"
    "04-ai-interface-openwebui"
    "05-automation-n8n"
    "06-rag-stack-docling-qdrant-mosquitto"
    "07-validation-stack"
    "08-backup-recovery"
    "09-monitoring-alerting"
    "10-observability-grafana"
)

# `check` 動作委派給 07-validation-stack/deploy.sh check，不在這裡自己解析路徑。
# 「跑健康檢查」只留這一條實作路徑，避免日後改了一邊忘了另一邊。
#
# ⚠️ 這裡刻意不複述 07 內部的檔案佈局 —— 那是該模組自己的事，寫在這裡只會在對方
#    重組檔案時變成假話（這段先前就因此改過三次）。要知道佈局請看
#    07-validation-stack/deploy.sh 的檔頭。
VALIDATION_MODULE_DIR="$SCRIPT_DIR/07-validation-stack"

usage() {
    echo "Usage: sudo bash $0 {host-setup [<module>] | system | backup | restore}"
    echo "       bash $0 {init | pre-deploy | all | restart | app | status | check | clean}"
    echo ""
    echo "  host-setup [<module>]: [root] Host steps. No module: Phase 00 first"
    echo "           (exit 10 = driver installed, reboot and re-run), then every <module>/host-setup.sh."
    echo "           With a module: only that module's host-setup.sh. Writes ${TIGER_HOST_SETUP_STAMP_DIR}/<module>"
    echo "  system : [root] Phase 00 only (GPU driver + Docker); same exit 10 contract as host-setup"
    echo "  init   : [Mandatory] Hardware assessment (00-pre-flight-advisor). Needs Phase 00's"
    echo "           host-setup stamp: on a new machine run host-setup first"
    echo "  pre-deploy: Run every module's pre-deploy.sh only (checks only; deploys nothing; reports all missing secrets at once)"
    echo "  all    : Full deployment (Phase 01 → 10, then the cron jobs); no longer runs Phase 00"
    echo "           (all/app/restart run pre-deploy first and deploy nothing if any item is missing)"
    echo "  restart: Re-run every migrated module with its 'restart' action"
    echo "  app    : App layer deployment (Phase 01 → 10, no cron jobs)"
    echo "  status : Check all container status"
    echo "  check  : Execute system-wide health check (delegates to 07-validation-stack)"
    echo "  backup : [root] Execute system-wide data backup"
    echo "  restore: [root] Execute system-wide data restore"
    echo "           restore [-y] <backup_date_folder> {all | db | data}"
    echo "           (no arguments lists the available backups and exits non-zero)"
    echo "  clean  : Stop and remove all Compose managed containers"
    echo ""
    echo "  Platform: $TIGER_PLATFORM (override with TIGER_PLATFORM=...)"
    echo "  Update to a new release: bash $(dirname "$0")/update.sh [vX.Y.Z]  (resume | --rollback)"
}

# --- 3) 資料根目錄 -----------------------------------------------------------
# Under sudo the operator is SUDO_USER; as a plain account it is yourself.
REAL_USER="${SUDO_USER:-${USER:-wrt}}"
BASE_DIR="${BASE_DIR:-/home/wrt/TigerAI}"
# Created and chown'ed by host-setup; the deploy only checks the owner in pre-deploy.

# --- 4) 硬體調校參數 ---------------------------------------------------------
# tiger-tuning.env 已由 lib/common.sh 的 tiger_load_env 匯入（若存在）。
# 這裡只處理「檔案不存在」時的保守預設。
if [ -f "${SCRIPT_DIR}/tiger-tuning.env" ]; then
    LOG "Optimization profile detected (tiger-tuning.env), parameters injected."
else
    WARN "No tiger-tuning.env — falling back to [CONSERVATIVE] defaults"
    export TIGER_OPTIMIZATION_PROFILE="CONSERVATIVE"
    TIGER_CPU_THREADS=$(( $(nproc) / 2 ))
    [ "$TIGER_CPU_THREADS" -lt 1 ] && TIGER_CPU_THREADS=1
    export TIGER_CPU_THREADS
    export TIGER_N8N_WORKERS=2
    # 這四個值與 00-pre-flight-advisor/deploy.sh 的 CONSERVATIVE profile 對齊
    # （THREADS=CPU/2、N8N_WORKERS=2、OWUI_UVICORN_WORKERS=2、LOG_MAX_SIZE=10m）。
    # TIGER_OWUI_UVICORN_WORKERS 原本漏在這裡：04 的
    # ${TIGER_OWUI_UVICORN_WORKERS:-${OWUI_UVICORN_WORKERS:-2}} 剛好也落到 2，
    # 所以目前沒有症狀 —— 但一旦 advisor 的 CONSERVATIVE 改了值，這個不對稱就會
    # 變成「有 tiger-tuning.env 跟沒有時 OWUI 行為不同」的真 bug。
    export TIGER_OWUI_UVICORN_WORKERS=2
    export TIGER_LOG_MAX_SIZE="10m"
fi

# --- 5) run_step -------------------------------------------------------------
# 用法：run_step <folder> [action] [額外參數...]
#
# 遷移期間：只跑已經搬進 compose-stack/ 的模組；還沒搬的印「尚未遷移，略過」
# 而不是報錯（報錯會讓 `all` 整個中斷），也不是靜默跳過（那會讓人以為跑完了）。
#
# 第三個以後的參數會原樣透傳給模組的 deploy.sh（`restore <date> <target>` 需要）。
# 絕大多數呼叫端只給 folder + action，$3 起是空的，展開後等於沒有多帶參數 ——
# 所以 all / restart / clean / system / app / init 的行為完全不變。
run_step() {
    local folder=$1
    local action=${2:-all}
    # ⚠️ 空陣列的 "${arr[@]}" 在 bash ≤4.3 + set -u 下會炸（macOS 內建 3.2 即是）。
    #    本檔沒有 set -u，用 +$ 形式只是不讓這支腳本挑 bash 版本。
    local -a extra=("${@:3}")

    if [ ! -d "$folder" ]; then
        WARN "模組 $folder 尚未遷移到 deployments/compose-stack/，略過"
        return 0
    fi

    LOG ">>> Processing module: $folder (platform=$TIGER_PLATFORM, action=$action)"
    if [ -f "$folder/deploy.sh" ]; then
        ( cd "$folder" && bash ./deploy.sh "$action" ${extra[@]+"${extra[@]}"} )
    elif [ -f "$folder/docker-compose.base.yaml" ]; then
        WARN "$folder has no deploy.sh — falling back to tiger_compose"
        # 這條 fallback 只把 action 對應成 compose 指令，接不住額外參數。
        # 靜默丟掉會讓 `restore <date>` 之類的呼叫看起來成功卻沒帶到參數，所以出聲。
        # 用 if 而不是 `[ … ] && WARN …`：後者在條件不成立時整句回 1，而 set -e
        # 只有在它是函式／分支的**最後一句**時才會把那個 1 當成 run_step 的回傳值
        # 並中止呼叫端；夾在中間則無害。
        # 改用 if 是為了不依賴這個位置關係 —— 日後有人在後面插入程式碼、讓它變成
        # 最後一句時，不會突然多出一條路徑會中止整個部署。
        if [ "${#extra[@]}" -gt 0 ]; then
            WARN "  ↳ $folder 沒有 deploy.sh，額外參數被忽略：${extra[*]}"
        fi
        (
            # shellcheck disable=SC2034  # tiger_compose 於呼叫時讀取
            TIGER_MODULE_DIR="$SCRIPT_DIR/$folder"
            # `down` 一律帶 --remove-orphans（各模組 deploy.sh 的 down/restart 同此）。
            # 升級把某個 service 從 compose 檔移掉之後，該 service 的舊容器就成了
            # orphan，不帶旗標的 down 不會動它，會一直留著佔 RAM。爆炸半徑只限本
            # 模組：project name 由 tiger_compose 的 --project-directory 綁在模組目錄，
            # --remove-orphans 只清同 project 且帶 compose label 的容器。
            case "$action" in
                restart) tiger_compose restart ;;
                down)    tiger_compose down --remove-orphans ;;
                *)       tiger_compose up -d ;;
            esac
        )
    else
        WARN "$folder has neither deploy.sh nor docker-compose.base.yaml, skipping."
    fi
}

# --- 5.5) pre-deploy ---------------------------------------------------------
# Exit codes of each module's pre-deploy.sh: 0 all set / 1 something missing /
# anything else = the check itself could not run. Every module is checked before
# reporting, and if anything is missing no module is deployed at all.
#
# BASE_DIR must be REAL_USER:<same-named group> (as host_setup_base_dir sets it); missing
# or wrong prints [MISSING] and returns 1; an unknown account is an ERROR.
check_base_dir() {
    local uid gid have
    # Logged in as root directly the operator is unknown: only check that it exists.
    if [ "$REAL_USER" = root ]; then
        [ ! -d "$BASE_DIR" ] || return 0
        printf '[MISSING] master/BASE_DIR — %s does not exist\n' "$BASE_DIR"
        printf '    log in as the operator, then: sudo bash %s host-setup\n' "${SCRIPT_DIR}/master-deploy.sh"
        return 1
    fi
    uid="$(id -u "$REAL_USER" 2>/dev/null)" && gid="$(getent group "$REAL_USER" | cut -d: -f3)" && [ -n "$gid" ] \
        || ERROR "Cannot find the account ${REAL_USER} or its same-named group — cannot check the owner of ${BASE_DIR}."
    if [ ! -d "$BASE_DIR" ]; then
        have="does not exist"
    else
        have="$(stat -c '%u:%g' "$BASE_DIR")" || ERROR "stat ${BASE_DIR} failed."
        [ "$have" != "${uid}:${gid}" ] || return 0
        have="is owned by ${have}, should be ${uid}:${gid} (${REAL_USER})"
    fi
    printf '[MISSING] master/BASE_DIR — %s %s\n' "$BASE_DIR" "$have"
    printf '    sudo bash %s host-setup\n' "${SCRIPT_DIR}/master-deploy.sh"
    return 1
}

run_predeploy_all() {
    local f mod rc bad=0
    LOG "pre-deploy checks"
    check_base_dir || bad=$((bad + 1))
    # all no longer runs Phase 00, so a host that never ran host-setup is stopped here.
    rc=0; tiger_host_setup_check "$SCRIPT_DIR" "$TIGER_HOST_SETUP_00" || rc=$?
    case "$rc" in
        0) ;;
        1) bad=$((bad + 1)) ;;
        *) ERROR "Cannot check the ${TIGER_HOST_SETUP_00} host-setup stamp (exit ${rc}) — aborting; nothing was deployed." ;;
    esac
    # The glob expands in directory-name order. Keep it that way: a future module
    # that depends on an earlier one's output relies on this order.
    for f in "$SCRIPT_DIR"/*/pre-deploy.sh; do
        [ -f "$f" ] || continue
        mod="$(basename "$(dirname "$f")")"
        rc=0
        bash "$f" || rc=$?
        case "$rc" in
            0) ;;
            1) bad=$((bad + 1)) ;;
            *) ERROR "${mod}/pre-deploy.sh could not complete its check (exit ${rc}) — cannot tell whether anything is missing. Aborting; nothing was deployed." ;;
        esac
    done
    if [ "$bad" -gt 0 ]; then
        RULE
        echo -e "${RED}[Master FATAL]${NC} ${bad} module(s) have missing items — nothing was deployed. Fix every [MISSING] item above, then confirm with:" >&2
        echo "    bash $0 pre-deploy" >&2
        RULE
        exit 1
    fi
    LOG "pre-deploy checks all passed."
}

# --- 5.6) host-setup ---------------------------------------------------------
# Phase 00's exit-code contract (the driver-ready decision lives only in 00);
# change this number together with 00's deploy.sh.
TIGER_RC_REBOOT=10

# 0 = Phase 00 finished and the driver was already ready (stamp written);
# 10 = driver just installed, reboot needed (no stamp written).
run_host_setup_00() {
    local ver rc=0
    ver="$(tiger_host_setup_version "$(tiger_host_setup_src "$SCRIPT_DIR" "$TIGER_HOST_SETUP_00")")" \
        || ERROR "Cannot read HOST_SETUP_VERSION of ${TIGER_HOST_SETUP_00} — the checkout is incomplete."
    run_step "$TIGER_HOST_SETUP_00" || rc=$?
    [ "$rc" -ne "$TIGER_RC_REBOOT" ] || return "$TIGER_RC_REBOOT"
    [ "$rc" -eq 0 ] || exit "$rc"
    tiger_host_setup_stamp_write "$TIGER_HOST_SETUP_00" "$ver" \
        || ERROR "Cannot write ${TIGER_HOST_SETUP_STAMP_DIR}/${TIGER_HOST_SETUP_00}"
}

run_host_setup_module() {
    local mod="$1" ver; shift
    ver="$(tiger_host_setup_version "$(tiger_host_setup_src "$SCRIPT_DIR" "$mod")")" \
        || ERROR "Cannot read HOST_SETUP_VERSION of ${mod}/host-setup.sh (it needs one line HOST_SETUP_VERSION=<positive integer>)."
    LOG ">>> host-setup: ${mod}"
    ( cd "$mod" && bash ./host-setup.sh "$@" )
    tiger_host_setup_stamp_write "$mod" "$ver" || ERROR "Cannot write ${TIGER_HOST_SETUP_STAMP_DIR}/${mod}"
}

# Done with or without a module: module host-setups mkdir -p as root, and a missing
# BASE_DIR would otherwise be created owned by root.
host_setup_base_dir() {
    local op="$TIGER_HOST_SETUP_OPERATOR"
    mkdir -p "$BASE_DIR" || ERROR "Cannot create ${BASE_DIR}."
    chown "$op":"$op" "$BASE_DIR" || ERROR "Cannot hand ${BASE_DIR} to ${op} (a same-named group must exist)."
}

# The only place that prints the reboot steps (shared by host-setup and system).
# $1 = the action to re-run after the reboot.
reboot_required() {
    WARN "──────────────────────────────────────────────"
    WARN " Driver installed. A reboot is REQUIRED."
    WARN "   1) sudo reboot"
    WARN "   2) sudo bash $0 $1"
    WARN "   3) as the operator: bash $0 init && bash $0 all"
    WARN "──────────────────────────────────────────────"
    exit "$TIGER_RC_REBOOT"
}

host_setup() {
    # A trailing slash from tab completion (08-backup-recovery/) names the same module.
    local mod="${1%/}" f rc=0 why
    TIGER_HOST_SETUP_OPERATOR="$(tiger_host_setup_operator)" \
        || ERROR "Cannot tell the operator account (SUDO_USER is empty or root) — log in as the operator and use sudo; do not log in as root directly."
    export TIGER_HOST_SETUP_OPERATOR
    host_setup_base_dir
    if [ -z "$mod" ] || [ "$mod" = "$TIGER_HOST_SETUP_00" ]; then
        run_host_setup_00 || rc=$?
        [ "$rc" -ne "$TIGER_RC_REBOOT" ] || reboot_required "host-setup${mod:+ $mod}"
        if [ -z "$mod" ]; then
            for f in "$SCRIPT_DIR"/[0-9]*/host-setup.sh; do
                [ -f "$f" ] || continue
                run_host_setup_module "$(basename "$(dirname "$f")")"
            done
            # A reminder only: installs nothing and never fails host-setup.
            if why="$(tiger_sshd_missing)"; then
                case "$why" in
                    # Loopback only: reinstalling does not help, ListenAddress has to change. The text matches tiger_sshd_missing's output.
                    "sshd listens on loopback only"*)
                        WARN "${why} — nobody can log in remotely when something breaks. Set ListenAddress in /etc/ssh/sshd_config (or sshd_config.d/*.conf) to an external address or delete it, then apply:"
                        WARN "  started by ssh.socket (default on Ubuntu 22.10+): sudo systemctl daemon-reload && sudo systemctl restart ssh.socket"
                        WARN "  otherwise: sudo systemctl restart ssh" ;;
                    *)
                        WARN "${why} — remote maintenance and WebSSH both need sshd. Install and enable it:"
                        WARN "  sudo apt install -y openssh-server && sudo systemctl enable --now ssh" ;;
                esac
            fi
        fi
    else
        _tiger_host_setup_mod_ok "$mod" && [ -f "$SCRIPT_DIR/$mod/host-setup.sh" ] \
            || ERROR "Module ${mod} has no host-setup.sh (a module is a directory name under compose-stack/)."
        shift
        run_host_setup_module "$mod" "$@"
    fi
    LOG "host-setup completed."
}

# --- 6) Actions --------------------------------------------------------------
case "${1:-}" in
    init)
        # Run as root it would leave a tiger-tuning.env the operator cannot change.
        [ "$(id -u)" -ne 0 ] || ERROR "init does not need root; run it as the operator: bash $0 init (drivers / Docker: sudo bash $0 host-setup)"
        # Phase 00 writes its stamp only when the driver is ready: without it the advisor
        # would print GPU Type: Unknown, so stop first.
        rc=0; tiger_host_setup_check "$SCRIPT_DIR" "$TIGER_HOST_SETUP_00" || rc=$?
        case "$rc" in
            0) ;;
            1) ERROR "Drivers / Docker are not installed yet, or not rebooted after installing — ask an administrator to run sudo bash $0 host-setup (exit 10: reboot and re-run it), then run init." ;;
            *) ERROR "Cannot check the ${TIGER_HOST_SETUP_00} host-setup stamp (exit ${rc})." ;;
        esac
        LOG "GPU driver active — running hardware advisor..."
        run_step "00-pre-flight-advisor"
        ;;
    pre-deploy)
        run_predeploy_all
        ;;
    host-setup)
        host_setup "${@:2}"
        ;;
    all)
        # Transition notice: the old all ran Phase 00; after the upgrade that step is host-setup only.
        WARN "all no longer installs the GPU driver / Docker (Phase 00) — an administrator runs that: sudo bash $0 host-setup"
        run_predeploy_all
        for step in "${DEPLOY_STEPS[@]}"; do
            run_step "$step"
        done
        LOG "Full deployment mission completed"

        # Maintenance Cron（每日 5:00 VRAM purge）
        # ⚠️ 這裡刻意走 run_step 委派給 08 的 deploy.sh，不要改回
        #    `[ -f "./08-.../<某支腳本>" ]` 這種「用檔案存在與否當 guard」的寫法：
        #    模組一旦重組檔案佈局，那個 [ -f ] 就會永遠是 false —— 而 if 沒中就是
        #    「安靜跳過」，不會有任何錯誤訊息，結果是 VRAM purge cron 默默沒被安裝。
        #    模組內部的檔案佈局由模組自己解析，master 不該知道，也就不會過期。
        LOG "Setting up maintenance cron job (Daily 5:00 AM VRAM Purge)..."
        run_step "08-backup-recovery" cron

        # MQTT Device Monitor Cron
        # ⚠️ 這裡刻意走 run_step 委派給 06 的 deploy.sh，不要改回
        #    `[ -f "./06-.../<某支腳本>" ]` 這種「用檔案存在與否當 guard」的寫法：
        #    模組一旦重組檔案佈局，那個 [ -f ] 就會永遠是 false —— 而 if 沒中就是
        #    「安靜跳過」，不會有任何錯誤訊息，結果是 MQTT cron 默默沒被安裝。
        #    這個坑實際發生過。
        #    模組內部的檔案佈局由模組自己解析，master 不該知道，也就不會過期。
        LOG "Setting up MQTT Device Monitor cron jobs (@reboot)..."
        run_step "06-rag-stack-docling-qdrant-mosquitto" cron
        ;;
    restart)
        run_predeploy_all
        for step in "${DEPLOY_STEPS[@]}"; do
            run_step "$step" restart
        done
        LOG "Stack restart mission completed"
        ;;
    system)
        rc=0; run_host_setup_00 || rc=$?
        [ "$rc" -ne "$TIGER_RC_REBOOT" ] || reboot_required system
        LOG "System initialization completed"
        ;;
    app)
        run_predeploy_all
        for step in "${DEPLOY_STEPS[@]}"; do
            run_step "$step"
        done
        LOG "App layer deployment commands sent"
        ;;
    status)
        LOG "--- [System-wide container status check] ---"
        docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
        ;;
    check)
        [ -f "$VALIDATION_MODULE_DIR/deploy.sh" ] || \
            ERROR "Validation module not found: $VALIDATION_MODULE_DIR/deploy.sh"
        # 用 exec 取代目前行程，讓健康檢查的 PASS/FAIL 退出碼原封傳回呼叫端
        # （若改成一般呼叫，set -e 的 ERR trap 會先印一行 FAILED 再退出，噪音蓋掉結果）。
        # 這一層保證自己不攔截退出碼；被委派的一端是否同樣透明，由該模組自己負責。
        cd "$VALIDATION_MODULE_DIR"
        exec bash ./deploy.sh check
        ;;
    backup|restore)
        # 委派給 08-backup-recovery/deploy.sh 的同名 action。理由同上面的 cron：
        # 用 `[ -f "./08-.../<某支腳本>" ]` 當 guard 會在模組重組佈局後永遠 false，
        # 把「找不到就報錯」變成「永遠找不到」。路徑解析交給模組自己。
        #
        # `$1` 是動作本身（backup / restore），`${@:2}` 是要交給模組的參數，例如
        #     sudo bash master-deploy.sh restore 20260202_120000 all
        #     sudo bash master-deploy.sh restore -y 20260202_120000 db
        # 由 run_step 透傳到 08 的 deploy.sh，再由該模組決定交給誰。
        # 08 目前的 backup action 不吃參數（多給的會被忽略），restore 則需要；
        # 兩個動作都轉發只是讓語意一致。
        #
        # run_step 對「模組目錄不存在」是 WARN + return 0（遷移期語意）。備份／還原
        # 不能 fail-open，所以這裡先自己擋一次並以非 0 退出，維持搬移前的行為。
        [ -d "./08-backup-recovery" ] || \
            ERROR "Backup/Recovery module not found: ./08-backup-recovery"
        run_step "08-backup-recovery" "$1" "${@:2}"
        ;;
    clean)
        WARN "Stopping and removing application containers..."
        # 反向（99 → 01）關閉，讓相依服務先停
        for (( i=${#DEPLOY_STEPS[@]}-1; i>=0; i-- )); do
            step=${DEPLOY_STEPS[$i]}
            [ -d "$step" ] || continue
            if [ -f "$step/deploy.sh" ]; then
                ( cd "$step" && bash ./deploy.sh down ) || true
            elif [ -f "$step/docker-compose.base.yaml" ]; then
                (
                    # shellcheck disable=SC2034  # tiger_compose 於呼叫時讀取
                    TIGER_MODULE_DIR="$SCRIPT_DIR/$step"
                    tiger_compose down --remove-orphans
                ) || true
            fi
        done
        LOG "Cleanup completed"
        ;;
    *)
        # Unknown actions (and no action) always exit non-zero — fail-closed: a caller
        # that mistypes an action must not see success. deployments/tiger-deploy.sh only
        # forwards host-setup (exec, so this exit code is its exit code) and runs init itself.
        #
        # `case "${1:-}"` 讓「無參數」也落到這一支：目前沒有 help/-h 這種
        # 「明示求助」的動作，所以所有走到 usage() 的路徑都是「你沒給我有效動作」，
        # 屬使用錯誤，回 1 才一致。日後若要加 help，請另開一支並回 0。
        usage
        exit 1
        ;;
esac
