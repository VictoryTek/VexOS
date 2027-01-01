//! The mergerfs pool and its SnapRAID parity disks
//! (docs/adr/0031-mergerfs-snapraid.md): format a disk or read the filesystem
//! it has, then record it in the state file. The state is checked before a disk
//! is touched.

use crate::{disk, path, state, system};
use anyhow::{anyhow, bail, Context, Result};
use serde_json::{json, Value};
use std::{fs, io::ErrorKind, path::Path};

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

/// SnapRAID refuses a parity that names a disk its configuration does not, so
/// a pool disk leaves the parity first: a sync that takes it as empty, by the
/// configuration of the running system with an empty directory in its place.
/// The disk itself is not read, so a dead one can go.
fn forget(kept: &Value, name: &str, conf: &Path, quiet: bool) -> Result<()> {
    let Ok(text) = fs::read_to_string(conf) else {
        return Ok(());
    };
    let gone = format!("/mnt/{name}/");
    if !text
        .lines()
        .any(|l| l.starts_with("data ") && l.ends_with(&gone))
    {
        return Ok(());
    }
    let mut mounts = vec![];
    for kind in [Kind::Data, Kind::Parity] {
        for entry in list(kept, kind)? {
            mounts.push(format!(
                "/mnt/{}",
                entry["name"].as_str().unwrap_or_default()
            ));
        }
    }
    // A disk that is not mounted would look empty too, and lose its parity.
    for mount in &mounts {
        system::run(&system::step(["mountpoint", "-q", mount]), quiet)
            .map_err(|_| anyhow!("{mount} is not mounted: mount or remove it first"))?;
    }
    let dir = std::env::temp_dir().join(format!("vexctl-snapraid-{}", std::process::id()));
    let empty = dir.join("empty");
    fs::create_dir(&dir)?;
    fs::create_dir(&empty)?;
    let listed = |path: &str| mounts.iter().any(|m| path.starts_with(&format!("{m}/")));
    let mut new = String::new();
    for line in text.lines() {
        let path = line.rsplit(' ').next().unwrap_or_default();
        if line.starts_with("data ") && path == gone {
            let keyword = &line[..line.len() - path.len()];
            new.push_str(&format!("{keyword}{}/\n", empty.display()));
        } else if (line.starts_with("data ") || line.starts_with("content ")) && !listed(path) {
            continue;
        } else {
            new.push_str(line);
            new.push('\n');
        }
    }
    let file = dir.join("snapraid.conf");
    let result = fs::write(&file, new).map_err(Into::into).and_then(|()| {
        eprintln!(
            "Taking {name} out of the parity. This reads the other disks and can take hours."
        );
        let mut step = system::step(["snapraid", "-c"]);
        step.push(file.display().to_string());
        step.extend(["--force-empty".into(), "sync".into()]);
        system::run(&step, quiet)
    });
    let _ = fs::remove_dir_all(&dir);
    result
}

/// Take a disk off its list. It keeps its files.
pub fn remove(doc: &mut Value, name: &str, conf: &Path, quiet: bool) -> Result<()> {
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
        forget(&new, name, conf, quiet)?;
    }
    *doc = new;
    Ok(())
}
