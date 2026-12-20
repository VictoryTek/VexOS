# vexctl, built from this repository (docs/adr/0008-vexctl-typed-cli.md).
# Without a binary cache (docs/adr/0009-ci-builds-and-tests.md) every machine
# that installs it compiles it.
{
  lib,
  git,
  rustPlatform,
  clippy,
  rustfmt,
}:
let
  # The crate embeds the generated schema and its tests read the fixtures, so
  # the source carries those next to the crate.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./output.schema.json
      ./src
      ./tests
      ../schema/vexos.schema.json
      ../tests/fixtures
      ../tests/schema-invalid
      ../profiles
      ../template/flake.nix
    ];
  };
  common = {
    pname = "vexctl";
    version = "0.1.0";
    inherit src;
    sourceRoot = "source/vexctl";
    cargoLock.lockFile = ./Cargo.lock;
    meta = {
      description = "Typed CLI for the VexOS host state file";
      mainProgram = "vexctl";
    };
  };
in
{
  # `cargo test` runs in the check phase of the normal build.
  # The update tests build a git repository of release tags.
  package = rustPlatform.buildRustPackage (common // { nativeCheckInputs = [ git ]; });

  # rustfmt and clippy over the same sources; the output is an empty marker.
  lint = rustPlatform.buildRustPackage (
    common
    // {
      pname = "vexctl-lint";
      nativeBuildInputs = [
        clippy
        rustfmt
      ];
      doCheck = false;
      buildPhase = ''
        cargo fmt --check
        cargo clippy --offline --all-targets --release -- -D warnings
      '';
      installPhase = "touch $out";
    }
  );
}
