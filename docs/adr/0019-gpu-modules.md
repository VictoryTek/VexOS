# 0019. GPU modules in core, switched by `gpu` and `display`

Status: accepted

## Context

vexos-nix had one module per GPU and a second, headless copy of each, picked by a host file per role and GPU. [ADR 0004](0004-composable-settings.md) replaced that matrix with the settings `gpu`, `nvidia.branch` and `display`. The three GPU families are one category with three values ([ADR 0006](0006-one-choice-per-category.md)): none of this adds a role, a flake input or a service category.

## Decision

- `core/gpu/` holds one module per family (`amd.nix`, `nvidia.nix`, `intel.nix`) and `base.nix` for what every family shares: Mesa, VA-API, VDPAU, Vulkan and codecs. Each module acts only when `vexos.gpu` names it.
- `vexos.display` is a bool, true by default. Each module reads it and drops what only a display needs: early loading of `amdgpu` and `i915`, LACT, the Intel 32-bit driver environment with iHD, NVIDIA kernel modesetting. What compute and transcoding need stays.
- `vexos.nvidia.branch` is `latest` (nixpkgs' stable driver branch) or `legacy_580`. The branch picks the driver package and the kernel module flavour together: `latest` uses the open modules (Turing or newer), `legacy_580` the closed ones (Maxwell, Pascal, Volta).
- The desktop role requires `display = true`. A role whose machines can run without a session sets its own rule.
- QEMU guests set `platform = qemu`; there is no GPU value for a VM, and VirtualBox is not supported.
- Selecting `gpu = nvidia` allows the unfree NVIDIA driver and its tools, and no other unfree package.

## Consequences

- A GPU is one value; a headless machine is `display = false`, not another module.
- The headless path is tested on the server role ([ADR 0028](0028-server-role.md)), by reading options and by building the `server-headless` and `server-headless-nvidia` fixtures.
- Hybrid graphics (PRIME) and per-GPU tuning are not covered and need their own settings later.

## Enforced by

`scripts/ci/check-fixtures.sh` requires a fixture for every `gpu` value. `scripts/ci/eval-systems.sh` evaluates the `desktop-amd`, `desktop-nvidia`, `desktop-nvidia-legacy` and `desktop-intel` fixtures.

CI and preflight both run `scripts/ci/eval-systems.sh`, which evaluates the `drvPath` of every `gpu-display-<gpu>` check. `lib/default.nix` generates one check per entry in `probes`. Evaluation fails if a display-only setting under test is present without a display or missing with one, or if a setting in `kept` is missing on a headless server.
