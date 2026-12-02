#!/usr/bin/env bash
# =====================================================================
# TigerAI Compose Stack — 06 Docling ROCm build settings
# Path: deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/docling-image.sh
#
# No side effects: only defines variables. Shared by deploy.sh, pre-deploy.sh and
# host-setup.sh (source lib/common.sh first so .env is loaded).
# =====================================================================
# shellcheck disable=SC2034  # used by the scripts that source this file

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "docling-image.sh must be sourced, not executed" >&2
    exit 1
fi

# No public ROCm docling-serve image exists on ghcr.io; upstream requires a
# local `make` build (docs/deployment.md). Variant must match the host ROCm:
#   rocm72 -> ROCm 7.2 (what 00-system-setup-gpu-driver-and-docker installs)
#   rocm   -> ROCm 6.3
DOCLING_ROCM_VARIANT=${DOCLING_ROCM_VARIANT:-rocm72}
DOCLING_ROCM_REF=${DOCLING_ROCM_REF:-main}
DOCLING_BUILD_DIR=${DOCLING_BUILD_DIR:-${BASE_DIR:-/home/wrt/TigerAI}/build/docling-serve}
DOCLING_MIN_ROCM=${DOCLING_MIN_ROCM:-6.3}
# On AMD, DOCLING_IMAGE must stay unset to take the local-build derivation below.
if [ "${TIGER_PLATFORM:-}" = "amd" ]; then
    # The Makefile tags the build as ghcr.io/docling-project/docling-serve-<variant>:<BRANCH_TAG>
    DOCLING_IMAGE=${DOCLING_IMAGE:-ghcr.io/docling-project/docling-serve-${DOCLING_ROCM_VARIANT}:${DOCLING_ROCM_REF}}
fi
