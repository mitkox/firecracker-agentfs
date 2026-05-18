#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ROOTFS_DIR="${ROOTFS_DIR:-${SCRIPT_DIR}/rootfs}"
KERNEL_PATH="${KERNEL_PATH:-${SCRIPT_DIR}/kernel}"
AGENTFS_DIR="${SCRIPT_DIR}/.agentfs"
ROOTFS_RELEASE="${ROOTFS_RELEASE:-resolute}"
PI_NPM_PACKAGE="${PI_NPM_PACKAGE:-@earendil-works/pi-coding-agent}"
SYNC_HOST_PI_CONFIG="${SYNC_HOST_PI_CONFIG:-1}"
PI_MODEL_HOST="${PI_MODEL_HOST:-172.16.0.1}"
PI_FAST_PORT="${PI_FAST_PORT:-8000}"
PI_BIG_PORT="${PI_BIG_PORT:-8001}"

BUILD_KERNEL_MODE="${BUILD_KERNEL_MODE:-auto}"
BUILD_ROOTFS_MODE="${BUILD_ROOTFS_MODE:-auto}"
HOST_PI_DIR="${HOST_PI_DIR:-${HOME}/.pi}"

usage() {
    cat <<'EOF'
Usage: ./run.sh [OPTIONS] [agent-id]

Builds the kernel and rootfs as needed, then starts Firecracker with AgentFS.

Options:
  --build-kernel    Force a kernel rebuild before launch
  --build-rootfs    Force a rootfs rebuild before launch
  --build-all       Force both kernel and rootfs rebuilds before launch
  -h, --help        Show this help

Environment:
  BUILD_KERNEL_MODE=auto|always|never
  BUILD_ROOTFS_MODE=auto|always|never
  ROOTFS_RELEASE=resolute
  PI_NPM_PACKAGE=@earendil-works/pi-coding-agent
  SYNC_HOST_PI_CONFIG=1
  PI_MODEL_HOST=172.16.0.1

Notes:
  - In auto mode, missing artifacts are built automatically.
  - If you force a rootfs rebuild and an overlay already exists for the same
    agent id, use RESET_AGENTFS=1 or choose a new agent id before launch.
  - Default VM size is 4 vCPU / 8192 MiB unless overridden.
EOF
}

log() {
    echo "==> $*"
}

die() {
    echo "Error: $*" >&2
    exit 1
}

should_build() {
    local mode="$1"
    local path="$2"

    case "${mode}" in
        always) return 0 ;;
        never) return 1 ;;
        auto) [ ! -e "${path}" ] ;;
        *) die "Invalid build mode: ${mode}" ;;
    esac
}

rootfs_matches_expected_base() {
    local sentinel="$1"
    [ -f "${sentinel}" ] || return 1
    grep -qx "base_os=ubuntu:${ROOTFS_RELEASE}" "${sentinel}"
    grep -qx "pi_npm_package=${PI_NPM_PACKAGE}" "${sentinel}"
    grep -qx "sync_host_pi_config=${SYNC_HOST_PI_CONFIG}" "${sentinel}"
    grep -qx "pi_config_fingerprint=$(pi_config_fingerprint)" "${sentinel}"
    grep -qx "pi_models=mitko-fast,mitko-big" "${sentinel}"
    grep -qx "pi_model_host=${PI_MODEL_HOST}" "${sentinel}"
    grep -qx "pi_fast_port=${PI_FAST_PORT}" "${sentinel}"
    grep -qx "pi_big_port=${PI_BIG_PORT}" "${sentinel}"
    grep -qx "ssh_key_login=enabled" "${sentinel}"
    grep -qx "sshd_mode=minimal-no-pam" "${sentinel}"
    grep -qx "runtime_home=tmpfs" "${sentinel}"
    grep -qx "workspace=agentfs" "${sentinel}"
    grep -qx "workspace_git_metadata=tmpfs" "${sentinel}"
}

pi_config_fingerprint() {
    if [ "${SYNC_HOST_PI_CONFIG}" != "1" ] || [ ! -d "${HOST_PI_DIR}" ]; then
        printf '%s\n' "none"
        return
    fi

    (
        cd "${HOST_PI_DIR}"
        find . -type f \
            ! -path './agent/sessions/*' \
            ! -path './agent/npm/node_modules/*' \
            ! -path './agent/npm/.npm/*' \
            ! -path './context-mode/sessions/*' \
            -print0 |
            sort -z |
            xargs -0 sha256sum |
            sha256sum |
            awk '{print $1}'
    )
}

AGENT_ID="firecracker-dev"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build-kernel)
            BUILD_KERNEL_MODE="always"
            ;;
        --build-rootfs)
            BUILD_ROOTFS_MODE="always"
            ;;
        --build-all)
            BUILD_KERNEL_MODE="always"
            BUILD_ROOTFS_MODE="always"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            die "Unknown option: $1"
            ;;
        *)
            AGENT_ID="$1"
            ;;
    esac
    shift
done

ROOTFS_SENTINEL="${ROOTFS_DIR}/etc/agentvm-release"
OVERLAY_DB="${AGENTFS_DIR}/${AGENT_ID}.db"

if should_build "${BUILD_KERNEL_MODE}" "${KERNEL_PATH}"; then
    log "Building kernel"
    "${SCRIPT_DIR}/build-kernel.sh"
else
    log "Reusing existing kernel at ${KERNEL_PATH}"
fi

if [ "${BUILD_ROOTFS_MODE}" = "auto" ] && ! rootfs_matches_expected_base "${ROOTFS_SENTINEL}"; then
    log "Rootfs is missing or stale for Ubuntu ${ROOTFS_RELEASE}; rebuilding"
    BUILD_ROOTFS_MODE="always"
fi

if should_build "${BUILD_ROOTFS_MODE}" "${ROOTFS_SENTINEL}" && [ -f "${OVERLAY_DB}" ] && [ "${RESET_AGENTFS:-0}" != "1" ]; then
    die "Rootfs needs to be rebuilt and overlay ${AGENT_ID} already exists. Re-run with RESET_AGENTFS=1 or use a new agent id."
fi

if should_build "${BUILD_ROOTFS_MODE}" "${ROOTFS_SENTINEL}"; then
    log "Building rootfs"
    "${SCRIPT_DIR}/build-rootfs.sh"
else
    log "Reusing existing rootfs at ${ROOTFS_DIR}"
fi

log "Starting Firecracker with AgentFS overlay ${AGENT_ID}"
exec "${SCRIPT_DIR}/firecracker.sh" "${AGENT_ID}"
