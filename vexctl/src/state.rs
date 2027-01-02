//! The state file: load, validate against the embedded schema, write atomically.

use anyhow::{anyhow, Context, Result};
use jsonschema::Validator;
use serde_json::Value;
use std::{collections::HashSet, fs, io::Write, path::Path, sync::OnceLock};

/// Generated from core/options.nix by scripts/ci/check-schema.sh.
const SCHEMA: &str = include_str!("../../schema/vexos.schema.json");

/// Keys `set` and `unset` refuse: the format version belongs to `migrate`, the
/// others are fixed when the machine is installed.
pub const IMMUTABLE: &[&str] = &["version", "$schema", "stateVersion", "role"];

/// The settings of type `secretFile` in core/options.nix.
const SECRET_FILE_KEYS: &[&str] = &["/tokenFile", "/credentialsFile"];
const SECRET_FILE_RULE: &str = "a secret file is an absolute path outside /etc/nixos and /nix/store, without //, . or .. parts or a trailing slash, such as /run/secrets/<name> (a credentialsFile holds only letters, digits and ._/-)";

#[derive(Debug)]
pub struct Problem {
    pub path: String,
    pub message: String,
}

/// A state that does not validate; carries every problem found.
#[derive(Debug)]
pub struct Invalid(pub Vec<Problem>);

impl std::fmt::Display for Invalid {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let list: Vec<String> = self
            .0
            .iter()
            .map(|p| format!("{}: {}", display_path(&p.path), p.message))
            .collect();
        write!(
            f,
            "result would not validate, nothing written:\n{}",
            list.join("\n")
        )
    }
}

impl std::error::Error for Invalid {}

/// A schema read from a file instead of the embedded one (`--schema`, for tests).
static OVERRIDE: OnceLock<Value> = OnceLock::new();

pub fn use_schema_file(path: &Path) -> Result<()> {
    let schema = load(path)?;
    OVERRIDE
        .set(schema)
        .map_err(|_| anyhow!("the schema is already chosen"))
}

pub fn schema() -> Value {
    OVERRIDE
        .get()
        .cloned()
        .unwrap_or_else(|| serde_json::from_str(SCHEMA).expect("embedded schema is valid JSON"))
}

/// The format version this vexctl reads and writes.
pub fn current_version() -> u64 {
    schema()["properties"]["version"]["const"]
        .as_u64()
        .expect("schema pins properties.version.const")
}

pub fn validate(state: &Value) -> Result<Vec<Problem>> {
    let validator: Validator =
        jsonschema::validator_for(&schema()).map_err(|e| anyhow!("embedded schema: {e}"))?;
    Ok(validator
        .iter_errors(state)
        .map(|e| {
            let path = e.instance_path().to_string();
            // The schema's own message does not say what is allowed.
            let message = if SECRET_FILE_KEYS.iter().any(|k| path.ends_with(k)) {
                format!("{} is not allowed: {SECRET_FILE_RULE}", e.instance())
            } else {
                let negated = e.schema_path().to_string().ends_with("/not");
                rule(&path, e.instance(), negated).map_or_else(|| e.to_string(), str::to_string)
            };
            Problem { path, message }
        })
        .chain(share_conflicts(state))
        .chain(zfs_identity(state))
        .chain(mergerfs_disks(state))
        .chain(nas_sync_jobs(state))
        .collect())
}

/// What to say where the schema refuses a value for the sake of another setting.
fn rule(path: &str, value: &Value, negated: bool) -> Option<&'static str> {
    match (path, value) {
        ("/display", Value::Bool(false)) => {
            Some("the desktop and htpc roles, gaming and 3D printing need a display")
        }
        ("/flatpak/enable", Value::Bool(false)) => {
            Some("3D printing installs Flatpak applications and needs flatpak.enable on")
        }
        ("/services/pihole/enable", Value::Bool(true)) => {
            Some("Pi-hole and AdGuard Home both serve DNS on port 53; enable one")
        }
        ("/locale", _) => {
            Some("not a locale glibc supports in UTF-8; give its full name, such as de_DE.UTF-8")
        }
        ("/hardware/asus/enable", Value::Bool(true)) => {
            Some("ASUS support needs an ASUS laptop, not a QEMU guest")
        }
        ("/user/name", _) if negated => {
            Some("this name is a NixOS account; pick another login name")
        }
        _ => None,
    }
}

/// The rules of core/storage-remote.nix that compare entries, which a JSON
/// Schema cannot express.
fn share_conflicts(state: &Value) -> Vec<Problem> {
    let mut problems = vec![];
    let mut mounts = HashSet::new();
    let mut first_gid = None;
    let shares = state["storage"]["remote"].as_array();
    for (i, share) in shares.into_iter().flatten().enumerate() {
        if let Some(mount) = share["mountPoint"].as_str() {
            if !mounts.insert(mount) {
                problems.push(Problem {
                    path: format!("/storage/remote/{i}/mountPoint"),
                    message: format!("two shares use the same mountPoint {mount}"),
                });
            }
        }
        if let Some(gid) = share["gid"].as_u64() {
            if *first_gid.get_or_insert(gid) != gid {
                problems.push(Problem {
                    path: format!("/storage/remote/{i}/gid"),
                    message: "every share with a gid uses the same one; they share one local group"
                        .into(),
                });
            }
        }
    }
    problems
}

/// The rules of core/zfs.nix about the host id, which the schema's pattern
/// cannot express.
fn zfs_identity(state: &Value) -> Vec<Problem> {
    let zfs = &state["storage"]["zfs"];
    let message = match zfs["hostId"].as_str() {
        Some("00000000") => "an all-zero id is no identity; run `vex zfs-enable` to make one",
        None if zfs["enable"] == Value::Bool(true) => {
            "ZFS needs this machine's host id: run `vex zfs-enable`"
        }
        _ => return vec![],
    };
    vec![Problem {
        path: "/storage/zfs/hostId".into(),
        message: message.into(),
    }]
}

/// The rules of core/mergerfs.nix that compare disks.
fn mergerfs_disks(state: &Value) -> Vec<Problem> {
    let mergerfs = &state["storage"]["mergerfs"];
    let mut problems = vec![];
    let mut add = |path: String, message: String| problems.push(Problem { path, message });
    let mut names = HashSet::new();
    let mut uuids = HashSet::new();
    let parity = mergerfs["parity"].as_array().map_or(0, Vec::len);
    for list in ["disks", "parity"] {
        for (i, entry) in mergerfs[list].as_array().into_iter().flatten().enumerate() {
            let path = |field| format!("/storage/mergerfs/{list}/{i}/{field}");
            if let Some(name) = entry["name"].as_str() {
                if !names.insert(name) {
                    add(path("name"), format!("two disks are named {name}"));
                }
                let level = name.strip_prefix("parity").and_then(|n| n.parse().ok());
                if list == "parity" && level.is_some_and(|l: usize| l > parity) {
                    add(
                        path("name"),
                        "parity disks are numbered without gaps".into(),
                    );
                }
            }
            if let Some(uuid) = entry["uuid"].as_str() {
                if !uuids.insert(uuid) {
                    add(path("uuid"), format!("two disks have the uuid {uuid}"));
                }
            }
        }
    }
    if parity > 0 && mergerfs["disks"].as_array().is_none_or(Vec::is_empty) {
        add(
            "/storage/mergerfs/parity".into(),
            "there is no pool disk to protect".into(),
        );
    }
    problems
}

/// The rules of core/nas-sync.nix that compare jobs and paths.
fn nas_sync_jobs(state: &Value) -> Vec<Problem> {
    // Whether one directory is, or is inside, the other.
    let overlap = |a: &str, b: &str| {
        let dir = |p: &str| format!("{}/", p.trim_end_matches('/'));
        let (a, b) = (dir(a), dir(b));
        a.starts_with(&b) || b.starts_with(&a)
    };
    let jobs = state["storage"]["nasSync"].as_array();
    let jobs: Vec<&Value> = jobs.into_iter().flatten().collect();
    let mut problems = vec![];
    let mut add = |i: usize, field: &str, message: &str| {
        problems.push(Problem {
            path: format!("/storage/nasSync/{i}/{field}"),
            message: message.into(),
        })
    };
    let mut names = HashSet::new();
    for (i, job) in jobs.iter().enumerate() {
        if job["name"].as_str().is_some_and(|n| !names.insert(n)) {
            add(i, "name", "two jobs have this name");
        }
        if let (Some(source), Some(destination)) =
            (job["source"].as_str(), job["destination"].as_str())
        {
            if overlap(source, destination) {
                add(
                    i,
                    "destination",
                    "the source and destination are inside one another",
                );
            }
        }
        if job["keepDeletedDays"].is_null() != job["keepDeletedDir"].is_null() {
            add(
                i,
                "keepDeletedDir",
                "keepDeletedDays and keepDeletedDir go together",
            );
        }
        // Where rsync puts the source: its contents after a trailing slash,
        // otherwise a directory named after it.
        let target = |job: &Value| {
            let destination = job["destination"].as_str()?;
            let source = job["source"].as_str()?;
            Some(match source.rsplit_once('/') {
                Some((_, name)) if !name.is_empty() => {
                    format!("{}/{name}", destination.trim_end_matches('/'))
                }
                _ => destination.to_string(),
            })
        };
        // `delete` is true unless the file says otherwise, and an extra option
        // can ask for it too.
        let extra = job["extraOptions"].as_array();
        let deletes = job["delete"] != Value::Bool(false)
            || extra.into_iter().flatten().any(|o| {
                o.as_str()
                    .is_some_and(|o| o == "--del" || o.starts_with("--delete"))
            });
        if deletes {
            if let Some(mine) = target(job) {
                let shared = jobs.iter().enumerate().any(|(j, other)| {
                    i != j && target(other).is_some_and(|theirs| overlap(&mine, &theirs))
                });
                if shared {
                    add(
                        i,
                        "destination",
                        "this mirror would delete what another job copies there",
                    );
                }
            }
        }
        let Some(kept) = job["keepDeletedDir"].as_str() else {
            continue;
        };
        let clashes = jobs.iter().enumerate().any(|(j, other)| {
            let holds = |field: &str| other[field].as_str().is_some_and(|p| overlap(kept, p));
            holds("source") || holds("destination") || (i != j && holds("keepDeletedDir"))
        });
        if clashes {
            add(
                i,
                "keepDeletedDir",
                "keepDeletedDir is outside every job's source and destination, and no other job's",
            );
        }
    }
    problems
}

pub fn load(path: &Path) -> Result<Value> {
    let text =
        fs::read_to_string(path).with_context(|| format!("cannot read {}", path.display()))?;
    serde_json::from_str(&text).with_context(|| format!("{} is not valid JSON", path.display()))
}

/// Write `state` next to `path`, then rename over it: a crash leaves the old
/// file or the new one, never half of either. The file keeps its mode.
pub fn write(path: &Path, state: &Value) -> Result<()> {
    // Replace the file a symlink points to, not the link.
    let path = &fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let dir = path.parent().filter(|d| !d.as_os_str().is_empty());
    let dir = dir.unwrap_or_else(|| Path::new("."));
    let name = path
        .file_name()
        .ok_or_else(|| anyhow!("{} has no file name", path.display()))?;
    let tmp = dir.join(format!(
        ".{}.tmp-{}",
        name.to_string_lossy(),
        std::process::id()
    ));

    let mut text = serde_json::to_string_pretty(state)?;
    text.push('\n');

    let result = (|| -> Result<()> {
        let mut f = fs::File::create(&tmp)?;
        if let Ok(meta) = fs::metadata(path) {
            f.set_permissions(meta.permissions())?;
        }
        f.write_all(text.as_bytes())?;
        f.sync_all()?;
        fs::rename(&tmp, path)?;
        fs::File::open(dir)?.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result.with_context(|| format!("cannot write {}", path.display()))
}

/// Fail on a state that does not validate.
pub fn check(state: &Value) -> Result<()> {
    let problems = validate(state)?;
    if !problems.is_empty() {
        return Err(Invalid(problems).into());
    }
    Ok(())
}

/// `write_checked` when the state changed. Without a change nothing is written,
/// but a file that would not validate still fails.
pub fn write_if_changed(path: &Path, state: &Value, changed: bool) -> Result<()> {
    if changed {
        write_checked(path, state)
    } else {
        check(state)
    }
}

/// Refuse to write a state that does not validate.
pub fn write_checked(path: &Path, state: &Value) -> Result<()> {
    check(state)?;
    write(path, state)
}

pub fn display_path(p: &str) -> &str {
    if p.is_empty() {
        "(file)"
    } else {
        p
    }
}
