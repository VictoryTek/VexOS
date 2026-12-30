# vexctl, built from this repository (docs/adr/0008-vexctl-typed-cli.md).
# Without a binary cache (docs/adr/0009-ci-builds-and-tests.md) every machine
# that installs it compiles it.
{
  lib,
  curl,
  rustPlatform,
  clippy,
  rustfmt,
}:
let
  # What the installed CLI is built from. Every role installs it (core/vex.nix),
  # so a file added here can rebuild every role (docs/adr/0012-blast-radius-check.md).
  production = lib.fileset.unions [
    ./Cargo.toml
    ./Cargo.lock
    ./src
    ../schema/vexos.schema.json # embedded in the binary
  ];
  sources =
    fileset:
    lib.fileset.toSource {
      root = ../.;
      inherit fileset;
    };
  # The tests and lints also read fixtures, profiles and the wrapper flake.
  testSrc = sources (
    lib.fileset.unions [
      production
      ./output.schema.json
      ./tests
      ../tests/fixtures
      ../tests/schema-invalid
      ../tests/state-invalid
      ../profiles
      ../template/flake.nix
    ]
  );
  common = {
    pname = "vexctl";
    version = "0.1.0";
    src = sources production;
    sourceRoot = "source/vexctl";
    cargoLock.lockFile = ./Cargo.lock;
    meta = {
      description = "Typed CLI for the VexOS host state file";
      mainProgram = "vexctl";
    };
  };
in
{
  package = rustPlatform.buildRustPackage (common // { doCheck = false; });

  # `cargo test` runs in the check phase. The update tests read a release list
  # from a file with curl.
  test = rustPlatform.buildRustPackage (
    common
    // {
      pname = "vexctl-test";
      src = testSrc;
      nativeCheckInputs = [ curl ];
    }
  );

  # rustfmt and clippy over the same sources; the output is an empty marker.
  lint = rustPlatform.buildRustPackage (
    common
    // {
      pname = "vexctl-lint";
      src = testSrc;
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
