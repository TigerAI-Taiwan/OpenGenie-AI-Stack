#!/usr/bin/env bash
# =====================================================================
# TigerAI Unified Deployment Entry Point
# Path: deployments/tiger-deploy.sh
#
# Detects the hardware, exports TIGER_PLATFORM, and hands off to the
# single compose-stack. Before the stack merge this picked one of three
# sibling directories; now it picks a platform for one directory.
#
# Two entry points:
#   sudo bash tiger-deploy.sh host-setup [<module>]   administrator: driver / Docker and every
#                                                     module's root steps; exit 10 is passed through
#   bash tiger-deploy.sh                              operator (docker group): hardware advisor (init),
#                                                     then prints the next step (master-deploy.sh all)
# This file does not judge the driver state; that decision lives only in Phase 00.
# =====================================================================
set -Eeo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
STACK_DIR="${SCRIPT_DIR}/compose-stack"

echo -e "${BLUE}=====================================================================${NC}"
echo -e "${CYAN}   TigerAI Stack Intelligent Deployment System${NC}"
echo -e "${BLUE}=====================================================================${NC}"
echo ""

# Respect an explicit override; otherwise detect. The detection order is
# unchanged from the pre-merge script: architecture first, then GPU tooling.
if [ -n "${TIGER_PLATFORM:-}" ]; then
    echo -e "${YELLOW}TIGER_PLATFORM is preset: ${TIGER_PLATFORM}${NC}"
else
    ARCH="$(uname -m)"
    if [[ "$ARCH" == "aarch64" || "$ARCH" == "arm64" ]]; then
        TIGER_PLATFORM="arm64"
    elif command -v nvidia-smi >/dev/null 2>&1; then
        TIGER_PLATFORM="nvidia"
    elif command -v rocm-smi >/dev/null 2>&1; then
        TIGER_PLATFORM="amd"
    elif [ "${1:-}" = "host-setup" ]; then
        # host-setup installs the platform's driver: never guess (a fresh x86 host has no
        # nvidia-smi / rocm-smi yet, and the arm64 fallback below would install the wrong one).
        echo "Cannot detect the platform (uname -m=${ARCH}; no nvidia-smi / rocm-smi)." >&2
        echo "Set it explicitly: sudo TIGER_PLATFORM={amd|nvidia|arm64} bash $0 $*" >&2
        exit 1
    else
        echo -e "${CYAN}No GPU detected, defaulting to the arm64 platform${NC}"
        TIGER_PLATFORM="arm64"
    fi
fi
export TIGER_PLATFORM

echo -e "${GREEN}Platform: ${TIGER_PLATFORM}${NC}"
echo ""

[ -d "$STACK_DIR" ] || { echo "compose-stack not found at $STACK_DIR" >&2; exit 1; }
MASTER="${STACK_DIR}/master-deploy.sh"

usage() {
    echo "Usage: sudo bash $0 host-setup [<module>]   # administrator (root): driver / Docker and host settings"
    echo "       bash $0                              # operator (docker group): hardware advisor, then deploy"
}

case "${1:-}" in
    host-setup)
        # exec: exit 10 (driver just installed, reboot) comes back to the caller unchanged;
        # master prints the reboot steps.
        exec bash "$MASTER" "$@"
        ;;
    "")
        ;;
    *)
        usage
        exit 1
        ;;
esac

# Run the hardware advisor through master's init: it writes <stack>/tiger-tuning.env (the
# lowest-priority env layer), refuses to run as root, and stops on a host whose Phase 00
# host-setup has not run yet. `|| exit`: init already printed why, so no extra FAILED line.
bash "$MASTER" init || exit $?

echo ""
echo -e "${GREEN}✅ Intelligent configuration complete!${NC}"
echo -e "${CYAN}Continue with: bash ${MASTER} all${NC}"
