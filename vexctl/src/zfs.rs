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

/// Refuse a disk that holds anything. zpool looks at the filesystems of a GPT
/// disk only, and would overwrite the partitions of an MBR one.
fn blank(disk: &str) -> Result<()> {
    // One name in that directory: `..` would lead anywhere.
    let name = disk.strip_prefix(BY_ID).unwrap_or_default();
    if name.is_empty() || name == ".." || name.contains('/') {
        bail!("name a new disk as {BY_ID}… (`vex disks` lists them)");
    }
    let found = system::capture(&system::step(["wipefs", "--noheadings", disk]))?;
    if !found.is_empty() {
        bail!("{disk} is not empty:\n{found}\n`vex disk-wipe {disk}` erases it");
    }
    Ok(())
}

/// Check a vdev layout: groups and empty disks.
fn blank_layout(layout: &[String]) -> Result<()> {
    let mut disks = 0;
    for word in layout {
        if ["mirror", "raidz", "raidz1", "raidz2", "raidz3"].contains(&word.as_str()) {
            continue;
        }
        blank(word)?;
        disks += 1;
    }
    if disks == 0 {
        bail!("name the disks as {BY_ID}… (`vex disks` lists them)");
    }
    Ok(())
}

/// Add disks to a pool. Without `-f`, zpool refuses another redundancy than the
/// pool's.
pub fn add(pool: &str, layout: &[String], quiet: bool) -> Result<()> {
    blank_layout(layout)?;
    let mut step = system::step(["zpool", "add", pool]);
    step.extend_from_slice(layout);
    system::run(&step, quiet)
}

/// `zpool attach` or `zpool replace`: `old` is a disk of the pool, `new` is not.
pub fn join(verb: &str, pool: &str, old: &str, new: &str, quiet: bool) -> Result<()> {
    blank(new)?;
    system::run(&system::step(["zpool", verb, "--", pool, old, new]), quiet)
}

/// The `zpool create` of a pool mounted at /<pool>.
fn create_step(pool: &str, layout: &[String]) -> Step {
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
    step
}

/// Create a pool and list it. Returns whether the state changed.
pub fn create(doc: &mut Value, pool: &str, layout: &[String], quiet: bool) -> Result<bool> {
    let changed = register(doc, pool)?;
    check(doc)?;
    blank_layout(layout)?;
    system::run(&create_step(pool, layout), quiet)?;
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

/// Destroying takes the pool's name, typed once more.
fn confirm(pool: &str) -> Result<()> {
    eprintln!("Every file, dataset and snapshot in {pool} is lost for good.");
    eprint!("Type the pool name to destroy it: ");
    let mut answer = String::new();
    std::io::stdin()
        .read_line(&mut answer)
        .context("cannot read the answer")?;
    if answer.trim() != pool {
        bail!("that is not {pool}: nothing destroyed");
    }
    Ok(())
}

/// `zpool export` or `destroy` a pool and take it off the list. One that is not
/// imported is only taken off the list, and only by export.
pub fn release(doc: &mut Value, pool: &str, destroy: bool, quiet: bool) -> Result<bool> {
    // The build refuses Jellyfin's media mount on a pool that is not listed.
    let dir = format!("/{pool}");
    let jellyfin = &doc["services"]["jellyfin"];
    let used = jellyfin["enable"] == json!(true)
        && jellyfin["mediaMounts"]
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
    // Nothing happens to a pool whose change could not be written.
    state::check(doc)?;
    let found = imported(pool)?;
    if destroy {
        if !found {
            bail!("pool {pool} is not imported: nothing to destroy");
        }
        confirm(pool)?;
        system::run(&system::step(["zpool", "destroy", pool]), quiet)?;
    } else if found {
        system::run(&system::step(["zpool", "export", pool]), quiet)?;
    } else if !listed {
        bail!("pool {pool} is neither imported nor listed");
    }
    Ok(listed)
}
