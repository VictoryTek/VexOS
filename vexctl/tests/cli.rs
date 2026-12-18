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
    for f in files("tests/schema-invalid") {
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
        (false.into(), 1.into(), 1.into())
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
/// `tests/migrations/v<N>/in.json` the CLI must produce `out.json`. There are
/// none until version 2 exists.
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
        ["set", "hostName", "other", "--rebuild"],
        ["unset", "hostName", "--rebuild", "--json"],
    ] {
        let o = host.run(&f, &args);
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
