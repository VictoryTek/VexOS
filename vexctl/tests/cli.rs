//! End-to-end tests: run the vexctl binary against copies of the repo's
//! fixtures and invalid files.

use serde_json::Value;
use std::{
    fs,
    path::{Path, PathBuf},
    process::{Command, Output},
};

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("..")
}

fn files(dir: &str) -> Vec<PathBuf> {
    let root = repo().join(dir);
    let mut out = vec![];
    for entry in fs::read_dir(&root).unwrap() {
        let p = entry.unwrap().path();
        if p.is_dir() {
            out.push(p.join("vexos.json"));
        } else if p.extension().is_some_and(|e| e == "json") {
            out.push(p);
        }
    }
    out.sort();
    assert!(!out.is_empty(), "no files under {dir}");
    out
}

fn vexctl(file: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_vexctl"))
        .arg("--file")
        .arg(file)
        .args(args)
        .output()
        .unwrap()
}

/// A temp copy of the qemu fixture.
fn fixture() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let f = dir.path().join("vexos.json");
    fs::copy(repo().join("tests/fixtures/desktop-qemu/vexos.json"), &f).unwrap();
    // Copies of files from the Nix store are read-only.
    fs::set_permissions(&f, std::os::unix::fs::PermissionsExt::from_mode(0o644)).unwrap();
    (dir, f)
}

fn json_out(o: &Output) -> Value {
    let v: Value = serde_json::from_slice(&o.stdout).expect("stdout is one JSON object");
    assert_valid_output(&v);
    v
}

/// Every `--json` output matches the committed output schema.
fn assert_valid_output(v: &Value) {
    let schema: Value = serde_json::from_str(include_str!("../output.schema.json")).unwrap();
    let validator = jsonschema::validator_for(&schema).unwrap();
    let errors: Vec<String> = validator.iter_errors(v).map(|e| e.to_string()).collect();
    assert!(
        errors.is_empty(),
        "output {v} breaks output.schema.json: {errors:?}"
    );
}

#[test]
fn every_fixture_validates() {
    for f in files("tests/fixtures") {
        let o = vexctl(&f, &["validate"]);
        assert!(o.status.success(), "{} should validate", f.display());
    }
}

#[test]
fn every_invalid_file_fails_with_a_path() {
    // tests/state-invalid/ holds what JSON Schema cannot express.
    let cases = [files("tests/schema-invalid"), files("tests/state-invalid")].concat();
    for f in cases {
        let o = vexctl(&f, &["validate", "--json"]);
        assert_eq!(o.status.code(), Some(1), "{} should fail", f.display());
        let v = json_out(&o);
        assert_eq!(v["ok"], false);
        assert!(!v["errors"].as_array().unwrap().is_empty());
    }
}

#[test]
fn get_prints_values() {
    let (_d, f) = fixture();
    let o = vexctl(&f, &["get", "hostName"]);
    assert_eq!(String::from_utf8_lossy(&o.stdout), "vexos-vm\n");
    let o = vexctl(&f, &["get", "user.name", "--json"]);
    let v = json_out(&o);
    assert_eq!(
        (v["ok"].clone(), v["value"].clone()),
        (true.into(), "vex".into())
    );
    let o = vexctl(&f, &["get", "boot.loader", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(json_out(&o)["ok"], false);
}

#[test]
fn set_and_unset_round_trip() {
    let (_d, f) = fixture();
    let o = vexctl(&f, &["set", "kernel", "latest", "--json"]);
    assert!(o.status.success());
    assert_eq!(json_out(&o)["changed"], true);
    assert_eq!(
        String::from_utf8_lossy(&vexctl(&f, &["get", "kernel"]).stdout),
        "latest\n"
    );

    let o = vexctl(&f, &["set", "kernel", "latest", "--json"]);
    assert_eq!(json_out(&o)["changed"], false);

    let o = vexctl(&f, &["unset", "kernel", "--json"]);
    assert_eq!(json_out(&o)["changed"], true);
    assert_eq!(vexctl(&f, &["get", "kernel"]).status.code(), Some(1));
    assert!(vexctl(&f, &["validate"]).status.success());
}

#[test]
fn set_parses_json_values() {
    let (_d, f) = fixture();
    let o = vexctl(&f, &["set", "user.sshKeys", r#"["ssh-ed25519 AAAA k"]"#]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    assert!(vexctl(&f, &["validate"]).status.success());
}

#[test]
fn set_keeps_key_order() {
    let (_d, f) = fixture();
    vexctl(&f, &["set", "hostName", "other"]);
    let v: Value = serde_json::from_str(&fs::read_to_string(&f).unwrap()).unwrap();
    let keys: Vec<&String> = v.as_object().unwrap().keys().collect();
    assert_eq!(
        keys[..4],
        ["$schema", "version", "stateVersion", "hostName"]
    );
}

#[test]
fn invalid_set_writes_nothing() {
    let (_d, f) = fixture();
    let before = fs::read(&f).unwrap();
    for (key, value) in [
        ("hostName", "Not_Valid"),
        ("kernel", "rolling"),
        ("boot.loader", "grub"),   // grub needs bios
        ("boot.firmware", "bios"), // bios needs a device
        ("colour", "red"),
    ] {
        let o = vexctl(&f, &["set", key, value]);
        assert_eq!(o.status.code(), Some(1), "set {key} {value}");
        assert_eq!(
            fs::read(&f).unwrap(),
            before,
            "set {key} {value} changed the file"
        );
    }
}

#[test]
fn a_setting_nix_refuses_writes_nothing() {
    let (_d, f) = fixture();
    let o = vexctl(&f, &["set", "print3d.enable", "true"]);
    assert_eq!(o.status.code(), Some(0), "set print3d.enable");
    let before = fs::read(&f).unwrap();
    let shares = |second: &str| {
        format!(
            r#"[{{"type":"nfs","server":"nas","export":"/x","mountPoint":"/mnt/x","gid":1}},{second}]"#
        )
    };
    let duplicate = shares(r#"{"type":"nfs","server":"b","export":"/y","mountPoint":"/mnt/x"}"#);
    let gids = shares(r#"{"type":"nfs","server":"b","export":"/y","mountPoint":"/mnt/y","gid":2}"#);
    for (key, value, says) in [
        ("display", "false", "need a display"),
        ("flatpak.enable", "false", "needs flatpak.enable on"),
        ("locale", "de_DE", "glibc supports"),
        ("locale", "en_US.utf8", "glibc supports"),
        ("user.name", "root", "NixOS account"),
        ("user.name", "sshd", "NixOS account"),
        ("user", r#"{"name":"nobody"}"#, "NixOS account"),
        ("hardware.asus.enable", "true", "QEMU guest"),
        (
            "storage.remote",
            r#"[{"type":"cifs","server":"nas","export":"x","mountPoint":"/mnt/x"}]"#,
            "credentialsFile",
        ),
        ("storage.remote", &duplicate, "same mountPoint"),
        ("storage.remote", &gids, "one local group"),
    ] {
        let o = vexctl(&f, &["set", key, value, "--json"]);
        assert_eq!(o.status.code(), Some(1), "set {key} {value}");
        let errors = json_out(&o)["errors"].to_string();
        assert!(errors.contains(says), "set {key} {value}: {errors}");
        assert_eq!(fs::read(&f).unwrap(), before, "set {key} {value}");
    }
}

#[test]
fn a_command_that_changes_nothing_still_refuses_an_invalid_file() {
    let (_d, f) = fixture();
    let mut doc = state_of(&f);
    doc["user"]["name"] = "root".into();
    fs::write(&f, doc.to_string()).unwrap();
    let before = fs::read(&f).unwrap();
    for args in [
        &["unset", "kernel"][..],
        &["static-ip", "remove"],
        &["remote-storage", "detach", "/mnt/none"],
    ] {
        assert_eq!(vexctl(&f, args).status.code(), Some(1), "{args:?}");
    }
    assert_eq!(fs::read(&f).unwrap(), before);
}

#[test]
fn immutable_keys_are_refused() {
    let (_d, f) = fixture();
    let before = fs::read(&f).unwrap();
    for key in ["version", "$schema", "stateVersion", "role"] {
        assert_eq!(
            vexctl(&f, &["set", key, "x"]).status.code(),
            Some(1),
            "set {key}"
        );
        assert_eq!(
            vexctl(&f, &["unset", key]).status.code(),
            Some(1),
            "unset {key}"
        );
    }
    assert_eq!(fs::read(&f).unwrap(), before);
}

#[test]
fn unset_that_breaks_the_file_writes_nothing() {
    let (_d, f) = fixture();
    let before = fs::read(&f).unwrap();
    assert_eq!(vexctl(&f, &["unset", "user.name"]).status.code(), Some(1));
    assert_eq!(fs::read(&f).unwrap(), before);
}

#[test]
fn missing_and_malformed_files_fail() {
    let dir = tempfile::tempdir().unwrap();
    let missing = dir.path().join("nope.json");
    let o = vexctl(&missing, &["validate", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(json_out(&o)["ok"], false);

    let bad = dir.path().join("bad.json");
    fs::write(&bad, "{ not json").unwrap();
    assert_eq!(vexctl(&bad, &["validate"]).status.code(), Some(1));
}

#[test]
fn migrate_at_current_version_is_a_no_op() {
    let (_d, f) = fixture();
    let before = fs::read(&f).unwrap();
    let o = vexctl(&f, &["migrate", "--json"]);
    assert!(o.status.success());
    let v = json_out(&o);
    assert_eq!(
        (v["migrated"].clone(), v["from"].clone(), v["to"].clone()),
        (false.into(), 2.into(), 2.into())
    );
    assert_eq!(fs::read(&f).unwrap(), before);
    assert!(vexctl(&f, &["migrate", "--check"]).status.success());
}

#[test]
fn migrate_refuses_unknown_versions() {
    let (_d, f) = fixture();
    for version in ["99", "0", "\"1\""] {
        let doc = fs::read_to_string(&f).unwrap();
        let v: Value = serde_json::from_str(&doc).unwrap();
        let mut v = v;
        v["version"] = serde_json::from_str(version).unwrap();
        let bad = f.with_file_name("other.json");
        fs::write(&bad, v.to_string()).unwrap();
        let o = vexctl(&bad, &["migrate"]);
        assert_eq!(o.status.code(), Some(1), "version {version}");
        assert_eq!(fs::read_to_string(&bad).unwrap(), v.to_string());
    }
}

/// ADR 0003: each format change ships a migration and a test of it. For every
/// `tests/migrations/v<N>/in.json` the CLI must produce `out.json`.
#[test]
fn recorded_migrations_produce_their_expected_output() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/migrations");
    let Ok(entries) = fs::read_dir(&dir) else {
        return;
    };
    for entry in entries {
        let case = entry.unwrap().path();
        let tmp = tempfile::tempdir().unwrap();
        let f = tmp.path().join("vexos.json");
        fs::copy(case.join("in.json"), &f).unwrap();
        let o = vexctl(&f, &["migrate"]);
        assert!(
            o.status.success(),
            "{}: {}",
            case.display(),
            String::from_utf8_lossy(&o.stderr)
        );
        let got: Value = serde_json::from_str(&fs::read_to_string(&f).unwrap()).unwrap();
        let want: Value =
            serde_json::from_str(&fs::read_to_string(case.join("out.json")).unwrap()).unwrap();
        assert_eq!(got, want, "{}", case.display());
    }
}

#[test]
fn every_step_has_a_recorded_migration_case() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/migrations");
    let current: u64 = {
        let schema: Value =
            serde_json::from_str(include_str!("../../schema/vexos.schema.json")).unwrap();
        schema["properties"]["version"]["const"].as_u64().unwrap()
    };
    for n in 1..current {
        let case = dir.join(format!("v{n}"));
        assert!(
            case.join("in.json").is_file() && case.join("out.json").is_file(),
            "version {} has no migration test: add {}/in.json and out.json",
            n + 1,
            case.display()
        );
    }
}

#[test]
fn migrate_check_refuses_a_file_newer_than_vexctl() {
    let (_d, f) = fixture();
    vexctl_raw_version(&f, 99);
    for args in [&["migrate"][..], &["migrate", "--check"][..]] {
        assert_eq!(vexctl(&f, args).status.code(), Some(1), "{args:?}");
    }
}

fn vexctl_raw_version(f: &Path, version: u64) {
    let mut v: Value = serde_json::from_str(&fs::read_to_string(f).unwrap()).unwrap();
    v["version"] = version.into();
    fs::write(f, v.to_string()).unwrap();
}

#[test]
fn failed_set_reports_each_problem_with_its_path() {
    let (_d, f) = fixture();
    // grub on uefi: two schema problems at different places
    let o = vexctl(&f, &["set", "boot.loader", "grub", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    let v = json_out(&o);
    let errors = v["errors"].as_array().unwrap();
    assert!(
        errors
            .iter()
            .all(|e| e["path"].as_str().is_some_and(|p| p.starts_with("/boot"))),
        "{v}"
    );
}

#[test]
fn write_replaces_the_target_of_a_symlink() {
    let (d, f) = fixture();
    let link = d.path().join("link.json");
    std::os::unix::fs::symlink(&f, &link).unwrap();
    assert!(vexctl(&link, &["set", "kernel", "latest"]).status.success());
    assert!(fs::symlink_metadata(&link)
        .unwrap()
        .file_type()
        .is_symlink());
    assert_eq!(
        String::from_utf8_lossy(&vexctl(&f, &["get", "kernel"]).stdout),
        "latest\n"
    );
}

#[test]
fn set_to_the_same_value_leaves_the_file_untouched() {
    let (_d, f) = fixture();
    let before = fs::read(&f).unwrap(); // the fixture is hand-formatted
    assert!(vexctl(&f, &["set", "hostName", "vexos-vm"])
        .status
        .success());
    assert_eq!(fs::read(&f).unwrap(), before);
}

/// A profile directory with generations `gens`, the system profile on `current`,
/// and a running system. `managers[n]` names the display manager unit of
/// generation n (None: headless); `running` is the running system's.
struct Host {
    dir: tempfile::TempDir,
}

impl Host {
    fn new(gens: &[u64], current: u64, managers: &[(u64, &str)], running: Option<&str>) -> Host {
        use std::os::unix::fs::symlink;
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let build = |name: &str, unit: Option<&str>| {
            let top = root.join(name);
            let systemd = top.join("etc/systemd/system");
            fs::create_dir_all(&systemd).unwrap();
            if let Some(u) = unit {
                let real = root.join("units").join(u);
                fs::create_dir_all(real.parent().unwrap()).unwrap();
                fs::write(&real, "").unwrap();
                symlink(&real, systemd.join("display-manager.service")).unwrap();
            }
        };
        fs::create_dir(root.join("profiles")).unwrap();
        for g in gens {
            let unit = managers.iter().find(|(n, _)| n == g).map(|(_, u)| *u);
            build(&format!("gen{g}"), unit);
            symlink(
                root.join(format!("gen{g}")),
                root.join(format!("profiles/system-{g}-link")),
            )
            .unwrap();
        }
        symlink(
            format!("system-{current}-link"),
            root.join("profiles/system"),
        )
        .unwrap();
        build("running", running);
        Host { dir }
    }

    fn run(&self, state: &Path, args: &[&str]) -> Output {
        let root = self.dir.path();
        Command::new(env!("CARGO_BIN_EXE_vexctl"))
            .arg("--file")
            .arg(state)
            .arg("--profile-dir")
            .arg(root.join("profiles"))
            .arg("--current-system")
            .arg(root.join("running"))
            .arg("--flake")
            .arg(root)
            .args(args)
            .output()
            .unwrap()
    }
}

fn steps(v: &Value) -> Vec<String> {
    v["steps"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| {
            s.as_array()
                .unwrap()
                .iter()
                .map(|p| p.as_str().unwrap())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .collect()
}

#[test]
fn status_reports_role_release_and_generation() {
    let (_d, f) = fixture();
    let host = Host::new(&[1, 2], 2, &[], None);
    fs::write(
        host.dir.path().join("flake.lock"),
        r#"{"nodes":{"vexos":{"original":{"ref":"v0.1.0"}}}}"#,
    )
    .unwrap();
    let v = json_out(&host.run(&f, &["status", "--json"]));
    assert_eq!(v["role"], "desktop");
    assert_eq!(v["hostName"], "vexos-vm");
    assert_eq!(v["platform"], "qemu");
    assert_eq!(v["release"], "v0.1.0");
    assert_eq!(v["generation"], 2);
}

#[test]
fn rollback_to_the_same_session_switches_live() {
    let (_d, f) = fixture();
    let host = Host::new(
        &[1, 2],
        2,
        &[(1, "gdm.service"), (2, "gdm.service")],
        Some("gdm.service"),
    );
    let o = host.run(&f, &["rollback", "--dry-run", "--json"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let v = json_out(&o);
    assert_eq!(v["generation"], 1);
    assert_eq!(v["activation"], "switch");
    assert_eq!(v["rebootRequired"], false);
    let steps = steps(&v);
    assert!(steps[0].ends_with("--switch-generation 1"), "{steps:?}");
    assert!(
        steps[1].ends_with("system-1-link/bin/switch-to-configuration switch"),
        "{steps:?}"
    );
}

#[test]
fn rollback_across_a_display_manager_change_waits_for_boot() {
    let (_d, f) = fixture();
    let host = Host::new(
        &[1, 2],
        2,
        &[(1, "greetd.service"), (2, "gdm.service")],
        Some("gdm.service"),
    );
    let v = json_out(&host.run(&f, &["rollback", "--dry-run", "--json"]));
    assert_eq!(v["activation"], "boot");
    assert_eq!(v["rebootRequired"], true);
    assert!(steps(&v)[1].ends_with("switch-to-configuration boot"));
}

#[test]
fn rollforward_goes_to_the_next_generation_and_headless_changes_wait_for_boot() {
    let (_d, f) = fixture();
    let host = Host::new(&[1, 2], 1, &[(2, "gdm.service")], None);
    let v = json_out(&host.run(&f, &["rollforward", "--dry-run", "--json"]));
    assert_eq!(v["generation"], 2);
    assert_eq!(v["activation"], "boot");
}

#[test]
fn rollback_from_the_first_generation_fails() {
    let (_d, f) = fixture();
    let host = Host::new(&[1, 2], 1, &[], None);
    let o = host.run(&f, &["rollback", "--dry-run", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    let v = json_out(&o);
    assert_eq!(v["ok"], false);
    assert!(v["errors"][0]["message"]
        .as_str()
        .unwrap()
        .contains("no previous generation"));
}

#[test]
fn rebuild_dry_run_lists_build_diff_and_profile_steps() {
    let (_d, f) = fixture();
    let host = Host::new(&[1], 1, &[], None);
    let v = json_out(&host.run(&f, &["rebuild", "--dry-run", "--json"]));
    let steps = steps(&v);
    assert!(
        steps[0].starts_with("nix build --no-link --print-out-paths "),
        "{steps:?}"
    );
    assert!(steps[0].ends_with("#nixosConfigurations.vexos.config.system.build.toplevel"));
    assert!(steps[1].starts_with("nvd diff "));
    assert!(steps[2].contains("nix-env -p ") && steps[2].contains("--set"));
    assert!(
        v.get("activation").is_none(),
        "activation is known only after the build"
    );
}

#[test]
fn changing_the_system_needs_root() {
    if std::fs::metadata("/proc/self")
        .map(|m| std::os::unix::fs::MetadataExt::uid(&m))
        .unwrap_or(1)
        == 0
    {
        return; // running as root, nothing to refuse
    }
    let (_d, f) = fixture();
    let host = Host::new(&[1, 2], 2, &[], None);
    for cmd in ["rebuild", "rollback", "rollforward"] {
        let o = host.run(&f, &[cmd]);
        assert_eq!(o.status.code(), Some(1), "{cmd}");
        assert!(
            String::from_utf8_lossy(&o.stderr).contains("run it as root"),
            "{cmd}"
        );
    }
}

#[test]
fn rebuild_without_root_changes_nothing() {
    if std::fs::metadata("/proc/self")
        .map(|m| std::os::unix::fs::MetadataExt::uid(&m))
        .unwrap_or(1)
        == 0
    {
        return; // running as root, nothing to refuse
    }
    let (_d, f) = fixture();
    let before = fs::read_to_string(&f).unwrap();
    let host = Host::new(&[1], 1, &[], None);
    for args in [
        &["set", "hostName", "other", "--rebuild"][..],
        &["unset", "hostName", "--rebuild"][..],
    ] {
        let o = host.run(&f, args);
        assert_eq!(o.status.code(), Some(1), "{args:?}");
        assert!(
            String::from_utf8_lossy(&o.stderr).contains("run it as root"),
            "{args:?} failed for another reason"
        );
        assert_eq!(
            fs::read_to_string(&f).unwrap(),
            before,
            "{args:?} wrote the file"
        );
    }
}

/// A machine flake pinned to v0.1.0, a release list as GitHub's API returns it,
/// and a stand-in `nix` that records its calls, rewrites the lock file on
/// `flake update`, prints a canned plan on `build --dry-run` and "builds" the
/// target release's vexctl: a script that rewrites the state file it is given.
struct UpdateHost {
    dir: tempfile::TempDir,
}

fn release(tag: &str, draft: bool, prerelease: bool) -> Value {
    serde_json::json!({ "tag_name": tag, "draft": draft, "prerelease": prerelease })
}

const PINNED: &str = "{ inputs.vexos.url = \"github:VictoryTek/VexOS/v0.1.0\"; }\n";

impl UpdateHost {
    fn new(tags: &[&str], dry_run_output: &str) -> UpdateHost {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        for sub in ["machine", "bin"] {
            fs::create_dir(root.join(sub)).unwrap();
        }
        fs::write(root.join("machine/flake.nix"), PINNED).unwrap();
        fs::write(root.join("machine/flake.lock"), "OLD").unwrap();
        fs::write(root.join("dry-run.txt"), dry_run_output).unwrap();
        let nix = root.join("bin/nix");
        fs::write(
            &nix,
            "#!/bin/sh\n\
             echo \"$*\" >> \"$FAKE_NIX_LOG\"\n\
             case \"$1 $2\" in\n\
             'flake update') printf NEW > \"$4/flake.lock\" ;;\n\
             'build --dry-run') cat \"$FAKE_NIX_DRY\" >&2 ;;\n\
             'build --no-link') printf '%s' \"$FAKE_TOOL\" ;;\n\
             *) exit 1 ;;\n\
             esac\n",
        )
        .unwrap();
        fs::set_permissions(&nix, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(root.join("machine/vexos.json"), "OLD STATE").unwrap();
        fs::create_dir_all(root.join("tool/bin")).unwrap();
        let tool = root.join("tool/bin/vexctl");
        fs::write(
            &tool,
            "#!/bin/sh\n\
             echo \"tool $3\" >> \"$FAKE_NIX_LOG\"\n\
             test ! -e \"$FAKE_TOOL/refuses\" || exit 1\n\
             case $3 in migrate) printf MIGRATED > \"$2\" ;; esac\n",
        )
        .unwrap();
        fs::set_permissions(&tool, fs::Permissions::from_mode(0o755)).unwrap();
        let releases: Vec<Value> = tags.iter().map(|t| release(t, false, false)).collect();
        let list = serde_json::to_string(&releases).unwrap();
        fs::write(root.join("releases.json"), list).unwrap();
        UpdateHost { dir }
    }

    fn flake(&self) -> PathBuf {
        self.dir.path().join("machine")
    }

    /// Replace what the release source answers.
    fn releases(&self, body: &str) {
        fs::write(self.dir.path().join("releases.json"), body).unwrap();
    }

    fn nix_calls(&self) -> Vec<String> {
        fs::read_to_string(self.dir.path().join("nix.log"))
            .unwrap_or_default()
            .lines()
            .map(str::to_string)
            .collect()
    }

    fn run(&self, state: &Path, args: &[&str]) -> Output {
        let root = self.dir.path();
        let path = format!(
            "{}:{}",
            root.join("bin").display(),
            std::env::var("PATH").unwrap_or_default()
        );
        Command::new(env!("CARGO_BIN_EXE_vexctl"))
            .arg("--file")
            .arg(state)
            .arg("--flake")
            .arg(self.flake())
            .arg("--releases-from")
            .arg(format!("file://{}", root.join("releases.json").display()))
            .args(args)
            .env("PATH", path)
            .env("FAKE_NIX_LOG", root.join("nix.log"))
            .env("FAKE_NIX_DRY", root.join("dry-run.txt"))
            .env("FAKE_TOOL", root.join("tool"))
            .output()
            .unwrap()
    }

    /// The flake files are as the machine had them.
    fn assert_untouched(&self) {
        assert_eq!(
            fs::read_to_string(self.flake().join("flake.nix")).unwrap(),
            PINNED
        );
        assert_eq!(
            fs::read_to_string(self.flake().join("flake.lock")).unwrap(),
            "OLD"
        );
        assert_eq!(
            fs::read_to_string(self.flake().join("vexos.json")).unwrap(),
            "OLD STATE"
        );
    }
}

const CHEAP: &str = "this derivation will be built:\n  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-vexctl-0.2.0.drv\n";
const HEAVY: &str = "these 2 derivations will be built:\n  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-linux-6.14.2.drv\n  /nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-vexctl-0.2.0.drv\n";

#[test]
fn an_allowed_update_targets_the_newest_release_and_changes_nothing_when_checked() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.1.0", "v0.2.0", "v0.10.0", "v1.0.0-rc1"], CHEAP);
    let o = host.run(&f, &["update", "--check", "--json"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let v = json_out(&o);
    assert_eq!(v["releaseFrom"], "v0.1.0");
    assert_eq!(v["releaseTo"], "v0.10.0");
    assert_eq!(v["blocked"], false);
    assert_eq!(v["localBuilds"], 1);
    host.assert_untouched();
    let calls = host.nix_calls();
    assert!(calls[0].starts_with("flake update --flake "), "{calls:?}");
    assert!(
        calls[0].ends_with(" vexos"),
        "update moves only vexos: {calls:?}"
    );
    assert!(
        calls
            .last()
            .unwrap()
            .starts_with("build --dry-run --no-link "),
        "{calls:?}"
    );
}

#[test]
fn a_heavy_update_is_blocked_with_the_reason_and_changes_nothing() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.1.0", "v0.2.0"], HEAVY);
    let o = host.run(&f, &["update", "--check", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    let v = json_out(&o);
    assert_eq!(v["ok"], false);
    assert_eq!(v["blocked"], true);
    assert_eq!(v["heavy"], serde_json::json!(["linux-6.14.2"]));
    assert_eq!(v["releaseTo"], "v0.2.0");
    assert!(v["errors"][0]["message"]
        .as_str()
        .unwrap()
        .contains("linux-6.14.2"));
    host.assert_untouched();
}

#[test]
fn update_all_moves_every_input_and_a_current_release_stays_put() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.1.0"], CHEAP);
    let v = json_out(&host.run(&f, &["update-all", "--check", "--json"]));
    assert_eq!(v["releaseTo"], "v0.1.0");
    assert!(
        !host.nix_calls()[0].ends_with(" vexos"),
        "update-all names no input: {:?}",
        host.nix_calls()
    );
}

#[test]
fn a_flake_without_a_release_pin_is_refused_untouched() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.1.0"], CHEAP);
    fs::write(host.flake().join("flake.nix"), "{ }").unwrap();
    let o = host.run(&f, &["update", "--check", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(json_out(&o)["ok"], false);
    assert!(host.nix_calls().is_empty());
}

#[test]
fn a_check_works_on_a_flake_it_may_not_write() {
    use std::os::unix::fs::PermissionsExt;
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.1.0", "v0.2.0"], CHEAP);
    for name in ["flake.nix", "flake.lock"] {
        fs::set_permissions(host.flake().join(name), fs::Permissions::from_mode(0o444)).unwrap();
    }
    fs::set_permissions(host.flake(), fs::Permissions::from_mode(0o555)).unwrap();
    let o = host.run(&f, &["update", "--check", "--json"]);
    let v = json_out(&o);
    // Let the temp dir clean up.
    fs::set_permissions(host.flake(), fs::Permissions::from_mode(0o755)).unwrap();
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(v["releaseTo"], "v0.2.0");
    host.assert_untouched();
}

#[test]
fn the_target_releases_vexctl_migrates_the_scratch_state_before_the_dry_build() {
    let host = UpdateHost::new(&["v0.2.0"], CHEAP);
    let (_d, f) = fixture();
    assert!(host.run(&f, &["update", "--check"]).status.success());
    let calls = host.nix_calls();
    assert_eq!(calls.len(), 5, "{calls:?}");
    assert!(calls[1].starts_with("build --no-link --print-out-paths --inputs-from "));
    assert!(calls[1].ends_with(" vexos#vexctl"), "{calls:?}");
    assert_eq!(calls[2..4], ["tool migrate", "tool validate"]);
    assert!(calls[4].starts_with("build --dry-run "), "{calls:?}");
    host.assert_untouched();
}

#[test]
fn a_state_the_target_release_refuses_blocks_the_update() {
    let host = UpdateHost::new(&["v0.2.0"], CHEAP);
    fs::write(host.dir.path().join("tool/refuses"), "").unwrap();
    let (_d, f) = fixture();
    let o = host.run(&f, &["update", "--check", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        o.stdout.windows(14).any(|w| w == b"cannot migrate"),
        "{}",
        String::from_utf8_lossy(&o.stdout)
    );
    assert!(!host
        .nix_calls()
        .iter()
        .any(|c| c.starts_with("build --dry-run")));
    host.assert_untouched();
}

#[test]
fn drafts_and_prereleases_are_not_picked() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&[], CHEAP);
    let list = [
        release("v0.4.0", true, false),
        release("v0.3.0", false, true),
        release("v0.2.0", false, false),
    ];
    host.releases(&serde_json::to_string(&list).unwrap());
    for command in ["update", "update-all"] {
        let v = json_out(&host.run(&f, &[command, "--check", "--json"]));
        assert_eq!(v["releaseTo"], "v0.2.0", "{command}");
    }
}

#[test]
fn a_withdrawn_pin_is_neither_downgraded_nor_rebuilt() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.0.9"], CHEAP);
    for command in ["update", "update-all"] {
        let o = host.run(&f, &[command, "--check", "--json"]);
        assert_eq!(o.status.code(), Some(1), "{command}");
        let message = json_out(&o)["errors"][0]["message"].to_string();
        assert!(message.contains("v0.1.0"), "{command}: {message}");
    }
    assert!(host.nix_calls().is_empty());
    host.assert_untouched();
}

#[test]
fn a_failed_release_lookup_changes_nothing() {
    let (_d, f) = fixture();
    let host = UpdateHost::new(&["v0.2.0"], CHEAP);
    let check = |why: &str| {
        for command in ["update", "update-all"] {
            let o = host.run(&f, &[command, "--check", "--json"]);
            assert_eq!(o.status.code(), Some(1), "{why}: {command}");
            assert_eq!(json_out(&o)["ok"], false, "{why}");
        }
        assert!(host.nix_calls().is_empty(), "{why}");
        host.assert_untouched();
    };
    host.releases("[]");
    check("no release");
    host.releases(&serde_json::to_string(&[release("v0.2.0", true, false)]).unwrap());
    check("no eligible release");
    host.releases(r#"{"message":"API rate limit exceeded"}"#);
    check("an error body");
    fs::remove_file(host.dir.path().join("releases.json")).unwrap();
    check("an unreachable source");
}

/// Runs vexctl against the test schema, which declares the services `alpha`
/// and `beta` (the real catalog is empty until server modules declare theirs).
fn with_services(file: &Path, args: &[&str]) -> Output {
    let schema = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/services-schema.json");
    Command::new(env!("CARGO_BIN_EXE_vexctl"))
        .arg("--file")
        .arg(file)
        .arg("--schema")
        .arg(schema)
        .args(args)
        .output()
        .unwrap()
}

fn service_state(f: &Path) -> Value {
    serde_json::from_str(&fs::read_to_string(f).unwrap()).unwrap()
}

#[test]
fn service_list_shows_the_catalog_and_state() {
    let (_d, f) = fixture();
    let o = with_services(&f, &["service", "enable", "beta"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let o = with_services(&f, &["service", "list", "--json"]);
    let v = json_out(&o);
    assert_eq!(
        v["services"],
        serde_json::json!([
            {"name": "alpha", "enabled": false},
            {"name": "beta", "enabled": true}
        ])
    );
    let text =
        String::from_utf8_lossy(&with_services(&f, &["service", "list"]).stdout).into_owned();
    assert_eq!(text, "alpha: off\nbeta: on\n");
}

#[test]
fn service_enable_and_disable_write_the_state_file() {
    let (_d, f) = fixture();
    let o = with_services(&f, &["service", "enable", "alpha", "--json"]);
    let v = json_out(&o);
    assert_eq!(
        (
            v["changed"].clone(),
            v["service"].clone(),
            v["enabled"].clone()
        ),
        (true.into(), "alpha".into(), true.into())
    );
    assert_eq!(service_state(&f)["services"]["alpha"]["enable"], true);

    let again = with_services(&f, &["service", "enable", "alpha", "--json"]);
    assert_eq!(json_out(&again)["changed"], false);

    let o = with_services(&f, &["service", "disable", "alpha", "--json"]);
    assert_eq!(json_out(&o)["changed"], true);
    assert_eq!(service_state(&f)["services"]["alpha"]["enable"], false);
    assert!(with_services(&f, &["validate"]).status.success());
}

#[test]
fn an_unknown_service_is_refused_and_writes_nothing() {
    let (_d, f) = fixture();
    let before = fs::read_to_string(&f).unwrap();
    let o = with_services(&f, &["service", "enable", "caddy", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    let v = json_out(&o);
    let message = v["errors"][0]["message"].as_str().unwrap();
    assert!(message.contains("unknown service 'caddy'") && message.contains("alpha, beta"));
    assert_eq!(fs::read_to_string(&f).unwrap(), before);
    // The embedded catalog declares no `alpha`.
    let o = vexctl(&f, &["service", "enable", "alpha"]);
    assert_eq!(o.status.code(), Some(1));
    let list = String::from_utf8(vexctl(&f, &["service", "list"]).stdout).unwrap();
    assert!(list.contains("dockhand: off"), "{list}");
    assert!(!list.contains("alpha"), "{list}");
}

#[test]
fn service_enable_with_rebuild_needs_root() {
    if std::fs::metadata("/proc/self")
        .map(|m| std::os::unix::fs::MetadataExt::uid(&m))
        .unwrap_or(1)
        == 0
    {
        return; // running as root, nothing to refuse
    }
    let (_d, f) = fixture();
    let before = fs::read_to_string(&f).unwrap();
    let o = with_services(&f, &["service", "enable", "alpha", "--rebuild"]);
    assert_eq!(o.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&o.stderr).contains("run it as root"));
    assert_eq!(fs::read_to_string(&f).unwrap(), before);
}

/// `secrets-init` against stand-ins for ssh-keygen and ssh-to-age.
fn secrets_init(host_key: &Path, bin: &Path) -> Output {
    let path = format!(
        "{}:{}",
        bin.display(),
        std::env::var("PATH").unwrap_or_default()
    );
    let (_d, f) = fixture();
    Command::new(env!("CARGO_BIN_EXE_vexctl"))
        .arg("--file")
        .arg(f)
        .arg("--host-key")
        .arg(host_key)
        .args(["secrets-init", "--json"])
        .env("PATH", path)
        .output()
        .unwrap()
}

fn stand_ins() -> tempfile::TempDir {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let tools = [
        // ssh-keygen ... -f <key>: make the key and its .pub
        (
            "ssh-keygen",
            "#!/bin/sh\nwhile [ $# -gt 1 ]; do shift; done\ntouch \"$1\" \"$1.pub\"\n",
        ),
        // ssh-to-age -i <pub>: print a recipient
        (
            "ssh-to-age",
            "#!/bin/sh\necho age1recipient-for-$(basename \"$2\")\n",
        ),
    ];
    for (name, body) in tools {
        let p = dir.path().join(name);
        fs::write(&p, body).unwrap();
        fs::set_permissions(&p, fs::Permissions::from_mode(0o755)).unwrap();
    }
    dir
}

#[test]
fn secrets_init_prints_the_recipient_of_an_existing_key() {
    let bin = stand_ins();
    let keys = tempfile::tempdir().unwrap();
    let key = keys.path().join("ssh_host_ed25519_key");
    fs::write(&key, "").unwrap();
    fs::write(keys.path().join("ssh_host_ed25519_key.pub"), "").unwrap();
    let v = json_out(&secrets_init(&key, bin.path()));
    assert_eq!(v["ok"], true);
    assert_eq!(v["created"], false);
    assert_eq!(
        v["ageRecipient"],
        "age1recipient-for-ssh_host_ed25519_key.pub"
    );
}

#[test]
fn secrets_init_creates_a_missing_key_first() {
    let bin = stand_ins();
    let keys = tempfile::tempdir().unwrap();
    let key = keys.path().join("ssh_host_ed25519_key");
    let v = json_out(&secrets_init(&key, bin.path()));
    assert_eq!(v["created"], true);
    assert!(key.exists() && keys.path().join("ssh_host_ed25519_key.pub").exists());
}

// ---- install ---------------------------------------------------------------

fn install_dry_run(extra: &[&str]) -> Output {
    install_dry_run_as("desktop", extra)
}

fn install_dry_run_as(role: &str, extra: &[&str]) -> Output {
    let profiles = repo().join("profiles");
    let template = repo().join("template/flake.nix");
    let dir = tempfile::tempdir().unwrap();
    Command::new(env!("CARGO_BIN_EXE_vexctl"))
        .arg("--file")
        .arg(dir.path().join("vexos.json"))
        .arg("--flake")
        .arg(dir.path())
        .arg("--json")
        .args(["install", "--dry-run", "--yes"])
        .args(["--role", role, "--hostname", "box", "--user", "vex"])
        .args(["--password-hash", "$y$j9T$salt$hash"])
        .args(["--locale", "en_US.UTF-8", "--timezone", "UTC"])
        .args(["--platform", "qemu", "--state-version", "26.11"])
        .args(["--firmware", "uefi"])
        .arg("--profiles-dir")
        .arg(profiles)
        .arg("--template")
        .arg(template)
        .args(extra)
        .output()
        .unwrap()
}

fn commands(v: &Value) -> Vec<String> {
    v["steps"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| {
            s.as_array()
                .unwrap()
                .iter()
                .map(|p| p.as_str().unwrap())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .collect()
}

#[test]
fn install_on_a_live_iso_lists_partition_install_and_password_steps() {
    let o = install_dry_run(&["--mode", "iso", "--disk", "/dev/vdz"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let v = json_out(&o);
    assert_eq!(v["mode"], "iso");
    assert_eq!(v["resume"], false);
    let c = commands(&v);
    assert!(
        c[0].starts_with("disko --mode destroy,format,mount --yes-wipe-all-disks"),
        "{c:?}"
    );
    assert!(c[0].contains("--argstr disk /dev/vdz"), "{c:?}");
    assert!(c[0].ends_with("profiles/desktop/disk-layout.nix"), "{c:?}");
    assert!(
        c.iter()
            .any(|s| s.starts_with("nixos-generate-config --root /mnt")),
        "{c:?}"
    );
    assert!(
        c.iter()
            .any(|s| s.contains("nixos-install") && s.contains("--no-root-passwd")),
        "{c:?}"
    );
    let last = c.last().unwrap();
    assert_eq!(last, "nixos-enter --root /mnt -- chpasswd -e");
    // The hash goes in on stdin, never in a command line.
    assert!(!c.iter().any(|s| s.contains("hash")), "{c:?}");
}

#[test]
fn install_on_an_installed_system_rebuilds_and_locks_root() {
    let o = install_dry_run(&["--mode", "existing"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let v = json_out(&o);
    assert_eq!(v["mode"], "existing");
    let c = commands(&v);
    assert!(c[0].contains("flake lock"), "{c:?}");
    assert!(
        c.iter().any(|s| s.starts_with("nix build --no-link")),
        "{c:?}"
    );
    assert_eq!(&c[c.len() - 2..], ["chpasswd -e", "passwd -l root"]);
}

#[test]
fn install_adds_a_reboot_only_when_asked() {
    let o = install_dry_run(&["--mode", "iso", "--disk", "/dev/vdz", "--reboot"]);
    assert_eq!(commands(&json_out(&o)).last().unwrap(), "reboot");
}

#[test]
fn install_can_stop_after_formatting_the_disk() {
    let o = install_dry_run(&["--mode", "iso", "--disk", "/dev/vdz", "--stop-after-format"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let steps = commands(&json_out(&o));
    assert_eq!(steps.len(), 1, "{steps:?}");
    assert!(steps[0].starts_with("disko "), "{steps:?}");
}

#[test]
fn unattended_install_without_an_answer_names_the_flag() {
    let o = install_dry_run(&["--mode", "iso"]);
    assert!(!o.status.success());
    let v = json_out(&o);
    assert!(
        v["errors"][0]["message"]
            .as_str()
            .unwrap()
            .contains("--disk"),
        "{v}"
    );
}

#[test]
fn install_refuses_a_state_that_fails_the_schema() {
    let o = install_dry_run(&[
        "--mode",
        "existing",
        "--ssh-password-login",
        "yes",
        "--bootloader",
        "grub",
    ]);
    assert!(!o.status.success(), "grub on UEFI must fail the schema");
    let o = install_dry_run_as("gaming", &["--mode", "iso", "--disk", "/dev/vdz"]);
    assert!(!o.status.success());
}

#[test]
fn install_refuses_what_nix_refuses_before_any_disk_step() {
    // A stand-in lsblk, the first look at the disk, that leaves a mark.
    let bin = tempfile::tempdir().unwrap();
    let looked = bin.path().join("looked");
    let lsblk = bin.path().join("lsblk");
    fs::write(&lsblk, format!("#!/bin/sh\n: > '{}'\n", looked.display())).unwrap();
    fs::set_permissions(&lsblk, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let path = format!(
        "{}:{}",
        bin.path().display(),
        std::env::var("PATH").unwrap()
    );
    let install = |user: &str, zone: &str| {
        Command::new(env!("CARGO_BIN_EXE_vexctl"))
            .env("PATH", &path)
            .arg("--file")
            .arg(bin.path().join("vexos.json"))
            .args(["--json", "install", "--dry-run", "--yes"])
            .args(["--mode", "iso", "--disk", "/dev/vdz", "--role", "desktop"])
            .args(["--hostname", "box", "--user", user])
            .args(["--password-hash", "$y$j9T$salt$hash"])
            .args(["--timezone", zone, "--firmware", "uefi"])
            .args(["--state-version", "26.11"])
            .arg("--profiles-dir")
            .arg(repo().join("profiles"))
            .arg("--template")
            .arg(repo().join("template/flake.nix"))
            .output()
            .unwrap()
    };
    for (user, zone, refused) in [
        ("root", "UTC", "/user/name"),
        ("nobody", "UTC", "/user/name"),
        ("sshd", "UTC", "/user/name"),
        ("vex", "America/New York", "/timeZone"),
    ] {
        let o = install(user, zone);
        assert_eq!(o.status.code(), Some(1), "{user} {zone}");
        let v = json_out(&o);
        assert_eq!(v["errors"][0]["path"], refused, "{v}");
        assert!(!looked.exists(), "{user} {zone}: the disk was looked at");
    }
    assert!(install("vex", "UTC").status.success());
    assert!(looked.exists());
}

#[test]
fn install_takes_the_display_answer_for_a_server_only() {
    let o = install_dry_run_as("server", &["--mode", "existing", "--display", "no"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let o = install_dry_run_as("desktop", &["--mode", "existing", "--display", "no"]);
    assert!(!o.status.success(), "--display on a desktop must fail");
    assert!(
        String::from_utf8_lossy(&o.stdout).contains("--display only applies"),
        "{o:?}"
    );
}

fn state_of(f: &Path) -> Value {
    serde_json::from_str(&fs::read_to_string(f).unwrap()).unwrap()
}

#[test]
fn static_ip_set_and_remove_write_the_state_file() {
    let (_d, f) = fixture();
    let o = vexctl(
        &f,
        &[
            "static-ip",
            "set",
            "192.168.1.10/24",
            "192.168.1.1",
            "--dns",
            "192.168.1.1",
            "--dns",
            "9.9.9.9",
            "--json",
        ],
    );
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(json_out(&o)["changed"], true);
    assert_eq!(
        state_of(&f)["network"]["staticWired"],
        serde_json::json!({
            "address": "192.168.1.10/24",
            "gateway": "192.168.1.1",
            "dns": ["192.168.1.1", "9.9.9.9"]
        })
    );
    assert!(vexctl(&f, &["validate"]).status.success());

    let o = vexctl(&f, &["static-ip", "remove", "--json"]);
    assert_eq!(json_out(&o)["changed"], true);
    assert!(state_of(&f).get("network").is_none());
    let again = vexctl(&f, &["static-ip", "remove", "--json"]);
    assert_eq!(json_out(&again)["changed"], false);
}

#[test]
fn a_malformed_static_address_is_refused_and_writes_nothing() {
    let (_d, f) = fixture();
    let before = fs::read_to_string(&f).unwrap();
    for (address, gateway) in [("192.168.1.10", "192.168.1.1"), ("192.168.1.10/24", "gw")] {
        let o = vexctl(&f, &["static-ip", "set", address, gateway, "--json"]);
        assert_eq!(o.status.code(), Some(1));
        let v = json_out(&o);
        assert!(v["errors"][0]["path"]
            .as_str()
            .unwrap()
            .starts_with("/network/staticWired"));
    }
    assert_eq!(fs::read_to_string(&f).unwrap(), before);
}

fn attach(f: &Path, extra: &[&str]) -> Output {
    let mut args = vec!["remote-storage", "attach", "--json"];
    args.extend_from_slice(extra);
    vexctl(f, &args)
}

#[test]
fn remote_storage_attach_list_and_detach() {
    let (_d, f) = fixture();
    let o = attach(
        &f,
        &[
            "--type",
            "nfs",
            "--server",
            "192.168.1.20",
            "--export",
            "/tank/media",
            "--mount-point",
            "/mnt/nas-media",
            "--gid",
            "3000",
        ],
    );
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(json_out(&o)["changed"], true);
    let o = attach(
        &f,
        &[
            "--type",
            "cifs",
            "--server",
            "nas.local",
            "--export",
            "backup",
            "--mount-point",
            "/mnt/nas-backup",
            "--credentials-file",
            "/var/lib/vexos/nas-credentials",
        ],
    );
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    assert!(vexctl(&f, &["validate"]).status.success());

    let v = json_out(&vexctl(&f, &["remote-storage", "list", "--json"]));
    assert_eq!(v["remoteStorage"].as_array().unwrap().len(), 2);
    let text =
        String::from_utf8_lossy(&vexctl(&f, &["remote-storage", "list"]).stdout).into_owned();
    assert_eq!(
        text,
        "/mnt/nas-media nfs 192.168.1.20:/tank/media\n/mnt/nas-backup cifs //nas.local/backup\n"
    );

    let o = vexctl(
        &f,
        &["remote-storage", "detach", "/mnt/nas-media", "--json"],
    );
    assert_eq!(json_out(&o)["changed"], true);
    let o = vexctl(
        &f,
        &["remote-storage", "detach", "/mnt/nas-backup", "--json"],
    );
    assert_eq!(json_out(&o)["changed"], true);
    assert!(state_of(&f).get("storage").is_none());
    let o = vexctl(
        &f,
        &["remote-storage", "detach", "/mnt/nas-backup", "--json"],
    );
    assert_eq!(json_out(&o)["changed"], false);
}

#[test]
fn remote_storage_refuses_what_the_module_would_refuse() {
    let (_d, f) = fixture();
    let before = fs::read_to_string(&f).unwrap();
    // CIFS without a credentials file.
    let o = attach(
        &f,
        &[
            "--type",
            "cifs",
            "--server",
            "nas",
            "--export",
            "x",
            "--mount-point",
            "/mnt/x",
        ],
    );
    assert_eq!(o.status.code(), Some(1));
    assert!(json_out(&o)["errors"][0]["message"]
        .as_str()
        .unwrap()
        .contains("--credentials-file"));
    // A mount point that is not absolute fails the schema.
    let o = attach(
        &f,
        &[
            "--type",
            "nfs",
            "--server",
            "nas",
            "--export",
            "/x",
            "--mount-point",
            "mnt/x",
        ],
    );
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(fs::read_to_string(&f).unwrap(), before);
}

#[test]
fn a_secret_path_in_the_flake_or_the_store_is_refused_by_every_edit() {
    let (_d, f) = fixture();
    let before = fs::read_to_string(&f).unwrap();
    let cifs = |path: &'static str| {
        attach(
            &f,
            &[
                "--type",
                "cifs",
                "--server",
                "nas",
                "--export",
                "x",
                "--mount-point",
                "/mnt/x",
                "--credentials-file",
                path,
            ],
        )
    };
    let outputs = [
        vexctl(
            &f,
            &["set", "notify.tokenFile", "/etc/nixos/ntfy-token", "--json"],
        ),
        vexctl(
            &f,
            &[
                "set",
                "notify",
                r#"{"tokenFile":"/nix/store/x-token"}"#,
                "--json",
            ],
        ),
        vexctl(
            &f,
            &[
                "set",
                "storage.remote",
                r#"[{"type":"cifs","server":"nas","export":"x","mountPoint":"/mnt/x","credentialsFile":"/etc/nixos/nas"}]"#,
                "--json",
            ],
        ),
        cifs("/etc/nixos/nas-credentials"),
        cifs("/etc/./nixos/nas-credentials"),
    ];
    for o in outputs {
        assert_eq!(o.status.code(), Some(1));
        let message = json_out(&o)["errors"][0]["message"]
            .as_str()
            .unwrap()
            .to_string();
        assert!(message.contains("outside /etc/nixos"), "{message}");
    }
    assert_eq!(fs::read_to_string(&f).unwrap(), before);

    let o = vexctl(&f, &["set", "notify.tokenFile", "/run/secrets/ntfy-token"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));

    // Asking again for a path an older file already holds is refused too.
    let mut old = state_of(&f);
    old["notify"]["tokenFile"] = "/etc/nixos/ntfy-token".into();
    old["storage"]["remote"] = serde_json::json!([{
        "type": "cifs", "server": "nas", "export": "x", "mountPoint": "/mnt/x",
        "credentialsFile": "/etc/nixos/nas"
    }]);
    fs::write(&f, old.to_string()).unwrap();
    for o in [
        vexctl(&f, &["set", "notify.tokenFile", "/etc/nixos/ntfy-token"]),
        cifs("/etc/nixos/nas"),
    ] {
        assert_eq!(o.status.code(), Some(1));
    }
}

/// A machine with one service to back up, and stand-ins for restic and
/// systemctl that log their calls.
struct Backup {
    dir: tempfile::TempDir,
}

impl Backup {
    fn new() -> Self {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        fs::create_dir_all(root.join("bin")).unwrap();
        fs::create_dir_all(root.join("data")).unwrap();
        fs::write(root.join("data/app.db"), "live").unwrap();
        fs::write(root.join("mountinfo"), "1 0 0:1 / / rw - ext4 a rw\n").unwrap();
        let config = serde_json::json!({
            "repository": "/mnt/backup/restic",
            "passwordFile": "/root/password",
            "services": { "app": {
                "paths": [root.join("data")],
                "units": ["app.service"],
                "required": [root.join("data/app.db")],
                "reown": true,
            }},
        });
        fs::write(root.join("backup.json"), config.to_string()).unwrap();
        // The command after the repository and password arguments decides.
        let restic = r#"#!/bin/sh
shift 4
echo "restic $*" >> "$FAKE_LOG"
case "$1" in
  unlock) [ ! -e "$FAKE_DIR/no-repository" ] ;;
  backup)
    [ -e "$FAKE_DIR/backup-fails" ] && exit 3
    echo '{"message_type":"summary","snapshot_id":"newid"}' ;;
  snapshots)
    echo '[{"id":"oldid","time":"2026-01-01T00:00:00Z","tags":["app","complete"]},
      {"id":"partid","time":"2026-01-03T00:00:00Z","tags":["app"]},
      {"id":"newid","time":"2026-01-02T00:00:00Z","tags":["app","complete"]}]' ;;
  restore)
    [ -e "$FAKE_DIR/restore-fails" ] && exit 1
    mkdir -p "$4" && echo restored > "$4/app.db" ;;
esac
"#;
        // A unit is starting until stopped, or is started again meanwhile, and
        // a start can be made to fail.
        let systemctl = r#"#!/bin/sh
echo "systemctl $*" >> "$FAKE_LOG"
case "$1" in
  show)
    if [ -e "$FAKE_DIR/down" ] && [ ! -e "$FAKE_DIR/started-meanwhile" ]; then
      echo inactive
    else
      echo activating
    fi ;;
  stop) : > "$FAKE_DIR/down" ;;
  start) rm -f "$FAKE_DIR/down"; [ ! -e "$FAKE_DIR/start-fails" ] ;;
esac
"#;
        for (name, body) in [("restic", restic), ("systemctl", systemctl)] {
            let p = root.join("bin").join(name);
            fs::write(&p, body).unwrap();
            fs::set_permissions(&p, fs::Permissions::from_mode(0o755)).unwrap();
        }
        Self { dir }
    }

    /// Change one field of the service in the backup settings.
    fn set(&self, field: &str, value: Value) {
        let file = self.path("backup.json");
        let mut config: Value = serde_json::from_slice(&fs::read(&file).unwrap()).unwrap();
        config["services"]["app"][field] = value;
        fs::write(file, config.to_string()).unwrap();
    }

    fn path(&self, name: &str) -> PathBuf {
        self.dir.path().canonicalize().unwrap().join(name)
    }

    fn run(&self, args: &[&str]) -> Output {
        let path = format!(
            "{}:{}",
            self.path("bin").display(),
            std::env::var("PATH").unwrap_or_default()
        );
        Command::new(env!("CARGO_BIN_EXE_vexctl"))
            .arg("--backup-config")
            .arg(self.path("backup.json"))
            .arg("--runtime-dir")
            .arg(self.path(""))
            .arg("--mountinfo")
            .arg(self.path("mountinfo"))
            .arg("backup")
            .args(args)
            .arg("--json")
            .env("PATH", path)
            .env("FAKE_LOG", self.path("calls"))
            .env("FAKE_DIR", self.path(""))
            .output()
            .unwrap()
    }

    fn calls(&self) -> String {
        fs::read_to_string(self.path("calls")).unwrap_or_default()
    }

    fn data(&self) -> String {
        fs::read_to_string(self.path("data/app.db")).unwrap()
    }
}

#[test]
fn backup_marks_a_whole_run_complete_and_drops_partial_ones() {
    let m = Backup::new();
    let v = json_out(&m.run(&["now"]));
    assert_eq!(v["ok"], true, "{v}");
    assert_eq!(v["backedUp"], serde_json::json!(["app"]));
    let calls = m.calls();
    let order = [
        "systemctl stop app.service",
        "restic backup --json --quiet --tag app",
        "systemctl start app.service",
        "restic tag --add complete newid",
        "restic forget partid",
        "restic forget --tag app,complete --group-by  --keep-daily 7",
        "restic prune",
    ];
    let mut last = 0;
    for call in order {
        let at = calls
            .find(call)
            .unwrap_or_else(|| panic!("no {call}:\n{calls}"));
        assert!(at >= last, "{call} out of order:\n{calls}");
        last = at;
    }
    assert!(!m.path("vexos-backup.stopped").exists());
}

#[test]
fn a_failed_backup_is_not_marked_and_drops_nothing() {
    let m = Backup::new();
    fs::write(m.path("backup-fails"), "").unwrap();
    let o = m.run(&["now"]);
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(json_out(&o)["errors"][0]["path"], "app");
    let calls = m.calls();
    assert!(calls.contains("systemctl start app.service"), "{calls}");
    for call in ["restic tag", "restic forget", "restic prune"] {
        assert!(!calls.contains(call), "{calls}");
    }
}

#[test]
fn a_unit_started_during_the_backup_keeps_it_from_being_complete() {
    let m = Backup::new();
    fs::write(m.path("started-meanwhile"), "").unwrap();
    assert_eq!(m.run(&["now"]).status.code(), Some(1));
    assert!(!m.calls().contains("restic tag"), "{}", m.calls());
}

#[test]
fn missing_data_or_repository_stops_nothing() {
    for broken in ["data/app.db", "repository"] {
        let m = Backup::new();
        if broken == "repository" {
            fs::write(m.path("no-repository"), "").unwrap();
        } else {
            fs::write(m.path(broken), "").unwrap();
        }
        assert_eq!(m.run(&["now"]).status.code(), Some(1));
        let calls = m.calls();
        assert!(!calls.contains("systemctl stop"), "{calls}");
        assert!(!calls.contains("restic backup"), "{calls}");
    }
}

#[test]
fn init_refuses_the_system_disk() {
    let m = Backup::new();
    let o = m.run(&["init"]);
    assert_eq!(o.status.code(), Some(1));
    assert_eq!(m.calls(), "");
    fs::write(
        m.path("mountinfo"),
        "1 0 0:1 / / rw - ext4 a rw\n2 1 0:2 / /mnt/backup rw - ext4 b rw\n",
    )
    .unwrap();
    assert!(m.run(&["init"]).status.success());
    assert!(m.calls().contains("restic init"));
}

#[test]
fn list_holds_complete_backups_only() {
    let v = json_out(&Backup::new().run(&["list"]));
    let ids: Vec<&str> = v["snapshots"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, ["oldid", "newid"]);
}

#[test]
fn restore_swaps_in_the_newest_complete_backup_and_keeps_the_old_data() {
    let m = Backup::new();
    let v = json_out(&m.run(&["restore", "app"]));
    assert_eq!(v["snapshot"], "newid", "{v}");
    assert_eq!(m.data(), "restored\n");
    let aside = PathBuf::from(v["aside"][0].as_str().unwrap());
    assert_eq!(fs::read_to_string(aside.join("app.db")).unwrap(), "live");
    let calls = m.calls();
    assert!(calls.contains("restic restore newid:"), "{calls}");
    assert!(calls.contains("systemctl start app.service"), "{calls}");
    let v = json_out(&m.run(&["restore", "app", "--snapshot", "old"]));
    assert_eq!(v["snapshot"], "oldid", "{v}");
}

#[test]
fn a_restore_that_cannot_happen_changes_no_data() {
    // An unknown service, a partial backup asked for, and a data directory
    // that is a mount point.
    let m = Backup::new();
    for args in [
        &["restore", "other"][..],
        &["restore", "app", "--snapshot", "partid"],
    ] {
        assert_eq!(m.run(args).status.code(), Some(1));
    }
    let mount = format!("2 1 0:2 / {} rw - ext4 b rw\n", m.path("data").display());
    fs::write(m.path("mountinfo"), mount).unwrap();
    assert_eq!(m.run(&["restore", "app"]).status.code(), Some(1));
    assert!(!m.calls().contains("systemctl stop"), "{}", m.calls());
    assert_eq!(m.data(), "live");
    // A backup that cannot be read leaves the service stopped.
    let m = Backup::new();
    fs::write(m.path("restore-fails"), "").unwrap();
    assert_eq!(m.run(&["restore", "app"]).status.code(), Some(1));
    assert!(!m.calls().contains("systemctl start"), "{}", m.calls());
    assert_eq!(m.data(), "live");
}

#[test]
fn resume_starts_what_a_killed_backup_stopped() {
    let m = Backup::new();
    fs::write(m.path("vexos-backup.stopped"), "app.service").unwrap();
    assert!(m.run(&["resume"]).status.success());
    assert!(m.calls().contains("systemctl start app.service"));
    assert!(!m.path("vexos-backup.stopped").exists());
}

#[test]
fn a_missing_declared_mount_is_not_backed_up() {
    // The directory holds a database, as one a service made without its disk.
    let m = Backup::new();
    m.set("mounts", serde_json::json!(["/srv/data"]));
    assert_eq!(m.run(&["now"]).status.code(), Some(1));
    assert!(!m.calls().contains("restic backup"), "{}", m.calls());
    let info = "1 0 0:1 / / rw - ext4 a rw\n2 1 0:2 / /srv/data rw - ext4 b rw\n";
    fs::write(m.path("mountinfo"), info).unwrap();
    assert!(m.run(&["now"]).status.success());
    fs::write(m.path("mountinfo"), "1 0 0:1 / / rw - ext4 a rw\n").unwrap();
    fs::write(m.path("calls"), "").unwrap();
    assert_eq!(m.run(&["restore", "app"]).status.code(), Some(1));
    assert!(!m.calls().contains("systemctl stop"), "{}", m.calls());
}

#[test]
fn a_unit_that_would_not_start_is_started_before_anything_else_stops() {
    let m = Backup::new();
    fs::write(m.path("start-fails"), "").unwrap();
    assert_eq!(m.run(&["now"]).status.code(), Some(1));
    assert!(m.path("vexos-backup.stopped").exists());
    fs::write(m.path("calls"), "").unwrap();
    assert_eq!(m.run(&["now"]).status.code(), Some(1));
    assert!(!m.calls().contains("systemctl stop"), "{}", m.calls());
}

#[test]
fn resume_leaves_the_units_of_a_run_that_is_going() {
    let m = Backup::new();
    fs::write(m.path("vexos-backup.stopped"), "app.service").unwrap();
    let lock = fs::File::create(m.path("vexos-backup.lock")).unwrap();
    lock.lock().unwrap();
    assert!(m.run(&["resume"]).status.success());
    assert!(!m.calls().contains("systemctl start"), "{}", m.calls());
}

#[test]
fn restore_starts_what_a_killed_backup_left_stopped() {
    let m = Backup::new();
    fs::write(m.path("vexos-backup.stopped"), "other.service").unwrap();
    assert!(m.run(&["restore", "app"]).status.success());
    assert!(
        m.calls().contains("systemctl start other.service"),
        "{}",
        m.calls()
    );
}

#[test]
fn restore_runs_what_makes_the_server_read_the_files() {
    let m = Backup::new();
    m.set("apply", serde_json::json!([["systemctl", "reload", "app"]]));
    assert!(m.run(&["restore", "app"]).status.success());
    assert!(m.calls().contains("systemctl reload app"), "{}", m.calls());
    m.set("apply", serde_json::json!([["false"]]));
    let v = json_out(&m.run(&["restore", "app"]));
    let message = v["errors"][0]["message"].as_str().unwrap();
    assert!(message.contains(".aside."), "{message}");
}

/// A headless server file and a `zpool` that records its calls and lists the
/// pools named in `imported`.
struct Zfs {
    dir: tempfile::TempDir,
}

impl Zfs {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let state = root.join("vexos.json");
        fs::copy(
            repo().join("tests/fixtures/server-headless/vexos.json"),
            &state,
        )
        .unwrap();
        fs::set_permissions(&state, std::os::unix::fs::PermissionsExt::from_mode(0o644)).unwrap();
        fs::write(
            root.join("machine-id"),
            "0123456789abcdef0123456789abcdef\n",
        )
        .unwrap();
        fs::write(root.join("imported"), "").unwrap();
        fs::create_dir(root.join("bin")).unwrap();
        let zpool = root.join("bin/zpool");
        fs::write(
            &zpool,
            "#!/bin/sh\n\
             if [ \"$1\" = list ]; then cat \"$FAKE_DIR/imported\"; exit 0; fi\n\
             echo \"zpool $*\" >> \"$FAKE_DIR/calls\"\n\
             test ! -e \"$FAKE_DIR/fails\"\n",
        )
        .unwrap();
        // Lists the signatures of the disks named in `full`.
        let wipefs = root.join("bin/wipefs");
        fs::write(
            &wipefs,
            "#!/bin/sh\n\
             if grep -qx \"$2\" \"$FAKE_DIR/full\" 2>/dev/null; then echo \"0x1fe dos\"; fi\n",
        )
        .unwrap();
        for tool in [zpool, wipefs] {
            fs::set_permissions(&tool, std::os::unix::fs::PermissionsExt::from_mode(0o755))
                .unwrap();
        }
        Zfs { dir }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }

    fn run(&self, args: &[&str]) -> Value {
        self.answer(args, "")
    }

    /// Run with `input` on stdin.
    fn answer(&self, args: &[&str], input: &str) -> Value {
        let path = format!(
            "{}:{}",
            self.path("bin").display(),
            std::env::var("PATH").unwrap_or_default()
        );
        fs::write(self.path("stdin"), input).unwrap();
        let o = Command::new(env!("CARGO_BIN_EXE_vexctl"))
            .arg("--file")
            .arg(self.path("vexos.json"))
            .arg("--machine-id")
            .arg(self.path("machine-id"))
            .arg("zfs")
            .args(args)
            .arg("--json")
            .env("PATH", path)
            .env("FAKE_DIR", self.dir.path())
            .stdin(fs::File::open(self.path("stdin")).unwrap())
            .output()
            .unwrap();
        json_out(&o)
    }

    fn zfs(&self) -> Value {
        let state: Value =
            serde_json::from_slice(&fs::read(self.path("vexos.json")).unwrap()).unwrap();
        state["storage"]["zfs"].clone()
    }

    fn calls(&self) -> String {
        fs::read_to_string(self.path("calls")).unwrap_or_default()
    }
}

const DISK_A: &str = "/dev/disk/by-id/ata-a";
const DISK_B: &str = "/dev/disk/by-id/ata-b";

#[test]
fn zfs_enable_keeps_the_host_id_it_has() {
    let m = Zfs::new();
    assert_eq!(m.run(&["enable", "--host-id="])["changed"], true);
    assert_eq!(
        m.zfs(),
        serde_json::json!({ "enable": true, "hostId": "01234567" })
    );

    fs::write(m.path("machine-id"), "ffffffffffffffff\n").unwrap();
    assert_eq!(m.run(&["enable"])["changed"], false);

    assert_eq!(m.run(&["enable", "--host-id", "9f3c1a7e"])["changed"], true);
    assert_eq!(m.zfs()["hostId"], "9f3c1a7e");

    let v = m.run(&["enable", "--host-id", "00000000"]);
    assert_eq!(v["ok"], false, "{v}");
    assert_eq!(m.zfs()["hostId"], "9f3c1a7e");
}

#[test]
fn zfs_create_lists_the_pool_only_when_zpool_made_it() {
    let m = Zfs::new();
    let v = m.run(&["create", "tank", DISK_A]);
    assert_eq!(v["ok"], false, "ZFS is off: {v}");
    m.run(&["enable"]);

    for layout in [&["mirror"][..], &["/dev/sda"]] {
        let v = m.run(&[&["create", "tank"], layout].concat());
        assert_eq!(v["ok"], false, "{layout:?}: {v}");
    }
    assert_eq!(m.run(&["create", "9tank", DISK_A])["ok"], false);
    assert_eq!(m.calls(), "");

    fs::write(m.path("fails"), "").unwrap();
    assert_eq!(m.run(&["create", "tank", DISK_A])["ok"], false);
    assert_eq!(m.zfs()["pools"], Value::Null);
    fs::remove_file(m.path("fails")).unwrap();
    fs::remove_file(m.path("calls")).unwrap();

    let v = m.run(&["create", "tank", "mirror", DISK_A, DISK_B]);
    assert_eq!(v["changed"], true, "{v}");
    assert_eq!(m.zfs()["pools"], serde_json::json!(["tank"]));
    assert_eq!(
        m.calls(),
        format!(
            "zpool create -o ashift=12 -O compression=lz4 -O atime=off -O xattr=sa \
             -O acltype=posixacl -O mountpoint=/tank tank mirror {DISK_A} {DISK_B}\n"
        )
    );
}

#[test]
fn zfs_import_export_and_destroy_keep_the_list() {
    let m = Zfs::new();
    m.run(&["enable"]);
    assert_eq!(m.run(&["import", "tank"])["changed"], true);
    assert_eq!(m.run(&["import", "media", "--force"])["changed"], true);
    assert_eq!(
        m.calls(),
        "zpool import -d /dev/disk/by-id tank\nzpool import -d /dev/disk/by-id -f media\n"
    );
    assert_eq!(m.zfs()["pools"], serde_json::json!(["tank", "media"]));

    // An imported pool is only listed.
    fs::remove_file(m.path("calls")).unwrap();
    fs::write(m.path("imported"), "tank\nmedia\n").unwrap();
    assert_eq!(m.run(&["import", "tank"])["changed"], false);
    assert_eq!(m.calls(), "");

    let v = m.answer(&["destroy", "tank"], "media\n");
    assert_eq!(v["ok"], false, "{v}");
    assert_eq!(m.calls(), "");
    assert_eq!(m.answer(&["destroy", "tank"], "tank\n")["changed"], true);
    assert_eq!(m.run(&["export", "media"])["changed"], true);
    assert_eq!(m.calls(), "zpool destroy tank\nzpool export media\n");
    assert_eq!(m.zfs()["pools"], Value::Null);
}

#[test]
fn zfs_release_refuses_a_pool_in_use_or_absent() {
    let m = Zfs::new();
    m.run(&["enable"]);
    m.run(&["import", "tank"]);
    fs::remove_file(m.path("calls")).unwrap();

    // Not imported: export only forgets it, destroy has nothing to destroy.
    assert_eq!(m.run(&["destroy", "tank"])["ok"], false);
    assert_eq!(m.run(&["export", "other"])["ok"], false);

    let mut state: Value =
        serde_json::from_slice(&fs::read(m.path("vexos.json")).unwrap()).unwrap();
    state["services"]["jellyfin"] =
        serde_json::json!({ "enable": true, "mediaMounts": ["/tank/media"] });
    fs::write(m.path("vexos.json"), state.to_string()).unwrap();
    assert_eq!(m.run(&["export", "tank"])["ok"], false);
    assert_eq!(m.calls(), "");

    // A file that cannot be written leaves the pool alone.
    state["services"] = serde_json::json!({});
    state["kernel"] = serde_json::json!("none");
    fs::write(m.path("vexos.json"), state.to_string()).unwrap();
    fs::write(m.path("imported"), "tank\n").unwrap();
    assert_eq!(m.answer(&["destroy", "tank"], "tank\n")["ok"], false);
    assert_eq!(m.calls(), "");
    fs::write(m.path("imported"), "").unwrap();

    // Jellyfin off, its media mounts hold nothing back.
    state.as_object_mut().unwrap().remove("kernel");
    state["services"]["jellyfin"] = serde_json::json!({ "mediaMounts": ["/tank/media"] });
    fs::write(m.path("vexos.json"), state.to_string()).unwrap();
    assert_eq!(m.run(&["export", "tank"])["changed"], true);
    assert_eq!(m.calls(), "");
}

#[test]
fn zfs_takes_only_empty_disks() {
    let m = Zfs::new();
    m.run(&["enable"]);
    fs::write(m.path("full"), format!("{DISK_B}\n")).unwrap();

    for args in [
        &["create", "tank", "mirror", DISK_A, DISK_B][..],
        &["add", "tank", DISK_B],
        &["attach", "tank", DISK_A, DISK_B],
        &["replace", "tank", DISK_A, DISK_B],
        &["replace", "tank", DISK_A, "/dev/sda"],
        &["add", "tank", "/dev/disk/by-id/../../sda"],
    ] {
        let v = m.run(args);
        assert_eq!(v["ok"], false, "{args:?}: {v}");
    }
    assert_eq!(m.calls(), "");

    assert_eq!(m.run(&["add", "tank", DISK_A])["ok"], true);
    assert_eq!(m.run(&["attach", "tank", DISK_B, DISK_A])["ok"], true);
    assert_eq!(m.run(&["replace", "tank", "123", DISK_A])["ok"], true);
    assert_eq!(
        m.calls(),
        format!(
            "zpool add tank {DISK_A}\nzpool attach -- tank {DISK_B} {DISK_A}\n\
             zpool replace -- tank 123 {DISK_A}\n"
        )
    );
}

/// A headless server file and stand-ins for the disk tools: `mkfs.ext4` records
/// its call and gives the disk a UUID, `blkid` reads it back, `wipefs` lists the
/// disks named in `full`.
struct Mergerfs {
    dir: tempfile::TempDir,
}

impl Mergerfs {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let state = root.join("vexos.json");
        fs::copy(
            repo().join("tests/fixtures/server-headless/vexos.json"),
            &state,
        )
        .unwrap();
        fs::set_permissions(&state, std::os::unix::fs::PermissionsExt::from_mode(0o644)).unwrap();
        fs::create_dir(root.join("bin")).unwrap();
        let tools = [
            (
                "mkfs.ext4",
                "echo \"mkfs.ext4 $*\" >> \"$FAKE_DIR/calls\"\n\
                 for disk; do :; done\n\
                 n=$(($(cat \"$FAKE_DIR/count\" 2>/dev/null || echo 0) + 1))\n\
                 echo $n > \"$FAKE_DIR/count\"\n\
                 printf 'ext4 00000000-0000-4000-8000-%012d\\n' $n > \"$FAKE_DIR/$(basename \"$disk\")\"",
            ),
            (
                "blkid",
                "for disk; do :; done\n\
                 file=\"$FAKE_DIR/$(basename \"$disk\")\"\n\
                 test -e \"$file\" || exit 2\n\
                 read -r type uuid < \"$file\"\n\
                 if [ \"$3\" = TYPE ]; then echo \"$type\"; else echo \"$uuid\"; fi",
            ),
            (
                "wipefs",
                "if grep -qx \"$2\" \"$FAKE_DIR/full\" 2>/dev/null; then echo \"0x438 ext4\"; fi",
            ),
            // A disk named in `sizes` has that size, any other is not there.
            (
                "blockdev",
                "grep -m1 \"^$(basename \"$2\") \" \"$FAKE_DIR/sizes\" 2>/dev/null | cut -d' ' -f2 | grep .",
            ),
            ("udevadm", "true"),
            // A mount holds the disk the state lists for it, unless named in
            // `unmounted` or given another UUID in `mounted-<name>`.
            (
                "findmnt",
                "for mount; do :; done\n\
                 grep -qx \"$mount\" \"$FAKE_DIR/unmounted\" 2>/dev/null && exit 1\n\
                 name=${mount#/mnt/}\n\
                 cat \"$FAKE_DIR/mounted-$name\" 2>/dev/null && exit 0\n\
                 grep -A1 \"\\\"name\\\": \\\"$name\\\"\" \"$FAKE_DIR/vexos.json\" | grep uuid | cut -d'\"' -f4",
            ),
            (
                "snapraid",
                // A diff writes `diff` to its log.
                "echo \"snapraid $*\" >> \"$FAKE_DIR/calls\"\n\
                 if [ \"$1\" = fix ] && [ -e \"$FAKE_DIR/fix-fails\" ]; then exit 1; fi\n\
                 if [ \"$1\" = -c ]; then cat \"$2\" > \"$FAKE_DIR/conf\"; fi\n\
                 if [ \"$3\" = -l ]; then cat \"$FAKE_DIR/diff\" 2>/dev/null > \"$4\"; echo summary:exit:diff >> \"$4\"; fi",
            ),
            ("systemctl", "echo \"systemctl $*\" >> \"$FAKE_DIR/calls\""),
        ];
        for (name, body) in tools {
            let tool = root.join("bin").join(name);
            fs::write(&tool, format!("#!/bin/sh\n{body}\n")).unwrap();
            fs::set_permissions(&tool, std::os::unix::fs::PermissionsExt::from_mode(0o755))
                .unwrap();
        }
        Mergerfs { dir }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }

    fn run(&self, args: &[&str]) -> Value {
        let path = format!(
            "{}:{}",
            self.path("bin").display(),
            std::env::var("PATH").unwrap_or_default()
        );
        let o = Command::new(env!("CARGO_BIN_EXE_vexctl"))
            .arg("--file")
            .arg(self.path("vexos.json"))
            .arg("mergerfs")
            .arg("--recovering")
            .arg(self.path("recovering"))
            .args(args)
            .arg("--json")
            .env("PATH", path)
            .env("FAKE_DIR", self.dir.path())
            .output()
            .unwrap();
        json_out(&o)
    }

    fn pool(&self) -> Value {
        let state: Value =
            serde_json::from_slice(&fs::read(self.path("vexos.json")).unwrap()).unwrap();
        state["storage"]["mergerfs"].clone()
    }

    fn names(&self, list: &str) -> Vec<String> {
        self.pool()[list]
            .as_array()
            .into_iter()
            .flatten()
            .map(|d| d["name"].as_str().unwrap().to_string())
            .collect()
    }

    fn calls(&self) -> String {
        fs::read_to_string(self.path("calls")).unwrap_or_default()
    }
}

const DISK_C: &str = "/dev/disk/by-id/ata-c";

#[test]
fn mergerfs_add_formats_only_empty_disks_and_names_them() {
    let m = Mergerfs::new();
    let v = m.run(&["add", DISK_A, "--parity"]);
    assert_eq!(v["ok"], false, "no pool yet: {v}");
    assert_eq!(m.run(&["add", "/dev/sda"])["ok"], false);
    fs::write(m.path("full"), format!("{DISK_A}\n")).unwrap();
    assert_eq!(m.run(&["add", DISK_A])["ok"], false);
    assert_eq!(m.calls(), "");
    fs::remove_file(m.path("full")).unwrap();

    assert_eq!(m.run(&["add", DISK_A])["changed"], true);
    assert_eq!(m.run(&["add", DISK_B])["changed"], true);
    assert_eq!(m.run(&["add", DISK_C, "--parity"])["changed"], true);
    assert_eq!(m.names("disks"), ["disk1", "disk2"]);
    assert_eq!(m.names("parity"), ["parity1"]);
    assert_eq!(
        m.pool()["disks"][0]["uuid"],
        "00000000-0000-4000-8000-000000000001"
    );
    assert!(m.calls().contains(&format!("-L parity1 -m 0 {DISK_C}")));
}

#[test]
fn mergerfs_parity_is_as_large_as_every_pool_disk() {
    let m = Mergerfs::new();
    m.run(&["add", DISK_A]);
    fs::write(
        m.path("sizes"),
        "00000000-0000-4000-8000-000000000001 200\nata-b 100\n",
    )
    .unwrap();
    let v = m.run(&["add", DISK_B, "--parity"]);
    assert_eq!(v["ok"], false, "{v}");
    assert_eq!(m.names("parity"), Vec::<String>::new());
    assert!(!m.calls().contains(DISK_B), "{}", m.calls());
}

#[test]
fn mergerfs_adopt_keeps_the_filesystem_a_disk_has() {
    let m = Mergerfs::new();
    assert_eq!(m.run(&["adopt", DISK_A])["ok"], false, "nothing on it");
    fs::write(m.path("ata-a"), "zfs_member 1234\n").unwrap();
    assert_eq!(m.run(&["adopt", DISK_A])["ok"], false);

    fs::write(
        m.path("ata-a"),
        "xfs aaaaaaaa-0000-4000-8000-000000000000\n",
    )
    .unwrap();
    assert_eq!(m.run(&["adopt", DISK_A])["changed"], true);
    assert_eq!(
        m.pool()["disks"][0],
        serde_json::json!({
            "name": "disk1",
            "uuid": "aaaaaaaa-0000-4000-8000-000000000000",
            "fsType": "xfs"
        })
    );
    assert_eq!(m.run(&["adopt", DISK_A])["ok"], false, "listed already");
    assert_eq!(m.calls(), "");
}

#[test]
fn mergerfs_replace_and_remove_keep_the_names_of_the_others() {
    let m = Mergerfs::new();
    for disk in [DISK_A, DISK_B] {
        m.run(&["add", disk]);
    }
    for disk in [DISK_C, "/dev/disk/by-id/ata-d"] {
        m.run(&["add", disk, "--parity"]);
    }
    assert_eq!(m.run(&["replace", "disk3", DISK_A])["ok"], false);
    assert_eq!(m.run(&["replace", "disk1", DISK_A])["changed"], true);
    assert_eq!(m.names("disks"), ["disk1", "disk2"]);
    assert_eq!(
        m.pool()["disks"][0]["uuid"],
        "00000000-0000-4000-8000-000000000005"
    );

    let v = m.run(&["remove", "parity1"]);
    assert_eq!(v["ok"], false, "leaves a gap: {v}");
    let conf = m.path("snapraid.conf");
    fs::write(&conf, "data d1 /mnt/disk1/\ndata d2 /mnt/disk2/\n").unwrap();
    let conf = conf.to_str().unwrap();
    let v = m.run(&["remove", "disk1", "--snapraid-conf", "/nonexistent"]);
    assert_eq!(v["ok"], false, "the parity cannot be told: {v}");
    assert_eq!(
        m.run(&["remove", "disk1", "--snapraid-conf", conf])["changed"],
        true
    );
    assert_eq!(m.names("disks"), ["disk2"]);
    let v = m.run(&["remove", "disk2"]);
    assert_eq!(v["ok"], false, "parity without a pool: {v}");
    m.run(&["remove", "parity2"]);
    m.run(&["remove", "parity1"]);
    assert_eq!(m.run(&["remove", "disk2"])["changed"], true);
    assert_eq!(m.pool(), Value::Null);
}

#[test]
fn mergerfs_remove_takes_a_pool_disk_out_of_the_parity_first() {
    let m = Mergerfs::new();
    for disk in [DISK_A, DISK_B] {
        m.run(&["add", disk]);
    }
    m.run(&["add", DISK_C, "--parity"]);
    let conf = m.path("snapraid.conf");
    fs::write(
        &conf,
        "data d1 /mnt/disk1/\ndata d2 /mnt/disk2/\nparity /mnt/parity1/snapraid.parity\n\
         content /mnt/disk1/snapraid.content\ncontent /mnt/disk2/snapraid.content\n",
    )
    .unwrap();
    let remove = ["remove", "disk2", "--snapraid-conf", conf.to_str().unwrap()];

    fs::write(m.path("unmounted"), "/mnt/disk1\n").unwrap();
    let v = m.run(&remove);
    assert_eq!(v["ok"], false, "another disk is away: {v}");
    assert!(!m.calls().contains("snapraid"), "{}", m.calls());
    assert_eq!(m.names("disks"), ["disk1", "disk2"]);

    fs::write(m.path("unmounted"), "/mnt/disk2\n").unwrap();
    fs::write(m.path("diff"), "scan:remove:d2:old\nscan:remove:d1:kept\n").unwrap();
    let v = m.run(&remove);
    assert_eq!(v["ok"], false, "a file of disk1 is gone: {v}");
    assert!(!m.calls().contains("--force-empty"), "{}", m.calls());
    assert!(m.calls().contains("systemctl start snapraid-sync.timer"));

    fs::write(m.path("diff"), "scan:remove:d2:old\n").unwrap();
    assert_eq!(m.run(&remove)["changed"], true);
    assert!(m.calls().contains("--force-empty sync"));
    let used = fs::read_to_string(m.path("conf")).unwrap();
    assert!(used.contains("data d1 /mnt/disk1/\n"), "{used}");
    assert!(
        used.contains("/empty/\n") && !used.contains("/mnt/disk2"),
        "{used}"
    );
    assert_eq!(m.names("disks"), ["disk1"]);
}

#[test]
fn mergerfs_parity_work_needs_every_disk_mounted() {
    let m = Mergerfs::new();
    m.run(&["add", DISK_A]);
    fs::write(m.path("unmounted"), "/mnt/disk1\n").unwrap();
    assert_eq!(m.run(&["add", DISK_B, "--parity"])["ok"], false);
    fs::remove_file(m.path("unmounted")).unwrap();
    m.run(&["add", DISK_B, "--parity"]);

    let conf = m.path("snapraid.conf");
    fs::write(
        &conf,
        "data d1 /mnt/disk1/\nparity /mnt/parity1/snapraid.parity\n",
    )
    .unwrap();
    let conf = conf.to_str().unwrap();
    let rebuild = ["rebuild-parity", "--snapraid-conf", conf];
    let recover = ["recover", "disk1", "--snapraid-conf", conf];
    let refused = |why: &str| {
        assert_eq!(m.run(&rebuild)["ok"], false, "{why}");
        assert_eq!(m.run(&recover)["ok"], false, "{why}");
        assert!(!m.calls().contains("snapraid"), "{}", m.calls());
    };
    fs::write(m.path("unmounted"), "/mnt/parity1\n").unwrap();
    refused("a disk is away");
    fs::remove_file(m.path("unmounted")).unwrap();
    fs::write(m.path("mounted-disk1"), "another\n").unwrap();
    refused("the disk in place is not the listed one");
    fs::remove_file(m.path("mounted-disk1")).unwrap();
    fs::write(
        m.path("snapraid.conf"),
        "data d1 /mnt/disk1/\nparity /mnt/parity1/snapraid.parity\n2-parity /mnt/parity2/snapraid.2-parity\n",
    )
    .unwrap();
    refused("the running system still names a disk that left");
    fs::write(
        m.path("snapraid.conf"),
        "data d1 /mnt/disk1/\nparity /mnt/parity1/snapraid.parity\n",
    )
    .unwrap();

    assert_eq!(m.run(&rebuild)["ok"], true);
    fs::write(m.path("fix-fails"), "").unwrap();
    assert_eq!(m.run(&recover)["ok"], false);
    assert!(m.path("recovering").exists(), "no sync until it finishes");
    assert_eq!(m.run(&rebuild)["ok"], false, "a sync of a sort");
    assert_eq!(m.run(&["recover-done"])["ok"], true);
    assert!(!m.path("recovering").exists());

    fs::write(m.path("recovering"), "disk1\n").unwrap();
    fs::remove_file(m.path("fix-fails")).unwrap();
    assert_eq!(m.run(&recover)["ok"], true);
    assert!(!m.path("recovering").exists());
    assert!(m.calls().contains("snapraid --force-full sync"));
    assert!(m.calls().contains("snapraid fix -d d1"));
}

#[test]
fn printing_is_refused_while_flatpak_is_off() {
    let (_d, f) = fixture();
    let o = vexctl(&f, &["set", "flatpak.enable", "false"]);
    assert_eq!(o.status.code(), Some(0), "set flatpak.enable");
    let before = fs::read(&f).unwrap();
    let o = vexctl(&f, &["set", "print3d.enable", "true", "--json"]);
    assert_eq!(o.status.code(), Some(1));
    let errors = json_out(&o)["errors"].to_string();
    assert!(errors.contains("needs flatpak.enable on"), "{errors}");
    assert_eq!(fs::read(&f).unwrap(), before);
}
