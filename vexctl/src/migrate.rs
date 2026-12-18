//! Format migrations (docs/adr/0003-host-state-in-one-json-file.md).
//!
//! `STEPS[n - 1]` turns a version-`n` file into a version-`n + 1` file. Each
//! new schema version adds a step here and a `tests/migrations/v<n>/` pair.

use anyhow::{bail, Result};
use serde_json::Value;

pub type Step = fn(Value) -> Result<Value>;

pub const STEPS: &[Step] = &[prune_removed_services];

/// Service names no release declares and that the 1 -> 2 step removes
/// (docs/adr/0017-service-catalog.md).
const REMOVED_SERVICES: &[&str] = &[
    "alertmanager",
    "arcane",
    "attic",
    "caddy",
    "docker",
    "fluent-bit",
    "netdata",
    "nginx",
    "portainer",
    "prometheus",
    "traefik",
];

/// 1 -> 2: version 2 introduces `services`. Drop the removed ones from a file
/// that has them, and the group itself once nothing is left in it.
fn prune_removed_services(mut state: Value) -> Result<Value> {
    let Some(services) = state.get_mut("services") else {
        return Ok(state);
    };
    let Some(map) = services.as_object_mut() else {
        bail!("services must be an object");
    };
    map.retain(|name, _| !REMOVED_SERVICES.contains(&name.as_str()));
    if map.is_empty() {
        if let Some(root) = state.as_object_mut() {
            root.shift_remove("services");
        }
    }
    Ok(state)
}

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
    fn pruning_drops_removed_services_and_keeps_the_rest() {
        let out = prune_removed_services(json!({
            "version": 1,
            "services": { "caddy": {"enable": true}, "jellyfin": {"enable": true}, "docker": {"enable": false} }
        }))
        .unwrap();
        assert_eq!(
            out,
            json!({"version": 1, "services": { "jellyfin": {"enable": true} }})
        );
    }

    #[test]
    fn pruning_drops_an_emptied_group_and_ignores_a_file_without_one() {
        let out = prune_removed_services(json!({"services": {"nginx": {"enable": true}}})).unwrap();
        assert_eq!(out, json!({}));
        let plain = json!({"hostName": "a"});
        assert_eq!(prune_removed_services(plain.clone()).unwrap(), plain);
        assert!(prune_removed_services(json!({"services": 3})).is_err());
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
