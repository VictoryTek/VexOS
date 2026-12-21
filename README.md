# VexOS

Hardware-agnostic NixOS distribution. Successor to [vexos-nix](https://github.com/VictoryTek/vexos-nix), rebuilt from scratch.

## Install

From a NixOS live ISO (erases the disk you choose) or on an installed NixOS:

```sh
curl -fsSL https://raw.githubusercontent.com/VictoryTek/VexOS/main/scripts/install.sh | sudo bash
```

It asks for the role, disk, host name, user, password, locale and time zone. For an unattended install give every answer as a flag and add `--yes`; the flags go after `bash -s --`, and `--help` lists them.

Work in progress: the first release is not tagged yet, so the installer cannot find a release to run.

## Options

Every `vexos.json` option is listed in [docs/options.md](docs/options.md).
