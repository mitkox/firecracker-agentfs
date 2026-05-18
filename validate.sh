#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTFS_DIR="${ROOTFS_DIR:-${SCRIPT_DIR}/rootfs}"
KERNEL_PATH="${KERNEL_PATH:-${SCRIPT_DIR}/kernel}"
ROOTFS_RELEASE="${ROOTFS_RELEASE:-resolute}"
PI_NPM_PACKAGE="${PI_NPM_PACKAGE:-@earendil-works/pi-coding-agent}"
SYNC_HOST_PI_CONFIG="${SYNC_HOST_PI_CONFIG:-1}"
HOST_PI_DIR="${HOST_PI_DIR:-${HOME}/.pi}"
PI_MODEL_HOST="${PI_MODEL_HOST:-172.16.0.1}"
PI_FAST_PORT="${PI_FAST_PORT:-8000}"
PI_BIG_PORT="${PI_BIG_PORT:-8001}"

RUN_GUEST_CHECKS=0
RUN_APT_CHECK=0

usage() {
    cat <<'EOF'
Usage: ./validate.sh [OPTIONS]

Validate the Firecracker + AgentFS host setup, generated artifacts, and
optionally a running guest VM.

Options:
  --guest      Also validate a running guest over SSH with ./login.sh
  --apt        With --guest, run sudo apt-get update in the guest
  -h, --help   Show this help

Examples:
  ./validate.sh
  ./run.sh
  ./validate.sh --guest --apt
EOF
}

log() {
    echo "==> $*"
}

warn() {
    echo "Warning: $*" >&2
}

die() {
    echo "Error: $*" >&2
    exit 1
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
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

while [ "$#" -gt 0 ]; do
    case "$1" in
        --guest)
            RUN_GUEST_CHECKS=1
            ;;
        --apt)
            RUN_APT_CHECK=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
    shift
done

validate_host_arch() {
    case "$(uname -m)" in
        x86_64|amd64)
            log "Host architecture: x86_64"
            if ! grep -Eq '(^| )(svm|vmx)( |$)' /proc/cpuinfo 2>/dev/null; then
                warn "No x86 virtualization flag was visible in /proc/cpuinfo."
            fi
            ;;
        aarch64|arm64)
            log "Host architecture: arm64"
            ;;
        *)
            die "Unsupported host architecture: $(uname -m)"
            ;;
    esac
}

validate_host_tools() {
    log "Checking host commands"
    require_command awk
    require_command curl
    require_command debootstrap
    require_command git
    require_command ip
    require_command iptables
    require_command sha256sum
    require_command sudo
    require_command sysctl
    require_command tar

    if ! command -v agentfs >/dev/null 2>&1; then
        die "agentfs is missing. Install it with: curl -fsSL https://agentfs.ai/install | bash"
    fi

    agentfs --version
}

validate_kvm() {
    log "Checking KVM"
    if [ ! -e /dev/kvm ]; then
        warn "/dev/kvm is missing. The launcher will try to modprobe the host KVM module."
        return
    fi

    if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
        die "Current user cannot read/write /dev/kvm. Run: sudo setfacl -m u:$(id -un):rw /dev/kvm"
    fi
}

validate_artifacts() {
    log "Checking generated artifacts"
    [ -e "${KERNEL_PATH}" ] || die "Kernel is missing at ${KERNEL_PATH}. Run ./build-kernel.sh."
    [ -d "${ROOTFS_DIR}" ] || die "Rootfs is missing at ${ROOTFS_DIR}. Run ./build-rootfs.sh."
    [ -f "${ROOTFS_DIR}/etc/agentvm-release" ] || die "Rootfs sentinel is missing. Rebuild with ./build-rootfs.sh."

    if ! grep -qx "base_os=ubuntu:${ROOTFS_RELEASE}" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs is not ubuntu:${ROOTFS_RELEASE}. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "pi_npm_package=${PI_NPM_PACKAGE}" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs does not have unattended Pi npm installation. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "sync_host_pi_config=${SYNC_HOST_PI_CONFIG}" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs does not match host Pi config sync setting. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "pi_config_fingerprint=$(pi_config_fingerprint)" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs Pi config does not match host ~/.pi. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "pi_models=mitko-fast,mitko-big" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs Pi models are stale. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "pi_model_host=${PI_MODEL_HOST}" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs Pi model host is stale. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "pi_fast_port=${PI_FAST_PORT}" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs Pi fast model port is stale. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "pi_big_port=${PI_BIG_PORT}" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs Pi big model port is stale. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if [ -f "${ROOTFS_DIR}/home/dev/.pi/agent/models.json" ]; then
        grep -q "\"mitko-fast\"" "${ROOTFS_DIR}/home/dev/.pi/agent/models.json" || die "Guest Pi config is missing mitko-fast."
        grep -q "\"mitko-big\"" "${ROOTFS_DIR}/home/dev/.pi/agent/models.json" || die "Guest Pi config is missing mitko-big."
        grep -q "http://${PI_MODEL_HOST}:${PI_FAST_PORT}/v1" "${ROOTFS_DIR}/home/dev/.pi/agent/models.json" || die "Guest Pi fast model URL is wrong."
        grep -q "http://${PI_MODEL_HOST}:${PI_BIG_PORT}/v1" "${ROOTFS_DIR}/home/dev/.pi/agent/models.json" || die "Guest Pi big model URL is wrong."
        if grep -q "deepseek" "${ROOTFS_DIR}/home/dev/.pi/agent/models.json"; then
            die "Guest Pi config still contains DeepSeek."
        fi
    fi
    if ! grep -qx "ssh_key_login=enabled" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs does not have managed SSH key login. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "sshd_mode=minimal-no-pam" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs has stale sshd setup. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "runtime_home=tmpfs" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs does not use tmpfs runtime home. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "workspace=agentfs" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs does not keep /workspace on AgentFS. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi
    if ! grep -qx "workspace_git_metadata=tmpfs" "${ROOTFS_DIR}/etc/agentvm-release"; then
        die "Rootfs does not use tmpfs Git metadata for /workspace. Rebuild with: RESET_AGENTFS=1 ./run.sh --build-rootfs"
    fi

    if [ -f "${ROOTFS_DIR}/etc/os-release" ]; then
        grep -Eq '^VERSION_ID="?26\.04"?$' "${ROOTFS_DIR}/etc/os-release" || die "Rootfs /etc/os-release is not Ubuntu 26.04."
    fi
}

validate_guest() {
    log "Checking running guest"
    VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- true
    VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- 'grep -E "^(NAME|VERSION_ID|UBUNTU_CODENAME)=" /etc/os-release'
    VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- 'test "$(awk -F= '"'"'$1 == "VERSION_ID" { gsub("\"", "", $2); print $2 }'"'"' /etc/os-release)" = "26.04"'
    VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- 'test "$(awk -F= '"'"'$1 == "UBUNTU_CODENAME" { print $2 }'"'"' /etc/os-release)" = "resolute"'
    VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- 'node --version && npm --version && git --version && python --version && go version && rustc --version'
    VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- 'mountpoint -q "$HOME" && ! mountpoint -q /workspace && cd /workspace && git init smoke-git-workspace && test -f smoke-git-workspace/.git && rm -rf smoke-git-workspace'

    if [ "${RUN_APT_CHECK}" = "1" ]; then
        VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- agentvm-netcheck --apt
    else
        VM_SSH_BATCH_MODE=1 "${SCRIPT_DIR}/login.sh" -- agentvm-netcheck
    fi
}

validate_host_arch
validate_host_tools
validate_kvm
validate_artifacts

if [ "${RUN_GUEST_CHECKS}" = "1" ]; then
    validate_guest
fi

log "Validation passed"
