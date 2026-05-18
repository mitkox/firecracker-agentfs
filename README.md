# Firecracker + AgentFS Dev VM

This project runs a Firecracker microVM whose root filesystem is served from an AgentFS overlay over NFS.

This repository contains the build and launch scripts only. Generated artifacts such as `rootfs/`, `linux-amazon/`, `.agentfs/`, `kernel`, `vmlinux`, and temporary `vm_config.*.json` files are intentionally excluded from version control.

## The Stack

- Guest rootfs: Ubuntu 26.04 LTS `resolute`, built with `debootstrap` for the host Debian architecture by default
- Guest mirror: `archive.ubuntu.com` on `amd64`, `ports.ubuntu.com/ubuntu-ports` on `arm64`
- Guest kernel: Amazon Linux microVM kernel tag `microvm-kernel-6.1.167-27.319.amzn2023`
- Firecracker target: `v1.15.1` for the host architecture by default
- AgentFS target: `v0.6.4`
- Pi: npm package `@earendil-works/pi-coding-agent`, installed unattended
- Go: latest stable release from `go.dev` by default

## How It Works

1. `build-kernel.sh` clones the Amazon Linux kernel repo and builds the Firecracker kernel image.
2. `build-rootfs.sh` bootstraps an Ubuntu rootfs and installs developer tooling into it.
3. `firecracker.sh` creates or reuses an AgentFS overlay in `.agentfs/<agent-id>.db`.
4. `firecracker.sh` exports that overlay over NFS using the host `agentfs` binary.
5. Firecracker boots the VM with `root=/dev/nfs`, so the guest rootfs is the AgentFS-backed overlay.
6. The launcher sets up a TAP device plus outbound NAT so the guest can reach the internet.

The practical effect is:
- the guest starts from a reusable Ubuntu base image
- all guest filesystem changes are persisted into the AgentFS SQLite DB
- you can inspect changes later with `agentfs diff <agent-id>`

## Host Requirements

You need these on the host:
- Ubuntu 26.04 or another Linux host with `sudo`
- KVM / Firecracker support
- read/write access to `/dev/kvm`, usually by being in the `kvm` group
- `agentfs` installed on the host and available on `PATH`
- package install permissions for `apt`, `debootstrap`, TAP setup, and `iptables`

`build-rootfs.sh`, `build-kernel.sh`, and `firecracker.sh` all require `sudo`.
Before a long first build, prime sudo in your terminal so package installs and
TAP setup do not stop halfway through waiting for a password:

```bash
sudo -v
```

The launcher expects:
- host uplink interface detectable from `ip route show default`
- `iptables` available for NAT
- host architecture `x86_64`/`amd64` or `aarch64`/`arm64`

On AMD x86_64 hosts such as Strix Halo, make sure SVM/virtualization is enabled
in firmware. The launcher will try to load `kvm_amd` if `/dev/kvm` is missing.

If Firecracker reports `/dev/kvm` permission errors, add your user to the `kvm` group and start a new login session:

```bash
sudo usermod -aG kvm "$USER"
```

For an immediate one-session fix without logging out:

```bash
sudo setfacl -m "u:$USER:rw" /dev/kvm
```

## Host/Guest Boundary

Host-side:
- Firecracker process
- AgentFS NFS server
- TAP device and NAT rules
- AgentFS overlay DBs in `.agentfs/`

Guest-side:
- Ubuntu userspace
- developer tools
- `/home/dev` as tmpfs for user config/caches
- `/workspace` as the AgentFS-backed audited work area
- `sshd`
- outbound access to GitHub, npm, and Ubuntu mirrors through host NAT

## Guest Defaults

- hostname: `agentvm`
- user: `dev`
- password: `dev` by default, configurable with `VM_USER_PASSWORD`
- sudo: passwordless
- working directory after login: `/workspace`
- default VM size: `4` vCPU, `8192` MiB RAM
- default network:
  - host TAP device: `fc-tap0`
  - host TAP IP: `172.16.0.1`
  - guest IP: `172.16.0.2`
  - subnet: `172.16.0.0/24`
- default AgentFS NFS port: `11111`

## Guest Tooling

Base development tools:
- `git`, `git-lfs`, `gh`
- `ripgrep`, `fd`, `bat`, `jq`, `tmux`, `tree`, `htop`, `strace`
- `vim`, `neovim`, `nano`
- `curl`, `wget`, `rsync`, `zip`, `unzip`
- `clang`, `lld`, `llvm`, `cmake`, `ninja-build`, `gdb`, `pkg-config`
- `sqlite3`, `shellcheck`

Rust toolchain:
- `rustup`
- `cargo`
- `rustc`
- `clippy`
- `rustfmt`
- `rust-analyzer`

Go toolchain:
- `go`
- `gofmt`
- `gopls`
- `dlv`
- `staticcheck`

Python toolchain:
- `python3`
- `python3-dev`
- `pip`
- `pipx`
- `venv`
- `uv`
- `pytest`
- `mypy`
- `black`
- `ruff`
- `ipython`

Node / agent tooling:
- Node.js from NodeSource `20.x` by default
- `npm`
- `pi`
- guest `agentfs`
- `agentvm-netcheck`
- `agentvm-update-pi`

Pi is installed unattended with npm:

```bash
sudo npm install -g --no-fund --no-audit --progress=false @earendil-works/pi-coding-agent
```

To refresh Pi inside a running VM without rebuilding the rootfs:

```bash
sudo agentvm-update-pi
```

By default, `build-rootfs.sh` syncs host Pi config from `~/.pi` into the guest
user's `~/.pi`, excluding session history and npm cache directories. This
copies files such as `auth.json`, `models.json`, `settings.json`, prompts,
themes, skills, and keybindings.

After syncing, the guest `models.json` is normalized for VM networking: Pi uses
`mitko-fast` at `http://172.16.0.1:8000/v1` and `mitko-big` at
`http://172.16.0.1:8001/v1`. DeepSeek is intentionally not written or enabled
inside the guest.

Relevant development libraries installed in the guest:
- `libssl-dev`
- `libsqlite3-dev`
- `libffi-dev`
- `libclang-dev`
- `libxml2-dev`
- `libxmlsec1-dev`
- `libyaml-dev`
- `libbz2-dev`
- `liblzma-dev`
- `libreadline-dev`
- `libgdbm-dev`
- `libncurses5-dev`
- `libncursesw5-dev`

## Build

Single command for first-time setup and launch:

```bash
cd /home/mitko/dev/firecracker-agentfs
chmod +x run.sh build-kernel.sh build-rootfs.sh firecracker.sh
./run.sh
```

`run.sh`:
- builds the kernel if it is missing
- builds the rootfs if it is missing
- starts Firecracker with AgentFS

After kernel config changes, force a kernel rebuild:

```bash
./run.sh --build-kernel
```

After rootfs changes like SSH setup, force a rootfs rebuild too:

```bash
RESET_AGENTFS=1 ./run.sh --build-all my-agent
```

If you want the explicit manual steps instead:

```bash
cd /home/mitko/dev/firecracker-agentfs
chmod +x build-kernel.sh build-rootfs.sh firecracker.sh
./build-kernel.sh
./build-rootfs.sh
```

What those scripts do:
- `build-kernel.sh` installs host build deps with `apt`, clones the Amazon Linux kernel, enables Firecracker/NFS/dev-friendly kernel options, builds `vmlinux` on x86_64 or `arch/arm64/boot/Image` on arm64, and updates the `./kernel` symlink
- if `linux-amazon/` already exists and is clean, `build-kernel.sh` will switch it to the requested `KERNEL_TAG` automatically
- `build-rootfs.sh` installs host-side bootstrap deps, recreates `./rootfs`, bootstraps Ubuntu `resolute`, installs guest packages, Rust, Go, Python tools, Pi, and guest AgentFS, verifies the toolchain commands, then writes `/init` and guest profile files

If an older or stale base already exists, `run.sh` auto-rebuilds the rootfs when
the expected Ubuntu release, unattended Pi package, synced Pi config fingerprint,
managed SSH login stamp, or tmpfs runtime-home stamp does not match
`rootfs/etc/agentvm-release`.

## Run

```bash
./run.sh
```

or directly:

```bash
./firecracker.sh
```

Use a custom AgentFS overlay id:

```bash
./run.sh my-agent
```

or:

```bash
./firecracker.sh my-agent
```

If the base rootfs changed and you want to recreate the overlay for an existing id:

```bash
RESET_AGENTFS=1 ./run.sh my-agent
```

or:

```bash
RESET_AGENTFS=1 ./firecracker.sh my-agent
```

Stop the VM with `Ctrl+C`.

## Connecting To The VM

Serial console:

```bash
./run.sh
```

If the guest boots successfully, you should land directly in an interactive shell as `dev` in the same terminal.

SSH from the host:

```bash
./login.sh
```

`login.sh` uses the managed key at `.agentfs/dev_ed25519` by default. If you use
manual SSH and are prompted for a password, the default password is:

```text
dev
```

The VM must already be running in another terminal:

```bash
./run.sh
```

You can also run one command inside the VM:

```bash
./login.sh -- go version
./login.sh -- gh --version
```

Manual SSH still works:

```bash
ssh dev@172.16.0.2
```

To use a different password:

```bash
VM_USER_PASSWORD='something-better' ./build-rootfs.sh
RESET_AGENTFS=1 ./run.sh --build-rootfs my-agent
```

If host SSH public keys exist in `~/.ssh/*.pub` at rootfs build time, they are copied into the guest user's `authorized_keys`.
The rootfs build also creates `.agentfs/<user>_ed25519`, adds its public key to the guest, and `login.sh` uses that key automatically.

## Reaching Host Localhost Services

Guest `127.0.0.1` is the VM itself, not the host. To reach host services that are bound only to host localhost, connect from the VM to the host TAP IP instead:

```text
172.16.0.1:8000-8010
```

By default, `firecracker.sh` forwards guest TCP connections to `172.16.0.1:8000-8010` into host `127.0.0.1:8000-8010`.

Examples from inside the VM:

```bash
curl http://172.16.0.1:8000
curl http://172.16.0.1:8010
```

To change or disable that forwarding:

```bash
HOST_LOOPBACK_PORTS=3000,5173 ./run.sh
HOST_LOOPBACK_PORTS= ./run.sh
```

## Guest Internet And Packages

The launcher enables host NAT for the VM subnet and passes explicit guest DNS/default-route settings through the kernel command line. The default DNS servers are `1.1.1.1` and `8.8.8.8`.

Start the VM:

```bash
sudo setfacl -m "u:$USER:rw" /dev/kvm
RESET_AGENTFS=1 ./run.sh --build-rootfs
```

In another terminal:

```bash
./login.sh
agentvm-netcheck --apt
```

Or run the complete host plus guest validation:

```bash
./validate.sh --guest --apt
```

Install packages normally from inside the VM:

```bash
sudo apt-get update
sudo apt-get install -y <package>
npm install -g <package>
cargo install <crate>
go install <module>@latest
uv tool install <package>
```

Clone repositories directly in the default working directory:

```bash
cd /workspace
git clone <repo>
```

`/workspace` stays on AgentFS so writes are auditable with `agentfs diff`.
The guest `git` wrapper automatically stores `.git` metadata for clones under
`/workspace` in `/tmp/gitdirs`, avoiding NFS fsync/object-file issues while
keeping source files in the audited worktree.

If DNS needs to use your network's resolver:

```bash
GUEST_DNS=9.9.9.9,1.1.1.1 ./run.sh
```

## Persistence Model

- Base image: `./rootfs`
- Overlay DB: `.agentfs/<agent-id>.db`
- Base stamp: `.agentfs/<agent-id>.base-stamp`

Use this from the host to inspect audited workspace and filesystem changes:

```bash
agentfs diff <agent-id>
```

The launcher hashes `rootfs/etc/agentvm-release` and refuses to silently reuse an overlay against a changed base rootfs. If the base image changed, either:
- use a new agent id, or
- run with `RESET_AGENTFS=1`

## Runtime Notes

- `vm_config.json` is not checked in anymore; it is generated as a temporary file at launch time.
- If the host `firecracker` binary is missing or on the wrong version, `firecracker.sh` downloads `v1.15.1` into `./bin/`.
- On `x86_64` hosts the launcher downloads the x86_64 Firecracker artifact; on `aarch64` hosts it downloads the aarch64 artifact.
- The host `agentfs` binary is not auto-installed by the launcher. Install it yourself first.
- The launcher warns if the host `agentfs` version does not match the expected target version.
- The guest rootfs is served from AgentFS over NFSv3.
- `firecracker.sh` kills stale AgentFS NFS exports on the configured bind/port before starting a new one.
- Guest boot logs are visible by default. To suppress them, use `GUEST_KERNEL_QUIET=1`.
- The guest shell is started under `setsid --ctty` so it can claim the Firecracker serial console as its controlling TTY.

## Useful Overrides

Build-time:

```bash
./run.sh --build-all
./run.sh --build-rootfs
RESET_AGENTFS=1 ./run.sh --build-rootfs my-agent
NODE_MAJOR=20 ./build-rootfs.sh
PI_NPM_PACKAGE=@earendil-works/pi-coding-agent ./build-rootfs.sh
HOST_PI_DIR="$HOME/.pi" SYNC_HOST_PI_CONFIG=1 ./build-rootfs.sh
PI_MODEL_HOST=172.16.0.1 PI_FAST_PORT=8000 PI_BIG_PORT=8001 ./build-rootfs.sh
ROOTFS_RELEASE=resolute ./build-rootfs.sh
ROOTFS_DNS="1.1.1.1 8.8.8.8" ./build-rootfs.sh
RUST_TOOLCHAIN=stable ./build-rootfs.sh
GO_VERSION=latest ./build-rootfs.sh
VM_USER=dev VM_USER_PASSWORD=dev VM_HOSTNAME=agentvm ./build-rootfs.sh
VM_SSH_KEY_PATH=.agentfs/dev_ed25519 ./build-rootfs.sh
ROOTFS_ARCH=arm64 ./build-rootfs.sh
KERNEL_TAG=microvm-kernel-6.1.167-27.319.amzn2023 ./build-kernel.sh
KERNEL_ARCH=arm64 ./build-kernel.sh
```

Run-time:

```bash
VM_VCPUS=4 VM_MEM_MIB=4096 ./firecracker.sh
HOST_IFACE=wlp194s0 ./firecracker.sh
TAP_DEV=fc-tap1 HOST_TAP_IP=172.16.1.1 HOST_TAP_CIDR=172.16.1.1/24 VM_IP=172.16.1.2 VM_SUBNET=172.16.1.0/24 ./firecracker.sh
NFS_PORT=11112 ./firecracker.sh
GUEST_KERNEL_QUIET=1 ./firecracker.sh
GUEST_DNS=9.9.9.9,1.1.1.1 ./firecracker.sh
```

Available environment knobs used by the scripts:
- `build-rootfs.sh`
  - `ROOTFS_DIR`
  - `ROOTFS_RELEASE`
  - `ROOTFS_MIRROR`
  - `ROOTFS_ARCH`
  - `VM_USER`
  - `VM_USER_PASSWORD`
  - `VM_HOSTNAME`
  - `NODE_MAJOR`
  - `PI_NPM_PACKAGE`
  - `RUST_TOOLCHAIN`
  - `GO_VERSION`
  - `EXTRA_APT_PACKAGES`
  - `EXTRA_NPM_PACKAGES`
  - `HOST_SSH_DIR`
  - `HOST_PI_DIR`
  - `SYNC_HOST_PI_CONFIG`
  - `PI_MODEL_HOST`
  - `PI_FAST_PORT`
  - `PI_BIG_PORT`
  - `VM_SSH_KEY_PATH`
  - `ROOTFS_DNS`
- `run.sh`
  - `BUILD_KERNEL_MODE`
  - `BUILD_ROOTFS_MODE`
  - `PI_NPM_PACKAGE`
  - `SYNC_HOST_PI_CONFIG`
  - `PI_MODEL_HOST`
  - `PI_FAST_PORT`
  - `PI_BIG_PORT`
- `build-kernel.sh`
  - `KERNEL_DIR`
  - `KERNEL_TAG`
  - `KERNEL_ARCH`
- `firecracker.sh`
  - `ROOTFS_DIR`
  - `KERNEL_PATH`
  - `LOCAL_BIN_DIR`
  - `FIRECRACKER_VERSION`
  - `FIRECRACKER_ARCH`
  - `AGENTFS_VERSION`
  - `FIRECRACKER_BIN`
  - `AGENTFS_BIN`
  - `TAP_DEV`
  - `HOST_TAP_IP`
  - `HOST_TAP_CIDR`
  - `VM_IP`
  - `VM_SUBNET`
  - `HOST_IFACE`
  - `NFS_PORT`
  - `HOST_LOOPBACK_PORTS`
  - `GUEST_DNS`
  - `VM_HOSTNAME`
  - `VM_VCPUS`
  - `VM_MEM_MIB`
  - `FIRECRACKER_LOG_LEVEL`
  - `RESET_AGENTFS`
  - `GUEST_KERNEL_LOGLEVEL`
  - `GUEST_KERNEL_QUIET`

## Inspecting Changes

```bash
agentfs diff <agent-id>
```

You can also inspect the AgentFS database directly from `.agentfs/` if needed.
