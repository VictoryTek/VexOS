# Releasing

Hosts move only to a **published stable release**: a GitHub release, neither draft nor prerelease, tagged `vN.N.N`. `scripts/install.sh`, `vexctl update`, `vexctl update-all` and their `--check` mode all apply this rule and take the highest version number. A tag without a published release, pending or failed, is invisible to them. When the release list cannot be read or holds no eligible release, they stop and change nothing. They never move a host to a lower version: a host pinned above the newest eligible release (its release was withdrawn) stops too.

## Publish

1. `scripts/release.sh X.Y.Z`, then merge the result through a pull request.
2. `git tag vX.Y.Z <merge commit> && git push origin vX.Y.Z`.
3. The release workflow (`.github/workflows/release.yml`) checks the tag against the version, runs all of CI including the VM tests, and only then publishes the release. Do not create the release by hand: that skips the verification.
4. After it is published, point `tests/vm/previous-release.json` at the new tag (its `tag`, `rev` and `narHash`). `scripts/ci/check-release.sh` fails on the next version bump when this was not done.

## Recover

- **The workflow failed before publishing.** No host sees the tag. For a failure that has nothing to do with the code (runner, network), re-run the failed jobs. For a fault in the code, leave the tag as it is and release a higher patch version.
- **A published release is bad.** `gh release edit vX.Y.Z --prerelease` withdraws it: no host picks it from then on. Then release a higher patch version with the fix. Hosts already on the bad release are not downgraded, and their updates stop with a message until the fix is out; `vex rollback` returns one to its previous generation until the fix is out.
- **A release was withdrawn by mistake.** `gh release edit vX.Y.Z --prerelease=false` makes it eligible again.
- **Never move or reuse a release tag.** Hosts and their lock files name it.

## A failed update

`vexctl update` changes `flake.nix`, `flake.lock` and, across a state format change, `vexos.json` together, and keeps the previous three in `/etc/nixos/.before-update/`.

- **It stopped with an error before the system profile moved.** The previous files are back; nothing changed.
- **It stopped with an error after the profile moved.** The machine is on the new release and keeps the new files. Run `vex rebuild` to finish the activation, or roll back as below.
- **It was interrupted** (power loss, killed). `sudo vex rebuild` finishes it when the three files are already new. Otherwise put the previous ones back and run the update again: `sudo cp /etc/nixos/.before-update/* /etc/nixos/`.
- **After `vex rollback`** the previous system runs, but `/etc/nixos` still describes the new release: `vex rebuild` returns to it, and an older `vexctl` refuses a newer state file. To stay on the old release, copy the previous files back as above. They are the ones from before the last update that changed them; settings changed since then are lost with the copy.
