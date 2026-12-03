#!/usr/bin/env bash
# =====================================================================
# TigerAI System Foundation Installer (GPU driver + Docker)
# Path: deployments/compose-stack/00-system-setup-gpu-driver-and-docker/deploy.sh
#
# ⚠️ 本模組是整個 stack 唯一會「改變 host 系統狀態」的模組：裝 GPU 驅動、裝
#    Docker、寫 /etc/sysctl.conf、寫 systemd unit、改 gdm3 設定，跑完通常要
#    reboot。
# Called only by master-deploy.sh's `host-setup` (its first step) and `system`.
# Exit-code contract: 0 = the driver was already ready and the (idempotent) install
# steps finished; 10 = the driver was just installed, reboot and re-run; anything else = failure.
#
# 檔案佈局（見 lib/common.sh 的 tiger_res）：
#   resource/<platform>/install.sh
#       每個平台一支**完整且獨立**的安裝腳本，沒有共用主體。這與 07 / 09 的
#       「_shared 主體 + 平台薄包裝」刻意不同 —— 三份舊 deploy.sh 排除註解後
#       amd↔nvidia 差 343 行、amd↔arm64 差 342 行，amd 走 amdgpu-install /
#       DKMS 版本決策 / udev / rocm-gpu-performance.service，nvidia 走 PPA
#       driver / container-toolkit / nvidia-persistenced，兩者沒有可共用的主體。
#       硬抽共用只會做出一個滿是 if 的殼。
#
#   ⚠️ 這裡沒有 resource/_shared/ —— 也就沒有 install.sh 可以被靜默 fallback 到。
#      某平台的 install.sh 一旦消失，tiger_res 會直接 ERROR + exit 1，
#      不會出現「什麼都沒裝卻回 0」的假成功。
#
# This deploy.sh does four things: resolve the platform script, require root,
# decide whether the driver was ready, and hand over control.
# 任何「要裝什麼」的知識都不放在這裡。
# =====================================================================

# host-setup stamp version (lib/host-setup.sh reads this line with sed): bump it when the
# root steps change and existing hosts must re-run them.
# shellcheck disable=SC2034  # read by lib/host-setup.sh
HOST_SETUP_VERSION=2

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC2034  # 由 lib/common.sh 的 LOG/WARN/ERROR 讀取
TIGER_LOG_PREFIX="TigerAI Foundation"
# lib 提供：set -Eeo pipefail + ERR trap、LOG/WARN/ERROR、env 三層載入、
#           TIGER_PLATFORM 驗證、tiger_res
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

# 路徑一律走 tiger_res（不自己拼字串）：找不到就由 tiger_res 報錯並 exit 1。
INSTALL_SCRIPT="$(tiger_res install.sh)"

# 三份平台腳本內部都用 `sudo` 逐條執行，三者也都各有自己的 root 檢查。
# 這裡先擋一次，錯誤訊息才會指向 master-deploy.sh 的用法而不是半途某條 sudo。
[ "$(id -u)" -ne 0 ] && ERROR "Please run with sudo (or via: sudo bash master-deploy.sh system)."

LOG "Platform=${TIGER_PLATFORM} → $(basename "$(dirname "$INSTALL_SCRIPT")")/$(basename "$INSTALL_SCRIPT")"

# The only "is the GPU driver ready" decision (master only looks at exit code 10).
driver_ready() {
    nvidia-smi >/dev/null 2>&1 || rocm-smi >/dev/null 2>&1
}

was_ready=1
driver_ready || was_ready=0

# Collect the exit code with || so lib's ERR trap does not print an extra FAILED line
# over the install script's own error message.
# Extra arguments are passed through; none of the three install.sh parse any, so the
# `all` that run_step passes in is ignored on purpose.
rc=0
bash "$INSTALL_SCRIPT" "$@" || rc=$?
[ "$rc" -eq 0 ] || exit "$rc"

# Changing 10 means changing TIGER_RC_REBOOT in master-deploy.sh too.
[ "$was_ready" -eq 1 ] || exit 10
