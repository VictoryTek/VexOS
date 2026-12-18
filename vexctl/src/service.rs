//! The service catalog: every `vexos.services.<name>` the schema declares.
//! The names come from the embedded schema, which is generated from the option
//! declarations, so there is no second list to keep in step.

use anyhow::{bail, Result};
use serde_json::Value;

/// Declared service names, sorted.
pub fn catalog(schema: &Value) -> Vec<String> {
    let mut names: Vec<String> = schema["properties"]["services"]["properties"]
        .as_object()
        .map(|m| m.keys().cloned().collect())
        .unwrap_or_default();
    names.sort();
    names
}

/// Whether `state` has the service on. Absent means off.
pub fn enabled(state: &Value, name: &str) -> bool {
    state["services"][name]["enable"].as_bool().unwrap_or(false)
}

/// Fail for a name the catalog does not hold, naming the ones it does.
pub fn require_known(catalog: &[String], name: &str) -> Result<()> {
    if catalog.iter().any(|n| n == name) {
        return Ok(());
    }
    if catalog.is_empty() {
        bail!("unknown service '{name}': this release has no services");
    }
    bail!("unknown service '{name}'; known: {}", catalog.join(", "))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn catalog_lists_declared_names_sorted() {
        let schema = json!({"properties": {"services": {"properties": {"b": {}, "a": {}}}}});
        assert_eq!(catalog(&schema), ["a", "b"]);
        assert!(catalog(&json!({"properties": {}})).is_empty());
    }

    #[test]
    fn enabled_defaults_to_off() {
        let state = json!({"services": {"a": {"enable": true}, "b": {}}});
        assert!(enabled(&state, "a"));
        assert!(!enabled(&state, "b") && !enabled(&state, "c"));
    }

    #[test]
    fn unknown_names_are_refused_with_the_known_ones() {
        let known = vec!["a".to_string(), "b".to_string()];
        assert!(require_known(&known, "a").is_ok());
        let e = require_known(&known, "x").unwrap_err().to_string();
        assert!(e.contains("known: a, b"), "{e}");
        assert!(require_known(&[], "x").is_err());
    }
}
