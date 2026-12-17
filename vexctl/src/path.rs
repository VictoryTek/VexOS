//! Dotted-key access into a JSON value: `boot.loader`, `user.name`.

use anyhow::{bail, Result};
use serde_json::{Map, Value};

fn parts(key: &str) -> Result<Vec<&str>> {
    let parts: Vec<&str> = key.split('.').collect();
    if parts.iter().any(|p| p.is_empty()) {
        bail!("invalid key '{key}': empty segment");
    }
    Ok(parts)
}

pub fn get<'a>(root: &'a Value, key: &str) -> Result<Option<&'a Value>> {
    let mut cur = root;
    for p in parts(key)? {
        match cur.get(p) {
            Some(v) => cur = v,
            None => return Ok(None),
        }
    }
    Ok(Some(cur))
}

/// Set `key` to `value`, creating intermediate objects. Fails when an
/// intermediate exists and is not an object.
pub fn set(root: &mut Value, key: &str, value: Value) -> Result<()> {
    let parts = parts(key)?;
    let (last, init) = parts.split_last().expect("parts is never empty");
    let mut cur = root;
    for p in init {
        let obj = cur
            .as_object_mut()
            .ok_or_else(|| anyhow::anyhow!("'{p}' is inside a value that is not an object"))?;
        cur = obj
            .entry((*p).to_string())
            .or_insert_with(|| Value::Object(Map::new()));
    }
    let obj = cur
        .as_object_mut()
        .ok_or_else(|| anyhow::anyhow!("parent of '{last}' is not an object"))?;
    obj.insert((*last).to_string(), value);
    Ok(())
}

/// Remove `key`; returns whether it existed. Empty parent objects left behind
/// are removed too, so unsetting the last `boot.*` key drops `boot`.
pub fn unset(root: &mut Value, key: &str) -> Result<bool> {
    let parts = parts(key)?;
    Ok(remove(root, &parts))
}

fn remove(cur: &mut Value, parts: &[&str]) -> bool {
    let Some(obj) = cur.as_object_mut() else {
        return false;
    };
    let (first, rest) = parts.split_first().expect("parts is never empty");
    if rest.is_empty() {
        return obj.shift_remove(*first).is_some();
    }
    let Some(child) = obj.get_mut(*first) else {
        return false;
    };
    let removed = remove(child, rest);
    if removed && child.as_object().is_some_and(Map::is_empty) {
        obj.shift_remove(*first);
    }
    removed
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn get_nested_and_missing() {
        let v = json!({"boot": {"loader": "grub"}});
        assert_eq!(get(&v, "boot.loader").unwrap(), Some(&json!("grub")));
        assert_eq!(get(&v, "boot.device").unwrap(), None);
        assert_eq!(get(&v, "nope.deeper").unwrap(), None);
    }

    #[test]
    fn rejects_empty_segments() {
        let v = json!({});
        assert!(get(&v, "a..b").is_err());
        assert!(get(&v, "").is_err());
    }

    #[test]
    fn set_creates_parents() {
        let mut v = json!({});
        set(&mut v, "boot.loader", json!("grub")).unwrap();
        assert_eq!(v, json!({"boot": {"loader": "grub"}}));
    }

    #[test]
    fn set_through_scalar_fails() {
        let mut v = json!({"hostName": "a"});
        assert!(set(&mut v, "hostName.x", json!(1)).is_err());
    }

    #[test]
    fn unset_prunes_empty_parents() {
        let mut v = json!({"boot": {"loader": "grub"}, "role": "desktop"});
        assert!(unset(&mut v, "boot.loader").unwrap());
        assert_eq!(v, json!({"role": "desktop"}));
        assert!(!unset(&mut v, "boot.loader").unwrap());
    }
}
