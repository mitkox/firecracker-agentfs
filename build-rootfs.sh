#!/usr/bin/env bash
set -euo pipefail

detect_default_rootfs_arch() {
    if command -v dpkg >/dev/null 2>&1; then
        dpkg --print-architecture
        return
    fi

    case "$(uname -m)" in
        x86_64|amd64)
            printf '%s\n' "amd64"
            ;;
        aarch64|arm64)
            printf '%s\n' "arm64"
            ;;
        *)
            echo "Error: unsupported host architecture for rootfs build: $(uname -m)" >&2
            exit 1
            ;;
    esac
}

detect_default_rootfs_mirror() {
    case "${ROOTFS_ARCH}" in
        amd64)
            printf '%s\n' "http://archive.ubuntu.com/ubuntu"
            ;;
        arm64)
            printf '%s\n' "http://ports.ubuntu.com/ubuntu-ports"
            ;;
        *)
            echo "Error: unsupported Ubuntu mirror default for ROOTFS_ARCH=${ROOTFS_ARCH}" >&2
            exit 1
            ;;
    esac
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTFS_DIR="${ROOTFS_DIR:-${SCRIPT_DIR}/rootfs}"
ROOTFS_RELEASE="${ROOTFS_RELEASE:-resolute}"
ROOTFS_ARCH="${ROOTFS_ARCH:-$(detect_default_rootfs_arch)}"
ROOTFS_MIRROR="${ROOTFS_MIRROR:-$(detect_default_rootfs_mirror)}"
VM_USER="${VM_USER:-dev}"
VM_USER_PASSWORD="${VM_USER_PASSWORD:-dev}"
VM_HOSTNAME="${VM_HOSTNAME:-agentvm}"
NODE_MAJOR="${NODE_MAJOR:-20}"
PI_NPM_PACKAGE="${PI_NPM_PACKAGE:-@earendil-works/pi-coding-agent}"
RUST_TOOLCHAIN="${RUST_TOOLCHAIN:-stable}"
GO_VERSION="${GO_VERSION:-latest}"
EXTRA_APT_PACKAGES="${EXTRA_APT_PACKAGES:-}"
EXTRA_NPM_PACKAGES="${EXTRA_NPM_PACKAGES:-}"
HOST_SSH_DIR="${HOST_SSH_DIR:-${HOME}/.ssh}"
HOST_PI_DIR="${HOST_PI_DIR:-${HOME}/.pi}"
SYNC_HOST_PI_CONFIG="${SYNC_HOST_PI_CONFIG:-1}"
PI_MODEL_HOST="${PI_MODEL_HOST:-172.16.0.1}"
PI_FAST_PORT="${PI_FAST_PORT:-8000}"
PI_BIG_PORT="${PI_BIG_PORT:-8001}"
VM_SSH_KEY_PATH="${VM_SSH_KEY_PATH:-${SCRIPT_DIR}/.agentfs/${VM_USER}_ed25519}"
ROOTFS_DNS="${ROOTFS_DNS:-1.1.1.1 8.8.8.8}"

BASE_APT_PACKAGES=(
    apt-utils
    apt-transport-https
    bash-completion
    bat
    build-essential
    ca-certificates
    clang
    cmake
    curl
    dnsutils
    fd-find
    file
    fzf
    gdb
    git
    git-lfs
    gnupg
    htop
    iproute2
    iputils-ping
    jq
    less
    libbz2-dev
    libclang-dev
    libffi-dev
    libgdbm-dev
    liblzma-dev
    libncurses5-dev
    libncursesw5-dev
    libreadline-dev
    libsqlite3-dev
    libssl-dev
    libxml2-dev
    libxmlsec1-dev
    libyaml-dev
    lld
    locales
    llvm
    man-db
    manpages
    nano
    neovim
    net-tools
    ninja-build
    openssh-client
    openssh-server
    pipx
    pkg-config
    procps
    psmisc
    python-is-python3
    python3
    python3-dev
    python3-pip
    python3-setuptools
    python3-venv
    python3-wheel
    ripgrep
    rsync
    shellcheck
    sqlite3
    strace
    sudo
    tmux
    tree
    unzip
    vim
    wget
    xz-utils
    zip
    zsh
)

GO_TOOL_PACKAGES=(
    "golang.org/x/tools/gopls golang.org/x/tools/gopls"
    "github.com/go-delve/delve github.com/go-delve/delve/cmd/dlv"
    "honnef.co/go/tools honnef.co/go/tools/cmd/staticcheck"
)

log() {
    echo "==> $*"
}

require_host_packages() {
    log "Installing host-side build dependencies"
    sudo apt-get update -qq
    sudo apt-get install -y -qq ca-certificates curl debootstrap gpg openssh-client rsync xz-utils >/dev/null
}

mount_chroot() {
    sudo mkdir -p "${ROOTFS_DIR}/dev/pts" "${ROOTFS_DIR}/proc" "${ROOTFS_DIR}/sys" "${ROOTFS_DIR}/run"
    mountpoint -q "${ROOTFS_DIR}/dev" || sudo mount --bind /dev "${ROOTFS_DIR}/dev"
    mountpoint -q "${ROOTFS_DIR}/dev/pts" || sudo mount --bind /dev/pts "${ROOTFS_DIR}/dev/pts"
    mountpoint -q "${ROOTFS_DIR}/proc" || sudo mount -t proc proc "${ROOTFS_DIR}/proc"
    mountpoint -q "${ROOTFS_DIR}/sys" || sudo mount -t sysfs sysfs "${ROOTFS_DIR}/sys"
    mountpoint -q "${ROOTFS_DIR}/run" || sudo mount --bind /run "${ROOTFS_DIR}/run"
    sudo cp /etc/resolv.conf "${ROOTFS_DIR}/etc/resolv.conf"
}

umount_chroot() {
    sudo umount -lf "${ROOTFS_DIR}/run" 2>/dev/null || true
    sudo umount -lf "${ROOTFS_DIR}/sys" 2>/dev/null || true
    sudo umount -lf "${ROOTFS_DIR}/proc" 2>/dev/null || true
    sudo umount -lf "${ROOTFS_DIR}/dev/pts" 2>/dev/null || true
    sudo umount -lf "${ROOTFS_DIR}/dev" 2>/dev/null || true
}

chroot_run() {
    sudo LC_ALL=C.UTF-8 LANG=C.UTF-8 LANGUAGE=C.UTF-8 chroot "${ROOTFS_DIR}" /usr/bin/env DEBIAN_FRONTEND=noninteractive bash -lc "$1"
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

sync_host_pi_config() {
    if [ "${SYNC_HOST_PI_CONFIG}" != "1" ] || [ ! -d "${HOST_PI_DIR}" ]; then
        return
    fi

    log "Syncing host Pi config from ${HOST_PI_DIR}"
    sudo rm -rf "${ROOTFS_DIR}/home/${VM_USER}/.pi"
    sudo install -d -m 0700 -o "${VM_UID}" -g "${VM_GID}" "${ROOTFS_DIR}/home/${VM_USER}/.pi"
    sudo rsync -a --delete \
        --exclude 'agent/sessions/' \
        --exclude 'agent/npm/node_modules/' \
        --exclude 'agent/npm/.npm/' \
        --exclude 'context-mode/sessions/' \
        "${HOST_PI_DIR}/" \
        "${ROOTFS_DIR}/home/${VM_USER}/.pi/"
    sudo chown -R "${VM_UID}:${VM_GID}" "${ROOTFS_DIR}/home/${VM_USER}/.pi"
    sudo find "${ROOTFS_DIR}/home/${VM_USER}/.pi" -type d -exec chmod 0700 {} +
    if [ -f "${ROOTFS_DIR}/home/${VM_USER}/.pi/agent/auth.json" ]; then
        sudo chmod 0600 "${ROOTFS_DIR}/home/${VM_USER}/.pi/agent/auth.json"
    fi
}

configure_guest_pi_models() {
    log "Configuring guest Pi models for host gateway ${PI_MODEL_HOST}"
    sudo install -d -m 0700 -o "${VM_UID}" -g "${VM_GID}" "${ROOTFS_DIR}/home/${VM_USER}/.pi/agent"
    sudo tee "${ROOTFS_DIR}/home/${VM_USER}/.pi/agent/models.json" >/dev/null <<EOF
{
  "providers": {
    "mitko-fast": {
      "baseUrl": "http://${PI_MODEL_HOST}:${PI_FAST_PORT}/v1",
      "api": "openai-completions",
      "apiKey": "none",
      "compat": {
        "supportsDeveloperRole": false,
        "supportsReasoningEffort": false,
        "maxTokensField": "max_tokens"
      },
      "models": [
        {
          "id": "mitko-fast",
          "name": "mitko fast (thinking)",
          "contextWindow": 262144,
          "maxTokens": 32768,
          "reasoning": true,
          "thinkingLevelMap": {
            "off": null,
            "minimal": null,
            "low": null,
            "medium": null,
            "high": "",
            "xhigh": ""
          },
          "cost": {
            "input": 0,
            "output": 0,
            "cacheRead": 0,
            "cacheWrite": 0
          }
        }
      ]
    },
    "mitko-big": {
      "baseUrl": "http://${PI_MODEL_HOST}:${PI_BIG_PORT}/v1",
      "api": "openai-completions",
      "apiKey": "none",
      "compat": {
        "supportsDeveloperRole": false,
        "supportsReasoningEffort": false,
        "maxTokensField": "max_tokens"
      },
      "models": [
        {
          "id": "mitko-big",
          "name": "mitko big (thinking)",
          "contextWindow": 262144,
          "maxTokens": 32768,
          "reasoning": true,
          "thinkingLevelMap": {
            "off": null,
            "minimal": null,
            "low": null,
            "medium": null,
            "high": "",
            "xhigh": ""
          },
          "cost": {
            "input": 0,
            "output": 0,
            "cacheRead": 0,
            "cacheWrite": 0
          }
        }
      ]
    }
  }
}
EOF

    sudo tee "${ROOTFS_DIR}/tmp/agentvm-pi-settings.js" >/dev/null <<'EOF'
const fs = require("fs");

const settingsPath = process.argv[2];
let settings = {};

try {
  settings = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
} catch {
  settings = {};
}

settings.defaultProvider = "mitko-fast";
settings.defaultModel = "mitko-fast";
settings.enabledModels = ["mitko-fast", "mitko-big"];

fs.mkdirSync(require("path").dirname(settingsPath), { recursive: true });
fs.writeFileSync(settingsPath, JSON.stringify(settings, null, 2) + "\n");
EOF
    chroot_run "node /tmp/agentvm-pi-settings.js '/home/${VM_USER}/.pi/agent/settings.json'"
    sudo rm -f "${ROOTFS_DIR}/tmp/agentvm-pi-settings.js"
    sudo chown -R "${VM_UID}:${VM_GID}" "${ROOTFS_DIR}/home/${VM_USER}/.pi"
}

detect_go_arch() {
    case "${ROOTFS_ARCH}" in
        amd64|arm64)
            printf '%s\n' "${ROOTFS_ARCH}"
            ;;
        *)
            echo "Error: unsupported Go architecture for ROOTFS_ARCH=${ROOTFS_ARCH}" >&2
            exit 1
            ;;
    esac
}

go_latest_stable_version() {
    local module="$1"
    local version
    version="$(
        curl -fsSL "https://proxy.golang.org/${module}/@v/list" |
            awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ { print }' |
            sort -V |
            tail -n1
    )"
    if [ -z "${version}" ]; then
        echo "Error: failed to resolve latest stable Go module version for ${module}" >&2
        exit 1
    fi
    printf '%s\n' "${version}"
}

cleanup() {
    umount_chroot
}
trap cleanup EXIT

join_by() {
    local delimiter="$1"
    shift
    local first=1
    for value in "$@"; do
        if [ "${first}" -eq 1 ]; then
            printf '%s' "${value}"
            first=0
        else
            printf '%s%s' "${delimiter}" "${value}"
        fi
    done
}

log "Rebuilding rootfs at ${ROOTFS_DIR}"
require_host_packages
umount_chroot
sudo rm -rf "${ROOTFS_DIR}"
sudo mkdir -p "${ROOTFS_DIR}"

log "Bootstrapping Ubuntu ${ROOTFS_RELEASE}"
sudo debootstrap \
    --arch="${ROOTFS_ARCH}" \
    --variant=minbase \
    --components=main,universe \
    "${ROOTFS_RELEASE}" \
    "${ROOTFS_DIR}" \
    "${ROOTFS_MIRROR}" >/dev/null

mount_chroot

log "Upgrading base packages"
chroot_run "apt-get update && apt-get dist-upgrade -y"

log "Installing core developer tooling"
APT_PACKAGE_STRING="$(join_by ' ' "${BASE_APT_PACKAGES[@]}")"
if [ -n "${EXTRA_APT_PACKAGES}" ]; then
    APT_PACKAGE_STRING="${APT_PACKAGE_STRING} ${EXTRA_APT_PACKAGES}"
fi
chroot_run "apt-get install -y ${APT_PACKAGE_STRING}"

log "Generating standard locales"
chroot_run "locale-gen en_US.UTF-8"

log "Adding the GitHub CLI apt repository"
chroot_run "install -d -m 0755 /etc/apt/keyrings"
chroot_run "curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg > /etc/apt/keyrings/githubcli-archive-keyring.gpg"
chroot_run "chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg"
chroot_run "echo 'deb [arch=${ROOTFS_ARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main' > /etc/apt/sources.list.d/github-cli.list"

log "Adding the NodeSource ${NODE_MAJOR}.x apt repository"
chroot_run "curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg"
chroot_run "chmod go+r /etc/apt/keyrings/nodesource.gpg"
chroot_run "echo 'deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main' > /etc/apt/sources.list.d/nodesource.list"

log "Installing fast-moving upstream tools"
chroot_run "apt-get update && apt-get install -y gh nodejs npm"
chroot_run "command -v node >/dev/null && command -v npm >/dev/null"
chroot_run "corepack enable || true"
if [ -n "${EXTRA_NPM_PACKAGES}" ]; then
    chroot_run "npm install -g ${EXTRA_NPM_PACKAGES}"
fi

sudo tee "${ROOTFS_DIR}/usr/local/bin/agentvm-update-pi" >/dev/null <<EOF
#!/usr/bin/env bash
set -euo pipefail

PI_NPM_PACKAGE="\${PI_NPM_PACKAGE:-${PI_NPM_PACKAGE}}"

if [ "\$(id -u)" -ne 0 ]; then
    exec sudo PI_NPM_PACKAGE="\${PI_NPM_PACKAGE}" "\$0" "\$@"
fi

if ! command -v npm >/dev/null 2>&1; then
    echo "Error: npm is not installed. Rebuild the rootfs or run: sudo apt-get update && sudo apt-get install -y npm" >&2
    exit 1
fi

npm install -g --no-fund --no-audit --progress=false "\${PI_NPM_PACKAGE}"
if command -v pi >/dev/null 2>&1; then
    pi --version
fi
EOF
sudo chmod 0755 "${ROOTFS_DIR}/usr/local/bin/agentvm-update-pi"

sudo tee "${ROOTFS_DIR}/usr/local/bin/git-clone" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

# Usage: git-clone <repo> [dir]
# Creates the worktree in the current directory and stores Git metadata on tmpfs.

repo="$1"
dir="${2:-$(basename "$repo" .git)}"
git_key="$(printf '%s' "$(pwd -P)/${dir}" | sed 's#^/##; s#[/.]#-#g')"
git_dir="/tmp/gitdirs/${git_key}.git"
mkdir -p /tmp/gitdirs
/usr/bin/git clone --separate-git-dir "$git_dir" "$repo" "$dir"
echo "Cloned to $(pwd)/$dir (git metadata on tmpfs at $git_dir)"
EOF
sudo chmod 0755 "${ROOTFS_DIR}/usr/local/bin/git-clone"

sudo tee "${ROOTFS_DIR}/usr/local/bin/git-init-workspace" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

# Usage: git-init-workspace <dir>
dir="$1"
git_key="$(printf '%s' "$(pwd -P)/${dir}" | sed 's#^/##; s#[/.]#-#g')"
git_dir="/tmp/gitdirs/${git_key}.git"
mkdir -p /tmp/gitdirs "$dir"
/usr/bin/git init --separate-git-dir "$git_dir" "$dir"
echo "Initialized $dir (git metadata on tmpfs at $git_dir)"
EOF
sudo chmod 0755 "${ROOTFS_DIR}/usr/local/bin/git-init-workspace"

sudo tee "${ROOTFS_DIR}/usr/local/bin/git" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

real_git="/usr/bin/git"

if [ "${1:-}" = "clone" ] && [ "${GIT_AGENTFS_WRAP_CLONE:-1}" = "1" ]; then
    shift
    args=("$@")
    non_option_count=0
    for arg in "${args[@]}"; do
        case "$arg" in
            -*) ;;
            *) non_option_count=$((non_option_count + 1)) ;;
        esac
    done

    if [ "${non_option_count}" -le 2 ]; then
        repo=""
        dir=""
        passthrough=()
        i=0
        while [ "$i" -lt "${#args[@]}" ]; do
            arg="${args[$i]}"
            case "$arg" in
                --separate-git-dir)
                    exec "$real_git" clone "$@"
                    ;;
                --separate-git-dir=*)
                    exec "$real_git" clone "$@"
                    ;;
                -b|--branch|--depth|--jobs|--origin|--reference|--reference-if-able|--recurse-submodules|--shallow-since|--shallow-exclude|--template)
                    passthrough+=("$arg")
                    i=$((i + 1))
                    [ "$i" -lt "${#args[@]}" ] && passthrough+=("${args[$i]}")
                    ;;
                -*) passthrough+=("$arg") ;;
                *)
                    if [ -z "$repo" ]; then
                        repo="$arg"
                    elif [ -z "$dir" ]; then
                        dir="$arg"
                    else
                        exec "$real_git" clone "$@"
                    fi
                    ;;
            esac
            i=$((i + 1))
        done

        if [ -n "$repo" ]; then
            dir="${dir:-$(basename "$repo" .git)}"
            case "$dir" in
                /*) target_path="$dir" ;;
                *) target_path="$(pwd -P)/$dir" ;;
            esac
            case "$target_path" in
                /workspace|/workspace/*)
                    git_key="$(printf '%s' "$target_path" | sed 's#^/##; s#[/.]#-#g')"
                    git_dir="/tmp/gitdirs/${git_key}.git"
                    mkdir -p /tmp/gitdirs
                    exec "$real_git" clone --separate-git-dir "$git_dir" "${passthrough[@]}" "$repo" "$dir"
                    ;;
            esac
        fi
    fi
fi

exec "$real_git" "$@"
EOF
sudo chmod 0755 "${ROOTFS_DIR}/usr/local/bin/git"

chroot_run "PI_NPM_PACKAGE='${PI_NPM_PACKAGE}' agentvm-update-pi"

log "Installing Rust toolchain and core Rust developer tools"
chroot_run "mkdir -p /usr/local/cargo /usr/local/rustup"
chroot_run "curl -fsSL https://sh.rustup.rs | env CARGO_HOME=/usr/local/cargo RUSTUP_HOME=/usr/local/rustup sh -s -- -y --no-modify-path --profile default --default-toolchain ${RUST_TOOLCHAIN}"
chroot_run "env CARGO_HOME=/usr/local/cargo RUSTUP_HOME=/usr/local/rustup /usr/local/cargo/bin/rustup component add rustfmt clippy rust-analyzer"

log "Installing Go toolchain and core Go developer tools"
GO_ARCH="$(detect_go_arch)"
if [ "${GO_VERSION}" = "latest" ]; then
    GO_DOWNLOAD_QUERY=".[0].files[] | select(.os == \"linux\" and .arch == \"${GO_ARCH}\")"
else
    GO_VERSION_NUMBER="${GO_VERSION#go}"
    GO_DOWNLOAD_QUERY=".[] | select(.version == \"go${GO_VERSION_NUMBER}\") | .files[] | select(.os == \"linux\" and .arch == \"${GO_ARCH}\")"
fi
GO_DOWNLOAD_META="$(
    chroot_run "curl -fsSL 'https://go.dev/dl/?mode=json' | jq -r '${GO_DOWNLOAD_QUERY} | [.filename, .sha256] | @tsv' | head -n1"
)"
if [ -z "${GO_DOWNLOAD_META}" ]; then
    echo "Error: failed to resolve Go ${GO_VERSION} download for linux/${GO_ARCH}" >&2
    exit 1
fi
GO_TARBALL="$(printf '%s\n' "${GO_DOWNLOAD_META}" | cut -f1)"
GO_SHA256="$(printf '%s\n' "${GO_DOWNLOAD_META}" | cut -f2)"
chroot_run "curl -fsSLo /tmp/${GO_TARBALL} 'https://go.dev/dl/${GO_TARBALL}'"
chroot_run "printf '%s  /tmp/%s\n' '${GO_SHA256}' '${GO_TARBALL}' | sha256sum -c -"
chroot_run "rm -rf /usr/local/go && tar -C /usr/local -xzf /tmp/${GO_TARBALL} && rm -f /tmp/${GO_TARBALL}"
chroot_run "ln -sf /usr/local/go/bin/go /usr/local/bin/go"
chroot_run "ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt"
for tool_spec in "${GO_TOOL_PACKAGES[@]}"; do
    read -r tool_module tool_package <<<"${tool_spec}"
    tool_version="$(go_latest_stable_version "${tool_module}")"
    chroot_run "GOBIN=/usr/local/bin /usr/local/go/bin/go install ${tool_package}@${tool_version}"
done

log "Installing AgentFS inside the guest"
chroot_run "mkdir -p /usr/local/cargo"
chroot_run "curl -fsSL https://agentfs.ai/install | env CARGO_HOME=/usr/local/cargo AGENTFS_NO_MODIFY_PATH=1 sh"
chroot_run "ln -sf /usr/local/cargo/bin/agentfs /usr/local/bin/agentfs"

log "Installing Python developer tooling"
chroot_run "mkdir -p /opt/pipx"
chroot_run "PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install --force uv"
chroot_run "PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install --force ruff"
chroot_run "PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install --force mypy"
chroot_run "PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install --force black"
chroot_run "PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install --force pytest"
chroot_run "PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install --force ipython"

log "Creating developer user and workspace"
chroot_run "id -u '${VM_USER}' >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo '${VM_USER}'"
chroot_run "echo '${VM_USER} ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-${VM_USER}"
chroot_run "chmod 0440 /etc/sudoers.d/90-${VM_USER}"
chroot_run "install -d -o '${VM_USER}' -g '${VM_USER}' /workspace"
chroot_run "ln -sf /usr/bin/fdfind /usr/local/bin/fd"
chroot_run "ln -sf /usr/bin/batcat /usr/local/bin/bat"
printf '%s:%s\n' "${VM_USER}" "${VM_USER_PASSWORD}" | sudo chroot "${ROOTFS_DIR}" chpasswd
chroot_run "passwd -u '${VM_USER}' >/dev/null 2>&1 || true"
chroot_run "chage -E -1 '${VM_USER}'"
VM_UID="$(awk -F: -v user="${VM_USER}" '$1 == user { print $3 }' "${ROOTFS_DIR}/etc/passwd")"
VM_GID="$(awk -F: -v user="${VM_USER}" '$1 == user { print $4 }' "${ROOTFS_DIR}/etc/passwd")"
[ -n "${VM_UID}" ] || { echo "Error: failed to resolve UID for ${VM_USER}" >&2; exit 1; }
[ -n "${VM_GID}" ] || { echo "Error: failed to resolve GID for ${VM_USER}" >&2; exit 1; }

log "Configuring SSH access"
mkdir -p "$(dirname "${VM_SSH_KEY_PATH}")"
if [ ! -f "${VM_SSH_KEY_PATH}" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "firecracker-agentfs ${VM_USER}" -f "${VM_SSH_KEY_PATH}"
fi
chmod 0600 "${VM_SSH_KEY_PATH}"
chroot_run "install -d -m 0755 /etc/ssh/sshd_config.d"
sudo tee "${ROOTFS_DIR}/etc/ssh/sshd_config.d/agentvm.conf" >/dev/null <<EOF
PasswordAuthentication yes
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
KbdInteractiveAuthentication no
PermitRootLogin no
UsePAM no
X11Forwarding no
PrintMotd no
EOF
chroot_run "ssh-keygen -A"
sudo install -d -m 0700 -o "${VM_UID}" -g "${VM_GID}" "${ROOTFS_DIR}/home/${VM_USER}/.ssh"
: | sudo tee "${ROOTFS_DIR}/home/${VM_USER}/.ssh/authorized_keys" >/dev/null
if [ -f "${VM_SSH_KEY_PATH}.pub" ]; then
    sudo tee -a "${ROOTFS_DIR}/home/${VM_USER}/.ssh/authorized_keys" <"${VM_SSH_KEY_PATH}.pub" >/dev/null
fi
if compgen -G "${HOST_SSH_DIR}/*.pub" >/dev/null 2>&1; then
    cat "${HOST_SSH_DIR}"/*.pub | sudo tee -a "${ROOTFS_DIR}/home/${VM_USER}/.ssh/authorized_keys" >/dev/null
fi
sudo chmod 0600 "${ROOTFS_DIR}/home/${VM_USER}/.ssh/authorized_keys"
sudo chmod 0700 "${ROOTFS_DIR}/home/${VM_USER}/.ssh"

log "Writing guest configuration files"
sudo tee "${ROOTFS_DIR}/etc/hostname" >/dev/null <<EOF
${VM_HOSTNAME}
EOF

sudo rm -f "${ROOTFS_DIR}/etc/resolv.conf"
for dns_server in ${ROOTFS_DNS}; do
    printf 'nameserver %s\n' "${dns_server}"
done | sudo tee "${ROOTFS_DIR}/etc/resolv.conf" >/dev/null

sudo tee "${ROOTFS_DIR}/etc/profile.d/agent-dev.sh" >/dev/null <<EOF
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
export GIT_DISABLE_FSYNC=1
export npm_config_prefix="/home/${VM_USER}/.npm-global"
export PATH="/home/${VM_USER}/.npm-global/bin:/usr/local/cargo/bin:/usr/local/go/bin:/usr/local/bin:\${PATH}"

git-clone() {
    local repo="\$1"
    local dir="\${2:-\$(basename "\$repo" .git)}"
    command git-clone "\$repo" "\$dir"
}

git-init-workspace() {
    local dir="\$1"
    command git-init-workspace "\$dir"
}
export -f git-clone git-init-workspace
export CARGO_HOME="/usr/local/cargo"
export RUSTUP_HOME="/usr/local/rustup"
export PIPX_HOME="/opt/pipx"
export PIPX_BIN_DIR="/usr/local/bin"
export EDITOR="\${EDITOR:-nvim}"
export VISUAL="\${VISUAL:-\$EDITOR}"
EOF

sudo tee "${ROOTFS_DIR}/home/${VM_USER}/.bash_profile" >/dev/null <<'EOF'
if [ -f ~/.bashrc ]; then
    . ~/.bashrc
fi

if [ -d /workspace ]; then
    cd /workspace
elif [ -d ~ ]; then
    cd ~
fi
EOF

sudo tee "${ROOTFS_DIR}/home/${VM_USER}/.bashrc" >/dev/null <<EOF
export npm_config_prefix="/home/${VM_USER}/.npm-global"
export PATH="/home/${VM_USER}/.npm-global/bin:/usr/local/cargo/bin:/usr/local/go/bin:/usr/local/bin:\${PATH}"
export GIT_DISABLE_FSYNC=1

git-clone() {
    local repo="\$1"
    local dir="\${2:-\$(basename "\$repo" .git)}"
    command git-clone "\$repo" "\$dir"
}

git-init-workspace() {
    local dir="\$1"
    command git-init-workspace "\$dir"
}

alias ll='ls -alF'
EOF

sudo tee "${ROOTFS_DIR}/workspace/README.txt" >/dev/null <<'EOF'
This is the audited AgentFS workspace inside the Firecracker VM.

Write source files here if you want them tracked by AgentFS. Git metadata for
clones in this directory is stored on tmpfs automatically to avoid NFS fsync
issues while keeping the worktree auditable.
EOF

log "Configuring Pi coding agent"
sync_host_pi_config
configure_guest_pi_models

sudo tee "${ROOTFS_DIR}/usr/local/bin/agentvm-netcheck" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -u

fail=0
gateway="${AGENTVM_GATEWAY:-$(ip route show default 2>/dev/null | awk '/default/ {print $3; exit}')}"
[ -n "${gateway}" ] || gateway="172.16.0.1"

check() {
    local label="$1"
    shift
    printf '==> %s\n' "${label}"
    if "$@"; then
        return 0
    fi
    fail=1
    return 0
}

ip -brief addr show eth0 || true
ip route || true
printf 'resolver config:\n'
sed 's/^/  /' /etc/resolv.conf 2>/dev/null || true
printf '\n'

check "host gateway reachable" ping -c 1 -W 2 "${gateway}"
check "public IP reachable" ping -c 1 -W 2 1.1.1.1
check "DNS works" getent hosts registry.npmjs.org
check "HTTPS works" curl -fsS --connect-timeout 5 https://pi.dev/install.sh >/dev/null
check "npm registry reachable" npm view npm version >/dev/null

if [ "${1:-}" = "--apt" ]; then
    check "apt update works" sudo -n apt-get update
fi

if [ "${fail}" -ne 0 ]; then
    echo "Network check failed." >&2
    exit 1
fi

echo "Network check passed."
EOF
sudo chmod 0755 "${ROOTFS_DIR}/usr/local/bin/agentvm-netcheck"

sudo tee "${ROOTFS_DIR}/etc/motd" >/dev/null <<EOF
AgentFS Firecracker Developer VM

Preinstalled tools:
  - git / gh
  - node / npm / pi
  - rustup / cargo / rustc / clippy / rustfmt / rust-analyzer
  - go / gofmt / gopls / dlv / staticcheck
  - python / pip / pipx / uv / pytest / mypy / black / ruff / ipython
  - agentfs
  - ripgrep / fd / bat / jq / tmux / neovim / clang / cmake / gdb / pkg-config

Network check: agentvm-netcheck
Update Pi: sudo agentvm-update-pi
Workspace: /workspace (AgentFS audited)
User: ${VM_USER} (passwordless sudo)
SSH: ssh ${VM_USER}@172.16.0.2
Password: ${VM_USER_PASSWORD}
EOF

sudo tee "${ROOTFS_DIR}/etc/agentvm-release" >/dev/null <<EOF
base_os=ubuntu:${ROOTFS_RELEASE}
node_channel=${NODE_MAJOR}.x
pi_npm_package=${PI_NPM_PACKAGE}
sync_host_pi_config=${SYNC_HOST_PI_CONFIG}
pi_config_fingerprint=$(pi_config_fingerprint)
pi_models=mitko-fast,mitko-big
pi_model_host=${PI_MODEL_HOST}
pi_fast_port=${PI_FAST_PORT}
pi_big_port=${PI_BIG_PORT}
ssh_key_login=enabled
sshd_mode=minimal-no-pam
runtime_home=tmpfs
workspace=agentfs
workspace_git_metadata=tmpfs
rust_toolchain=${RUST_TOOLCHAIN}
go_version=${GO_VERSION}
vm_user=${VM_USER}
ssh_password=${VM_USER_PASSWORD}
built_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF

sudo tee "${ROOTFS_DIR}/init" >/dev/null <<EOF
#!/bin/bash
set -uo pipefail

warn() {
    echo "Warning: \$*" >&2
}

cmdline_value() {
    local key="\$1"
    tr ' ' '\n' </proc/cmdline | awk -F= -v key="\${key}" '\$1 == key { print \$2; exit }'
}

mountpoint -q /proc || mount -t proc proc /proc || warn "failed to mount /proc"
mountpoint -q /sys || mount -t sysfs sysfs /sys || warn "failed to mount /sys"
mountpoint -q /dev || mount -t devtmpfs devtmpfs /dev || warn "failed to mount /dev"
mkdir -p /dev/pts
mountpoint -q /dev/pts || mount -t devpts devpts /dev/pts || warn "failed to mount /dev/pts"
mkdir -p /run /tmp
mountpoint -q /run || mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs /run || warn "failed to mount /run"
mountpoint -q /tmp || mount -t tmpfs -o mode=1777,nosuid,nodev tmpfs /tmp || warn "failed to mount /tmp"
install -d -m 0755 /run/agentvm-home-template
if [ -d "/home/${VM_USER}" ]; then
    cp -a "/home/${VM_USER}/." /run/agentvm-home-template/ 2>/dev/null || warn "failed to copy home template"
fi
mountpoint -q "/home/${VM_USER}" || mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs "/home/${VM_USER}" || warn "failed to mount tmpfs home"
cp -a /run/agentvm-home-template/. "/home/${VM_USER}/" 2>/dev/null || true
install -d -m 0755 -o "${VM_UID}" -g "${VM_GID}" /workspace /tmp/gitdirs
ln -sfn /workspace "/home/${VM_USER}/work"
chown -R "${VM_UID}:${VM_GID}" "/home/${VM_USER}" /workspace 2>/dev/null || true
hostname "${VM_HOSTNAME}" || warn "failed to set hostname"
ip link set lo up 2>/dev/null || true
ip link set eth0 up 2>/dev/null || true
AGENTVM_GATEWAY="\$(cmdline_value agentvm_gateway || true)"
AGENTVM_DNS="\$(cmdline_value agentvm_dns || true)"
if [ -n "\${AGENTVM_GATEWAY}" ]; then
    ip route replace default via "\${AGENTVM_GATEWAY}" dev eth0 2>/dev/null || true
fi
if [ -n "\${AGENTVM_DNS}" ]; then
    rm -f /etc/resolv.conf
    : >/etc/resolv.conf
    IFS=',' read -r -a dns_servers <<<"\${AGENTVM_DNS}"
    for dns_server in "\${dns_servers[@]}"; do
        [ -n "\${dns_server}" ] && printf 'nameserver %s\n' "\${dns_server}" >>/etc/resolv.conf
    done
fi
mkdir -p /run/sshd
install -d -m 0700 /run/ssh-hostkeys
[ -f /run/ssh-hostkeys/ssh_host_rsa_key ] || ssh-keygen -q -N '' -t rsa -f /run/ssh-hostkeys/ssh_host_rsa_key || warn "failed to generate rsa host key"
[ -f /run/ssh-hostkeys/ssh_host_ecdsa_key ] || ssh-keygen -q -N '' -t ecdsa -f /run/ssh-hostkeys/ssh_host_ecdsa_key || warn "failed to generate ecdsa host key"
[ -f /run/ssh-hostkeys/ssh_host_ed25519_key ] || ssh-keygen -q -N '' -t ed25519 -f /run/ssh-hostkeys/ssh_host_ed25519_key || warn "failed to generate ed25519 host key"
if /usr/sbin/sshd -t \
    -o HostKey=/run/ssh-hostkeys/ssh_host_rsa_key \
    -o HostKey=/run/ssh-hostkeys/ssh_host_ecdsa_key \
    -o HostKey=/run/ssh-hostkeys/ssh_host_ed25519_key; then
    /usr/sbin/sshd -D -e \
        -o HostKey=/run/ssh-hostkeys/ssh_host_rsa_key \
        -o HostKey=/run/ssh-hostkeys/ssh_host_ecdsa_key \
        -o HostKey=/run/ssh-hostkeys/ssh_host_ed25519_key &
else
    warn "sshd failed to start"
fi

cat /etc/motd || true
echo

if id -u "${VM_USER}" >/dev/null 2>&1; then
    export HOME="/home/${VM_USER}"
    export USER="${VM_USER}"
    export LOGNAME="${VM_USER}"
    export SHELL="/bin/bash"
    if [ -d /workspace ]; then
        cd /workspace
    elif [ -d "/home/${VM_USER}" ]; then
        cd "/home/${VM_USER}"
    fi
    if /usr/bin/setsid --ctty /usr/bin/setpriv \
        --reuid "${VM_UID}" \
        --regid "${VM_GID}" \
        --init-groups \
        /bin/bash -l; then
        exit 0
    fi
    echo "Warning: failed to switch to ${VM_USER}, falling back to root shell" >&2
fi

exec /usr/bin/setsid --ctty /bin/bash -l
EOF

sudo chmod +x "${ROOTFS_DIR}/init"
chroot_run "chown '${VM_USER}:${VM_USER}' /home/${VM_USER}/.bash_profile /home/${VM_USER}/.bashrc /workspace/README.txt"
if [ -d "${ROOTFS_DIR}/home/${VM_USER}/.ssh" ]; then
    chroot_run "chown -R '${VM_USER}:${VM_USER}' /home/${VM_USER}/.ssh"
fi

log "Verifying installed developer tooling"
chroot_run "git --version"
chroot_run "git lfs version"
chroot_run "gh --version | head -n1"
chroot_run "python --version"
chroot_run "python3 -m pip --version"
chroot_run "uv --version"
chroot_run "pytest --version"
chroot_run "mypy --version"
chroot_run "black --version"
chroot_run "ruff --version"
chroot_run "ipython --version"
chroot_run "rustup --version"
chroot_run "rustc --version"
chroot_run "cargo --version"
chroot_run "cargo clippy --version"
chroot_run "rustfmt --version"
chroot_run "rust-analyzer --version"
chroot_run "go version"
chroot_run "printf 'package main\n' >/tmp/gofmt-check.go && gofmt -l /tmp/gofmt-check.go >/dev/null && rm -f /tmp/gofmt-check.go"
chroot_run "gopls version"
chroot_run "dlv version | head -n1"
chroot_run "staticcheck -version"
chroot_run "node --version"
chroot_run "npm --version"
chroot_run "agentfs --version"
chroot_run "pi --version"

log "Cleaning package caches"
chroot_run "apt-get clean && rm -rf /var/lib/apt/lists/* /root/.npm /tmp/* /var/tmp/*"

log "Done. Rootfs created at ${ROOTFS_DIR}"
