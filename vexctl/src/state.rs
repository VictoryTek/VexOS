//! The state file: load, validate against the embedded schema, write atomically.

use anyhow::{anyhow, Context, Result};
use jsonschema::Validator;
use serde_json::Value;
use std::{fs, io::Write, path::Path, sync::OnceLock};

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

/// A state that does not pass the schema; carries every problem found.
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
            // The schema's own message does not say which paths are allowed.
            let message = if SECRET_FILE_KEYS.iter().any(|k| path.ends_with(k)) {
                format!("{} is not allowed: {SECRET_FILE_RULE}", e.instance())
            } else {
                e.to_string()
            };
            Problem { path, message }
        })
        .collect())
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

/// Fail on a state that does not pass the schema.
pub fn check(state: &Value) -> Result<()> {
    let problems = validate(state)?;
    if !problems.is_empty() {
        return Err(Invalid(problems).into());
    }
    Ok(())
}

/// Refuse to write a state that does not pass the schema.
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
