//! ZFS pools (docs/adr/0030-zfs-pools.md): run `zpool`, then record in the
//! state file which pools a boot imports. The state is checked before `zpool`
//! runs, so a refused change leaves the disks alone.

use crate::{path, state, system};
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::{fs, path::Path};
use system::Step;

const BY_ID: &str = "/dev/disk/by-id/";

/// Turn ZFS on. The host id is the given one, else the one the file has, else
/// taken from the machine id. Returns whether the state changed.
pub fn enable(doc: &mut Value, host_id: Option<&str>, machine_id: &Path) -> Result<bool> {
    let current = path::get(doc, "storage.zfs.hostId")?.and_then(Value::as_str);
    let id = match host_id.or(current) {
        Some(id) => id.to_string(),
        None => fs::read_to_string(machine_id)
            .with_context(|| format!("cannot read {}", machine_id.display()))?
            .chars()
            .take(8)
            .collect(),
    };
    let before = doc.clone();
    path::set(doc, "storage.zfs.hostId", json!(id))?;
    path::set(doc, "storage.zfs.enable", json!(true))?;
    Ok(*doc != before)
}

/// The pools a boot imports.
fn registered(doc: &Value) -> Vec<String> {
    doc["storage"]["zfs"]["pools"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|p| p.as_str().map(String::from))
        .collect()
}

/// Add `pool` to the list. Returns whether the state changed.
fn register(doc: &mut Value, pool: &str) -> Result<bool> {
    let mut pools = registered(doc);
    if pools.iter().any(|p| p == pool) {
        return Ok(false);
    }
    pools.push(pool.to_string());
    path::set(doc, "storage.zfs.pools", json!(pools))?;
    Ok(true)
}

/// Whether the file, as it would be written, is one VexOS builds.
fn check(doc: &Value) -> Result<()> {
    if doc["storage"]["zfs"]["enable"] != json!(true) {
        bail!("ZFS is off on this machine: run `vex zfs-enable` first");
    }
    let problems = state::validate(doc)?;
    if !problems.is_empty() {
        return Err(state::Invalid(problems).into());
    }
    Ok(())
}

fn imported(pool: &str) -> Result<bool> {
    let list = system::capture(&system::step(["zpool", "list", "-H", "-o", "name"]))?;
    Ok(list.lines().any(|line| line == pool))
}

/// The `zpool create` of a pool mounted at /<pool>. Without `-f`, zpool refuses
/// a disk that holds a filesystem or is part of a pool.
fn create_step(pool: &str, layout: &[String]) -> Result<Step> {
    let mut disks = 0;
    for word in layout {
        if word.starts_with(BY_ID) {
            disks += 1;
        } else if !["mirror", "raidz", "raidz1", "raidz2", "raidz3"].contains(&word.as_str()) {
            bail!("'{word}' is neither mirror or raidz[123] nor a disk named as {BY_ID}… (`vex disks` lists them)");
        }
    }
    if disks == 0 {
        bail!("name the disks of the pool as {BY_ID}… (`vex disks` lists them)");
    }
    let mountpoint = format!("mountpoint=/{pool}");
    let mut step: Step = [
        "zpool",
        "create",
        "-o",
        "ashift=12",
        "-O",
        "compression=lz4",
        "-O",
        "atime=off",
        "-O",
        "xattr=sa",
        "-O",
        "acltype=posixacl",
        "-O",
        &mountpoint,
        pool,
    ]
    .map(String::from)
    .to_vec();
    step.extend_from_slice(layout);
    Ok(step)
}

/// Create a pool and list it. Returns whether the state changed.
pub fn create(doc: &mut Value, pool: &str, layout: &[String], quiet: bool) -> Result<bool> {
    let step = create_step(pool, layout)?;
    let changed = register(doc, pool)?;
    check(doc)?;
    system::run(&step, quiet)?;
    Ok(changed)
}

/// Import a pool, unless it is already, and list it.
pub fn import(doc: &mut Value, pool: &str, force: bool, quiet: bool) -> Result<bool> {
    let changed = register(doc, pool)?;
    check(doc)?;
    if !imported(pool)? {
        let mut step = system::step(["zpool", "import", "-d", "/dev/disk/by-id"]);
        if force {
            step.push("-f".into());
        }
        step.push(pool.into());
        system::run(&step, quiet)?;
    }
    Ok(changed)
}

/// `zpool export` or `destroy` a pool and take it off the list. One that is not
/// imported is only taken off the list, and only by export.
pub fn release(doc: &mut Value, pool: &str, destroy: bool, quiet: bool) -> Result<bool> {
    // The build refuses a media mount on a pool that is not listed.
    let dir = format!("/{pool}");
    let used = doc["services"]["jellyfin"]["mediaMounts"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .any(|m| Path::new(m).starts_with(&dir));
    if used {
        bail!("services.jellyfin.mediaMounts has a directory in {dir}: remove it from the state file first");
    }
    let mut pools = registered(doc);
    let listed = pools.iter().any(|p| p == pool);
    pools.retain(|p| p != pool);
    if pools.is_empty() {
        path::unset(doc, "storage.zfs.pools")?;
    } else {
        path::set(doc, "storage.zfs.pools", json!(pools))?;
    }
    let found = imported(pool)?;
    if destroy {
        if !found {
            bail!("pool {pool} is not imported: nothing to destroy");
        }
        system::run(&system::step(["zpool", "destroy", pool]), quiet)?;
    } else if found {
        system::run(&system::step(["zpool", "export", pool]), quiet)?;
    } else if !listed {
        bail!("pool {pool} is neither imported nor listed");
    }
    Ok(listed)
}
