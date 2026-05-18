# Agent Instructions

This repository manages a Firecracker microVM with an AgentFS-backed Ubuntu
26.04 guest root filesystem.

## Default Workflow

1. Inspect the current tree with `git status --short`.
2. Build or refresh the VM with `RESET_AGENTFS=1 ./run.sh --build-all <agent-id>` when kernel or rootfs behavior changes.
3. For rootfs-only changes, use `RESET_AGENTFS=1 ./run.sh --build-rootfs <agent-id>`.
4. Keep the VM running in one terminal, then validate from another terminal with `./validate.sh --guest --apt`.
5. Use `./login.sh -- <command>` for guest checks and `./login.sh` for an interactive guest shell.

## Important Defaults

- Guest OS: Ubuntu 26.04 LTS, debootstrap series `resolute`.
- Supported host architectures: `x86_64`/`amd64` and `aarch64`/`arm64`.
- Host KVM access is required through `/dev/kvm`.
- Guest IP: `172.16.0.2`.
- Host TAP gateway: `172.16.0.1`.
- Runtime home: `/home/dev` is tmpfs for user config and caches.
- Audited workspace: `/workspace` stays on AgentFS/NFS, and the login shell starts there.
- Guest DNS: `1.1.1.1,8.8.8.8` by default.
- Managed login key: `.agentfs/<user>_ed25519`, used automatically by `login.sh`.
- Pi is installed unattended with `npm install -g @earendil-works/pi-coding-agent`.
- Host Pi config from `~/.pi` is synced into the guest by default, excluding session history and npm caches.
- Guest Pi models are normalized to `mitko-fast` on `172.16.0.1:8000` and `mitko-big` on `172.16.0.1:8001`; DeepSeek must not be enabled in the guest.
- AgentFS NFS port: `11111`.
- Default guest user/password: `dev`/`dev`.

## Validation Expectations

Before handing off VM changes, run:

```bash
bash -n build-kernel.sh build-rootfs.sh firecracker.sh login.sh run.sh validate.sh
./validate.sh
```

When a VM can be booted on the host, also run:

```bash
./validate.sh --guest --apt
```

Inside the guest, `agentvm-netcheck` must pass DNS, public IP, HTTPS, npm
registry, and optionally apt update checks.

## Guardrails

- Do not commit generated artifacts: `rootfs/`, `linux-amazon/`, `.agentfs/`,
  `kernel`, `vmlinux`, `bin/`, or `vm_config.*.json`.
- Do not silently reuse an AgentFS overlay after changing the base rootfs. Use
  `RESET_AGENTFS=1` or a new agent id.
- Clone repositories in `/workspace`; the guest `git` wrapper stores Git
  metadata on tmpfs while keeping worktree files in AgentFS for auditability.
- Preserve x86_64 and arm64 host support when changing downloads or build logic.
- Prefer scriptable validation over manual-only README instructions.
