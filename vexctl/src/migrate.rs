//! Format migrations (docs/adr/0003-host-state-in-one-json-file.md).
//!
//! `STEPS[n - 1]` turns a version-`n` file into a version-`n + 1` file. Each
//! new schema version adds a step here and a `tests/migrations/v<n>/` pair.

use anyhow::{bail, Result};
use serde_json::Value;

pub type Step = fn(Value) -> Result<Value>;

/// Empty: version 1 is the first format.
pub const STEPS: &[Step] = &[];

pub fn file_version(state: &Value) -> Result<u64> {
    match state.get("version") {
        Some(v) => v
            .as_u64()
            .filter(|n| *n >= 1)
            .ok_or_else(|| anyhow::anyhow!("version must be a whole number of 1 or more")),
        None => bail!("version is missing"),
    }
}

/// Apply every step from the file's version up to `current`.
pub fn run(mut state: Value, steps: &[Step], current: u64) -> Result<Value> {
    let from = file_version(&state)?;
    if from > current {
        bail!("file is version {from}, this vexctl reads up to version {current}; update vexctl");
    }
    for n in from..current {
        let step = steps
            .get((n - 1) as usize)
            .ok_or_else(|| anyhow::anyhow!("no migration from version {n} to {}", n + 1))?;
        state = step(state)?;
        state["version"] = Value::from(n + 1);
    }
    Ok(state)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn bump(mut v: Value) -> Result<Value> {
        v["migrated"] = json!(true);
        Ok(v)
    }

    #[test]
    fn current_version_is_a_no_op() {
        let v = json!({"version": 1, "x": 1});
        assert_eq!(run(v.clone(), &[], 1).unwrap(), v);
    }

    #[test]
    fn applies_steps_in_order_and_sets_version() {
        let out = run(json!({"version": 1}), &[bump], 2).unwrap();
        assert_eq!(out, json!({"version": 2, "migrated": true}));
    }

    #[test]
    fn newer_than_known_is_an_error() {
        assert!(run(json!({"version": 3}), &[], 2).is_err());
    }

    #[test]
    fn missing_or_bad_version_is_an_error() {
        assert!(run(json!({}), &[], 1).is_err());
        assert!(run(json!({"version": 0}), &[], 1).is_err());
        assert!(run(json!({"version": "1"}), &[], 1).is_err());
    }

    #[test]
    fn missing_step_is_an_error() {
        assert!(run(json!({"version": 1}), &[], 2).is_err());
    }

    /// Every released version has a step: the table is exactly as long as the
    /// number of versions before the current one.
    #[test]
    fn a_step_exists_for_every_earlier_version() {
        assert_eq!(STEPS.len() as u64, crate::state::current_version() - 1);
    }
}
