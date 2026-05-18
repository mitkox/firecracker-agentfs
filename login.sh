#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

VM_USER="${VM_USER:-dev}"
VM_IP="${VM_IP:-172.16.0.2}"
VM_SSH_PORT="${VM_SSH_PORT:-22}"
VM_SSH_WAIT_TIMEOUT="${VM_SSH_WAIT_TIMEOUT:-60}"
VM_SSH_CONNECT_TIMEOUT="${VM_SSH_CONNECT_TIMEOUT:-2}"
TAP_DEV="${TAP_DEV:-fc-tap0}"
VM_SSH_KEY_PATH="${VM_SSH_KEY_PATH:-${SCRIPT_DIR}/.agentfs/${VM_USER}_ed25519}"
VM_SSH_BATCH_MODE="${VM_SSH_BATCH_MODE:-0}"

usage() {
    cat <<'EOF'
Usage: ./login.sh [-- command...]

Open an SSH session into the running Firecracker VM.

Environment:
  VM_USER=dev                 Guest user
  VM_IP=172.16.0.2            Guest IP address
  VM_SSH_PORT=22              Guest SSH port
  VM_SSH_WAIT_TIMEOUT=60      Seconds to wait for SSH
  VM_SSH_CONNECT_TIMEOUT=2    Per-attempt SSH timeout
  TAP_DEV=fc-tap0             Host TAP device created by firecracker.sh
  VM_SSH_KEY_PATH=.agentfs/dev_ed25519
  VM_SSH_BATCH_MODE=0         Set to 1 to fail instead of prompting

Examples:
  ./login.sh
  ./login.sh -- uname -a
  VM_USER=dev VM_IP=172.16.0.2 ./login.sh

Start the VM in another terminal first with:
  ./run.sh
EOF
}

log() {
    echo "==> $*"
}

die() {
    echo "Error: $*" >&2
    exit 1
}

wait_for_ssh() {
    local deadline
    deadline=$((SECONDS + VM_SSH_WAIT_TIMEOUT))

    while [ "${SECONDS}" -le "${deadline}" ]; do
        if command -v nc >/dev/null 2>&1; then
            nc -z -w "${VM_SSH_CONNECT_TIMEOUT}" "${VM_IP}" "${VM_SSH_PORT}" >/dev/null 2>&1 && return 0
        elif timeout "${VM_SSH_CONNECT_TIMEOUT}" bash -c ":</dev/tcp/${VM_IP}/${VM_SSH_PORT}" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done

    return 1
}

wait_for_tap() {
    local deadline
    deadline=$((SECONDS + VM_SSH_WAIT_TIMEOUT))

    while [ "${SECONDS}" -le "${deadline}" ]; do
        if ip link show "${TAP_DEV}" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done

    return 1
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

if [ "${1:-}" = "--" ]; then
    shift
fi

log "Waiting for VM network device ${TAP_DEV}"
if ! wait_for_tap; then
    die "${TAP_DEV} did not appear within ${VM_SSH_WAIT_TIMEOUT}s. Start the VM with ./run.sh and keep that terminal open."
fi

log "Waiting for SSH at ${VM_USER}@${VM_IP}:${VM_SSH_PORT}"
if ! wait_for_ssh; then
    die "VM network is up, but SSH did not become reachable within ${VM_SSH_WAIT_TIMEOUT}s. Check the ./run.sh terminal for guest boot errors."
fi

SSH_IDENTITY_ARGS=()
if [ -f "${VM_SSH_KEY_PATH}" ]; then
    SSH_IDENTITY_ARGS=(-i "${VM_SSH_KEY_PATH}" -o IdentitiesOnly=yes)
fi

SSH_BATCH_ARGS=()
if [ "${VM_SSH_BATCH_MODE}" = "1" ]; then
    SSH_BATCH_ARGS=(-o BatchMode=yes)
fi

exec ssh \
    -tt \
    "${SSH_IDENTITY_ARGS[@]}" \
    "${SSH_BATCH_ARGS[@]}" \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    -o LogLevel=ERROR \
    -p "${VM_SSH_PORT}" \
    "${VM_USER}@${VM_IP}" \
    "$@"
