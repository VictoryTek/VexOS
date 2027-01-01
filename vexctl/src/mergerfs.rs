//! The mergerfs pool and its SnapRAID parity disks
//! (docs/adr/0031-mergerfs-snapraid.md): format a disk or read the filesystem
//! it has, then record it in the state file. The state is checked before a disk
//! is touched.

use crate::{disk, path, state, system};
use anyhow::{anyhow, bail, Context, Result};
use serde_json::{json, Value};
use std::{collections::BTreeSet, fs, io::ErrorKind, path::Path};

/// Which of the two lists of `storage.mergerfs` a disk is in.
#[derive(Clone, Copy, PartialEq)]
pub enum Kind {
    Data,
    Parity,
}

impl Kind {
    fn key(self) -> &'static str {
        match self {
            Kind::Data => "storage.mergerfs.disks",
            Kind::Parity => "storage.mergerfs.parity",
        }
    }

    fn prefix(self) -> &'static str {
        match self {
            Kind::Data => "disk",
            Kind::Parity => "parity",
        }
    }

    /// The kind a disk name such as `parity1` belongs to.
    fn of(name: &str) -> Kind {
        if name.starts_with("parity") {
            Kind::Parity
        } else {
            Kind::Data
        }
    }
}

fn list(doc: &Value, kind: Kind) -> Result<Vec<Value>> {
    Ok(path::get(doc, kind.key())?
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default())
}

fn store(doc: &mut Value, kind: Kind, entries: Vec<Value>) -> Result<()> {
    if entries.is_empty() {
        path::unset(doc, kind.key())?;
    } else {
        path::set(doc, kind.key(), json!(entries))?;
    }
    Ok(())
}

fn number(entry: &Value, kind: Kind) -> u64 {
    entry["name"]
        .as_str()
        .and_then(|n| n.strip_prefix(kind.prefix()))
        .and_then(|n| n.parse().ok())
        .unwrap_or(0)
}

/// The lowest name of its kind that is free.
fn free_name(entries: &[Value], kind: Kind) -> String {
    let n = (1..)
        .find(|n| entries.iter().all(|e| number(e, kind) != *n))
        .expect("a list is shorter than the numbers");
    format!("{}{n}", kind.prefix())
}

/// Put `entry` in the list, in place of the one with its name, and check that
/// the file is still one VexOS builds.
fn put(doc: &mut Value, kind: Kind, entry: Value) -> Result<()> {
    let mut entries = list(doc, kind)?;
    entries.retain(|e| e["name"] != entry["name"]);
    entries.push(entry);
    entries.sort_by_key(|e| number(e, kind));
    store(doc, kind, entries)?;
    state::check(doc)
}

fn probe(tag: &str, disk: &str) -> Option<String> {
    let step = system::step(["blkid", "-p", "-s", tag, "-o", "value", disk]);
    // blkid fails on a disk with no such value.
    system::capture(&step).ok().filter(|v| !v.is_empty())
}

fn size(device: &str) -> Option<u64> {
    let step = system::step(["blockdev", "--getsize64", device]);
    system::capture(&step).ok()?.parse().ok()
}

/// SnapRAID needs a parity disk at least as large as every disk it protects.
/// A disk that is not there is not compared.
fn fits(doc: &Value, kind: Kind, new: &str) -> Result<()> {
    let other = match kind {
        Kind::Data => Kind::Parity,
        Kind::Parity => Kind::Data,
    };
    let Some(new_size) = size(new) else {
        return Ok(());
    };
    for entry in list(doc, other)? {
        let uuid = entry["uuid"].as_str().unwrap_or_default();
        let Some(other_size) = size(&format!("/dev/disk/by-uuid/{uuid}")) else {
            continue;
        };
        let (parity, data) = match kind {
            Kind::Data => (other_size, new_size),
            Kind::Parity => (new_size, other_size),
        };
        if parity < data {
            let name = entry["name"].as_str().unwrap_or_default();
            bail!("a parity disk must be at least as large as every pool disk: compare {new} and {name}");
        }
    }
    Ok(())
}

/// Format the empty `disk` with ext4 and record it under `name`.
fn format(doc: &mut Value, kind: Kind, name: &str, disk: &str, quiet: bool) -> Result<()> {
    // Nothing happens to a disk whose change could not be written.
    let placeholder = "00000000-0000-0000-0000-000000000000";
    put(
        &mut doc.clone(),
        kind,
        json!({ "name": name, "uuid": placeholder }),
    )?;
    disk::blank(disk)?;
    fits(doc, kind, disk)?;
    let mut step = system::step(["mkfs.ext4", "-q", "-F", "-L", name]);
    // No space set aside for root: parity needs what the data disks leave free.
    if kind == Kind::Parity {
        step.extend(["-m".into(), "0".into()]);
    }
    step.push(disk.into());
    system::run(&step, quiet)?;
    system::run(&system::step(["udevadm", "settle"]), quiet)?;
    let uuid = probe("UUID", disk).ok_or_else(|| anyhow!("cannot read the UUID of {disk}"))?;
    put(doc, kind, json!({ "name": name, "uuid": uuid }))
}

/// Format an empty disk and add it. Returns its name.
pub fn add(doc: &mut Value, kind: Kind, disk: &str, quiet: bool) -> Result<String> {
    if kind == Kind::Parity && list(doc, Kind::Data)?.is_empty() {
        bail!("add a pool disk first: there is nothing to protect");
    }
    let first_parity = kind == Kind::Parity && list(doc, kind)?.is_empty();
    let name = free_name(&list(doc, kind)?, kind);
    // The old file lists below are only reachable on mounted disks.
    if first_parity {
        mounted(doc, &[Kind::Data])?;
    }
    format(doc, kind, &name, disk, quiet)?;
    if first_parity {
        // What an earlier parity left on the pool disks names disks and levels
        // that may be gone, and SnapRAID would refuse to start over.
        for entry in list(doc, Kind::Data)? {
            let name = entry["name"].as_str().unwrap_or_default();
            let old = format!("/mnt/{name}/snapraid.content");
            match fs::remove_file(&old) {
                Err(e) if e.kind() != ErrorKind::NotFound => {
                    return Err(e).with_context(|| format!("cannot remove {old}"));
                }
                _ => {}
            }
        }
    }
    Ok(name)
}

/// Add a disk with the filesystem it has. Returns its name.
pub fn adopt(doc: &mut Value, kind: Kind, disk: &str) -> Result<String> {
    disk::by_id(disk)?;
    let fs_type = probe("TYPE", disk).filter(|t| t == "ext4" || t == "xfs");
    let (Some(fs_type), Some(uuid)) = (fs_type, probe("UUID", disk)) else {
        bail!("{disk} holds no ext4 or xfs filesystem");
    };
    for k in [Kind::Data, Kind::Parity] {
        if list(doc, k)?.iter().any(|e| e["uuid"] == json!(uuid)) {
            bail!("{disk} is already listed");
        }
    }
    fits(doc, kind, disk)?;
    let name = free_name(&list(doc, kind)?, kind);
    put(
        doc,
        kind,
        json!({ "name": name, "uuid": uuid, "fsType": fs_type }),
    )?;
    Ok(name)
}

fn listed(doc: &Value, name: &str) -> Result<()> {
    if !list(doc, Kind::of(name))?
        .iter()
        .any(|e| e["name"] == json!(name))
    {
        bail!("no disk is named {name}");
    }
    Ok(())
}

/// Format an empty disk and give it the place of `name`.
pub fn replace(doc: &mut Value, name: &str, disk: &str, quiet: bool) -> Result<()> {
    listed(doc, name)?;
    format(doc, Kind::of(name), name, disk, quiet)
}

/// The mounts of every listed disk, each of which must hold the filesystem
/// listed for it: SnapRAID takes the directory of an absent disk for an empty
/// disk, and a change that is not activated leaves the old disk mounted.
fn mounted(doc: &Value, kinds: &[Kind]) -> Result<Vec<String>> {
    let mut mounts = vec![];
    for &kind in kinds {
        for entry in list(doc, kind)? {
            let mount = format!("/mnt/{}", entry["name"].as_str().unwrap_or_default());
            let step = system::step(["findmnt", "-n", "-o", "UUID", &mount]);
            if system::capture(&step).ok().as_deref() != entry["uuid"].as_str() {
                bail!("{mount} does not hold the disk listed for it: run `vex rebuild`, or replace the disk");
            }
            mounts.push(mount);
        }
    }
    Ok(mounts)
}

const TIMERS: [&str; 2] = ["snapraid-sync.timer", "snapraid-scrub.timer"];

/// What changed on the disks that stay since the last sync, by a diff's log.
fn lost(log: &str, gone: &str) -> usize {
    log.lines()
        .filter_map(|l| {
            l.strip_prefix("scan:remove:")
                .or_else(|| l.strip_prefix("scan:update:"))
                // A file overwritten by another's content.
                .or_else(|| l.strip_prefix("scan:relocate:"))
        })
        .filter(|rest| rest.split(':').next() != Some(gone))
        .count()
}

/// SnapRAID refuses a parity that names a disk its configuration does not, so
/// a pool disk leaves the parity first: a sync that takes it as empty, by the
/// configuration of the running system with an empty directory in its place.
/// The disk itself is not read, so a dead one can go.
fn forget(kept: &Value, name: &str, conf: &Path, force: bool, quiet: bool) -> Result<()> {
    let text = fs::read_to_string(conf)
        .with_context(|| format!("cannot read {}: run `vex rebuild` first", conf.display()))?;
    let gone = format!("/mnt/{name}/");
    if !text
        .lines()
        .any(|l| l.starts_with("data ") && l.ends_with(&gone))
    {
        bail!(
            "{} does not have {name}: run `vex rebuild` first",
            conf.display()
        );
    }
    let mounts = mounted(kept, &[Kind::Data, Kind::Parity])?;
    let dir = std::env::temp_dir().join(format!("vexctl-snapraid-{}", std::process::id()));
    let empty = dir.join("empty");
    fs::create_dir(&dir)?;
    fs::create_dir(&empty)?;
    let listed = |path: &str| mounts.iter().any(|m| path.starts_with(&format!("{m}/")));
    let mut new = String::new();
    let mut data_name = String::new();
    for line in text.lines() {
        let path = line.rsplit(' ').next().unwrap_or_default();
        if line.starts_with("data ") && path == gone {
            data_name = line.split(' ').nth(1).unwrap_or_default().to_string();
            new.push_str(&format!("data {data_name} {}/\n", empty.display()));
        } else if (line.starts_with("data ") || line.starts_with("content ")) && !listed(path) {
            continue;
        } else {
            new.push_str(line);
            new.push('\n');
        }
    }
    let result = sync_without(&dir, &new, &data_name, name, force, quiet);
    let _ = fs::remove_dir_all(&dir);
    result
}

fn sync_without(
    dir: &Path,
    conf: &str,
    data_name: &str,
    name: &str,
    force: bool,
    quiet: bool,
) -> Result<()> {
    let file = dir.join("snapraid.conf");
    fs::write(&file, conf)?;
    let file = file.display().to_string();
    // The running system's syncs still name the disk and would put it back.
    // The rebuild starts the timers again.
    let mut stop = system::step(["systemctl", "stop"]);
    stop.extend(TIMERS.map(String::from));
    stop.extend([
        "snapraid-sync.service".into(),
        "snapraid-scrub.service".into(),
    ]);
    system::run(&stop, quiet)?;
    eprintln!(
        "The SnapRAID timers are stopped. If this is interrupted, `vex rebuild` starts them again."
    );
    let result = (|| {
        if !force {
            let log = dir.join("diff.log");
            let step = system::step(["snapraid", "-c", &file, "-l"]);
            let mut step = step;
            step.push(log.display().to_string());
            step.push("diff".into());
            // diff fails when there is any difference: the log says which.
            let ran = system::run(&step, quiet);
            let log = fs::read_to_string(&log).unwrap_or_default();
            if !log.contains("summary:exit:") {
                ran?;
                bail!("snapraid diff did not finish");
            }
            let n = lost(&log, data_name);
            if n > 0 {
                bail!("{n} files on the other disks were deleted or changed since the last sync, and this would give up restoring them: run `vex snapraid-sync` first (`vex mergerfs-remove-force {name}` goes on regardless)");
            }
        }
        eprintln!(
            "Taking {name} out of the parity. This reads the other disks and can take hours."
        );
        system::run(
            &system::step(["snapraid", "-c", &file, "--force-empty", "sync"]),
            quiet,
        )
    })();
    if result.is_err() {
        let mut start = system::step(["systemctl", "start"]);
        start.extend(TIMERS.map(String::from));
        let _ = system::run(&start, quiet);
    }
    result
}

/// Every listed disk is mounted, and the running system's SnapRAID names
/// exactly those, so that it writes to no disk that left and no bare directory.
fn applied(doc: &Value, conf: &Path) -> Result<()> {
    let listed: BTreeSet<String> = mounted(doc, &[Kind::Data, Kind::Parity])?
        .into_iter()
        .collect();
    let text = fs::read_to_string(conf)
        .with_context(|| format!("cannot read {}: run `vex rebuild` first", conf.display()))?;
    // `data d1 /mnt/disk1/` and `2-parity /mnt/parity2/snapraid.2-parity`.
    let named: BTreeSet<String> = text
        .lines()
        .filter(|l| {
            l.starts_with("data ") || l.split(' ').next().is_some_and(|k| k.ends_with("parity"))
        })
        .filter_map(|l| l.rsplit(' ').next()?.split('/').nth(2))
        .map(|name| format!("/mnt/{name}"))
        .collect();
    if listed != named {
        bail!(
            "{} is not of the disks listed: run `vex rebuild` first",
            conf.display()
        );
    }
    Ok(())
}

/// While the marker exists, no sync runs: it would take the files a recovery has
/// not restored yet for deleted ones.
fn not_recovering(marker: &Path) -> Result<()> {
    if marker.exists() {
        let name = fs::read_to_string(marker).unwrap_or_default();
        let name = name.trim();
        bail!("the recovery of {name} is not finished: run `vex snapraid-recover {name}` again, or give up the files still missing with `vex snapraid-recover-done`");
    }
    Ok(())
}

/// Let syncs run again.
pub fn recovered(marker: &Path) -> Result<()> {
    match fs::remove_file(marker) {
        Err(e) if e.kind() != ErrorKind::NotFound => {
            Err(e).with_context(|| format!("cannot remove {}", marker.display()))
        }
        _ => Ok(()),
    }
}

/// Restore the files of a replaced pool disk from the parity.
pub fn recover(doc: &Value, name: &str, conf: &Path, marker: &Path, quiet: bool) -> Result<()> {
    listed(doc, name)?;
    let Some(number) = name.strip_prefix("disk") else {
        bail!("only a pool disk has files to restore: `vex snapraid-rebuild-parity` writes a parity disk");
    };
    applied(doc, conf)?;
    if let Ok(other) = fs::read_to_string(marker) {
        if other.trim() != name {
            not_recovering(marker)?;
        }
    }
    // Kept until the fix succeeds, also over a reboot.
    if let Some(dir) = marker.parent() {
        fs::create_dir_all(dir)?;
    }
    fs::write(marker, format!("{name}\n"))
        .with_context(|| format!("cannot write {}", marker.display()))?;
    let disk = format!("d{number}");
    system::run(&system::step(["snapraid", "fix", "-d", &disk]), quiet)?;
    recovered(marker)
}

/// Write all parity again.
pub fn rebuild_parity(doc: &Value, conf: &Path, marker: &Path, quiet: bool) -> Result<()> {
    not_recovering(marker)?;
    if list(doc, Kind::Parity)?.is_empty() {
        bail!("there is no parity disk");
    }
    applied(doc, conf)?;
    system::run(&system::step(["snapraid", "--force-full", "sync"]), quiet)
}

/// Take a disk off its list. It keeps its files.
pub fn remove(
    doc: &mut Value,
    name: &str,
    conf: &Path,
    marker: &Path,
    force: bool,
    quiet: bool,
) -> Result<()> {
    listed(doc, name)?;
    let kind = Kind::of(name);
    let mut entries = list(doc, kind)?;
    let highest = entries.iter().map(|e| number(e, kind)).max().unwrap_or(0);
    let parity = !list(doc, Kind::Parity)?.is_empty();
    if kind == Kind::Parity && name != format!("parity{highest}") {
        bail!("remove parity{highest} first: parity disks are numbered without gaps (`mergerfs replace` swaps a failed one)");
    }
    if kind == Kind::Data && entries.len() == 1 {
        if parity {
            bail!("{name} is the last pool disk: remove the parity disks first");
        }
        // The build refuses Jellyfin's media mount on a pool that is gone.
        let jellyfin = &doc["services"]["jellyfin"];
        let used = jellyfin["enable"] == json!(true)
            && jellyfin["mediaMounts"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .any(|m| std::path::Path::new(m).starts_with("/storage"));
        if used {
            bail!("services.jellyfin.mediaMounts has a directory in /storage: remove it from the state file first");
        }
    }
    entries.retain(|e| e["name"] != json!(name));
    let mut new = doc.clone();
    store(&mut new, kind, entries)?;
    state::check(&new)?;
    if kind == Kind::Data && parity {
        not_recovering(marker)?;
        forget(&new, name, conf, force, quiet)?;
    }
    *doc = new;
    Ok(())
}
