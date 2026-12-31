//! Restic backups of the services' data, and their restore
//! (docs/adr/0029-restic-backups.md). core/backup.nix writes what to back up.

use crate::system::{self, step, Step};
use anyhow::{anyhow, bail, Context, Result};
use serde::Deserialize;
use serde_json::Value;
use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    os::unix::fs::{lchown, MetadataExt},
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

/// The snapshot tag of a backup that read every file. Only these are kept by
/// the retention rule and restored.
const COMPLETE: &str = "complete";

const RETENTION: [&str; 6] = [
    "--keep-daily",
    "7",
    "--keep-weekly",
    "4",
    "--keep-monthly",
    "3",
];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Config {
    repository: String,
    password_file: String,
    services: BTreeMap<String, Service>,
}

#[derive(Deserialize)]
struct Service {
    /// Directories holding the data.
    paths: Vec<PathBuf>,
    /// Units that write the data, stopped while it is read or replaced.
    units: Vec<String>,
    /// Files that exist once the service has run. A missing or empty one means
    /// the data is not there, as with its disk not mounted.
    required: Vec<PathBuf>,
    /// The service's user number differs between machines: restored files go
    /// to the owner the directory has here.
    reown: bool,
}

pub struct Snapshot {
    pub service: String,
    pub id: String,
    pub time: String,
}

/// Where the settings and the machine are read from.
pub struct Host {
    pub runtime_dir: PathBuf,
    pub mountinfo: PathBuf,
    pub json: bool,
}

pub fn load(file: &Path) -> Result<Config> {
    let text = fs::read_to_string(file).with_context(|| {
        format!(
            "cannot read {}: backups are off until backup.repository and backup.passwordFile are set",
            file.display()
        )
    })?;
    serde_json::from_str(&text).with_context(|| format!("{} is not readable", file.display()))
}

impl Config {
    fn restic(&self, args: &[&str]) -> Step {
        let mut s = step([
            "restic",
            "--repo",
            &self.repository,
            "--password-file",
            &self.password_file,
        ]);
        s.extend(args.iter().map(|a| a.to_string()));
        s
    }

    fn service(&self, name: &str) -> Result<&Service> {
        self.services.get(name).ok_or_else(|| {
            let known: Vec<&str> = self.services.keys().map(String::as_str).collect();
            anyhow!(
                "no data is backed up for '{name}'; enabled services: {}",
                known.join(", ")
            )
        })
    }

    fn snapshots(&self, name: &str) -> Result<Vec<Value>> {
        let out = system::capture(&self.restic(&["snapshots", "--json", "--tag", name]))?;
        serde_json::from_str(&out).context("cannot read restic's snapshot list")
    }

    /// The complete snapshots of `name`, oldest first.
    fn complete(&self, name: &str) -> Result<Vec<Snapshot>> {
        let mut found: Vec<Snapshot> = self
            .snapshots(name)?
            .iter()
            .filter(|s| is_complete(s))
            .map(|s| Snapshot {
                service: name.to_string(),
                id: s["id"].as_str().unwrap_or_default().to_string(),
                time: s["time"].as_str().unwrap_or_default().to_string(),
            })
            .collect();
        found.sort_by(|a, b| a.time.cmp(&b.time));
        Ok(found)
    }
}

fn is_complete(snapshot: &Value) -> bool {
    snapshot["tags"]
        .as_array()
        .is_some_and(|t| t.iter().any(|t| t == COMPLETE))
}

/// The mount points listed in a mountinfo file.
fn mount_points(mountinfo: &str) -> Vec<PathBuf> {
    mountinfo
        .lines()
        .filter_map(|l| l.split(' ').nth(4))
        .map(|p| PathBuf::from(p.replace("\\040", " ")))
        .collect()
}

/// The mount point of the filesystem that holds `path`.
fn mounted_on(mounts: &[PathBuf], path: &Path) -> PathBuf {
    mounts
        .iter()
        .filter(|m| path.starts_with(m))
        .max_by_key(|m| m.components().count())
        .cloned()
        .unwrap_or_else(|| PathBuf::from("/"))
}

fn read_mounts(cx: &Host) -> Result<Vec<PathBuf>> {
    let text = fs::read_to_string(&cx.mountinfo)
        .with_context(|| format!("cannot read {}", cx.mountinfo.display()))?;
    Ok(mount_points(&text))
}

/// Holds off a second backup or restore until dropped.
fn lock(cx: &Host) -> Result<File> {
    let path = cx.runtime_dir.join("vexos-backup.lock");
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .with_context(|| format!("cannot open {}: run this with sudo", path.display()))?;
    file.try_lock()
        .map_err(|_| anyhow!("a backup or restore is already running"))?;
    Ok(file)
}

/// Create the repository. Nothing else ever does: a backup disk that is not
/// mounted then fails the run instead of filling the system disk.
pub fn init(cfg: &Config, cx: &Host) -> Result<()> {
    let local = cfg
        .repository
        .strip_prefix("local:")
        .unwrap_or(&cfg.repository);
    if local.starts_with('/') {
        let mounts = read_mounts(cx)?;
        if mounted_on(&mounts, Path::new(local)) == Path::new("/") {
            bail!(
                "{local} is on the system disk, where a backup is lost with the disk; \
                 mount the backup disk or share first"
            );
        }
    }
    system::run(&cfg.restic(&["init"]), cx.json)
}

pub fn list(cfg: &Config) -> Result<Vec<Snapshot>> {
    let mut all = vec![];
    for name in cfg.services.keys() {
        all.extend(cfg.complete(name)?);
    }
    Ok(all)
}

/// The services saved, and each that failed with why.
pub type Outcomes = (Vec<String>, Vec<(String, String)>);

/// Back up every service. One that fails does not stop the others; the result
/// holds the ones saved and what went wrong with the rest.
pub fn now(cfg: &Config, cx: &Host) -> Result<Outcomes> {
    let _lock = lock(cx)?;
    // A lock a killed run left behind would block the retention step.
    system::run(&cfg.restic(&["unlock"]), cx.json)
        .context("the repository cannot be opened; `vex backup-init` creates a new one")?;
    let (mut saved, mut failed) = (vec![], vec![]);
    for (name, service) in &cfg.services {
        let result = save(cfg, cx, name, service).and_then(|()| retain(cfg, cx, name));
        match result {
            Ok(()) => saved.push(name.clone()),
            Err(e) => failed.push((name.clone(), format!("{e:#}"))),
        }
    }
    if !saved.is_empty() {
        system::run(&cfg.restic(&["prune"]), cx.json)?;
    }
    Ok((saved, failed))
}

fn save(cfg: &Config, cx: &Host, name: &str, service: &Service) -> Result<()> {
    for file in &service.required {
        if !fs::metadata(file).is_ok_and(|m| m.len() > 0) {
            bail!(
                "{} is missing or empty, so nothing is backed up",
                file.display()
            );
        }
    }
    let running: Vec<String> = service
        .units
        .iter()
        .filter(|u| system::run(&step(["systemctl", "is-active", "--quiet", u]), true).is_ok())
        .cloned()
        .collect();
    let stopped = stopped_file(cx);
    fs::write(&stopped, running.join("\n"))
        .with_context(|| format!("cannot write {}", stopped.display()))?;
    let summary = units(cx, "stop", &running).and_then(|()| {
        let mut command = cfg.restic(&["backup", "--json", "--quiet", "--tag", name]);
        command.extend(service.paths.iter().map(|p| p.display().to_string()));
        system::capture(&command)
    });
    // Whatever happened, the services come back.
    resume(cx)?;
    let id = snapshot_id(&summary?)?;
    system::run(&cfg.restic(&["tag", "--add", COMPLETE, &id]), cx.json)
}

fn snapshot_id(output: &str) -> Result<String> {
    output
        .lines()
        .filter_map(|l| serde_json::from_str::<Value>(l).ok())
        .find_map(|v| v["snapshot_id"].as_str().map(str::to_string))
        .context("restic named no snapshot")
}

/// Drop the snapshots of failed runs and those the retention rule lets go.
fn retain(cfg: &Config, cx: &Host, name: &str) -> Result<()> {
    let partial: Vec<String> = cfg
        .snapshots(name)?
        .iter()
        .filter(|s| !is_complete(s))
        .filter_map(|s| s["id"].as_str().map(str::to_string))
        .collect();
    if !partial.is_empty() {
        let mut forget = cfg.restic(&["forget"]);
        forget.extend(partial);
        system::run(&forget, cx.json)?;
    }
    let tags = format!("{name},{COMPLETE}");
    let mut forget = cfg.restic(&["forget", "--tag", &tags, "--group-by", ""]);
    forget.extend(RETENTION.map(str::to_string));
    system::run(&forget, cx.json)
}

fn stopped_file(cx: &Host) -> PathBuf {
    cx.runtime_dir.join("vexos-backup.stopped")
}

fn units(cx: &Host, verb: &str, names: &[String]) -> Result<()> {
    if names.is_empty() {
        return Ok(());
    }
    let mut command = step(["systemctl", verb]);
    command.extend(names.iter().cloned());
    system::run(&command, cx.json)
}

/// Start what a backup stopped. Also the unit's clean-up, for a run that was
/// killed while the services were down.
pub fn resume(cx: &Host) -> Result<()> {
    let file = stopped_file(cx);
    let Ok(text) = fs::read_to_string(&file) else {
        return Ok(());
    };
    let names: Vec<String> = text.lines().map(str::to_string).collect();
    units(cx, "start", &names)?;
    fs::remove_file(&file).with_context(|| format!("cannot remove {}", file.display()))
}

/// Put a complete snapshot of `name` in place of its data. Returns the snapshot
/// and where the data it replaced went. The services stay stopped when the
/// backup cannot be read, with the data unchanged.
pub fn restore(
    cfg: &Config,
    cx: &Host,
    name: &str,
    wanted: &str,
) -> Result<(Snapshot, Vec<PathBuf>)> {
    let service = cfg.service(name)?;
    let _lock = lock(cx)?;
    let mut found = cfg.complete(name)?;
    let snapshot = if wanted == "latest" {
        found.pop()
    } else {
        found.into_iter().find(|s| s.id.starts_with(wanted))
    };
    let snapshot = snapshot.with_context(|| {
        format!("the repository has no complete backup '{wanted}' of {name}; see `vex backups`")
    })?;
    let mounts = read_mounts(cx)?;
    for dir in &service.paths {
        if !dir.is_dir() {
            bail!("{} is not a directory: enable {name} first", dir.display());
        }
        if let Some(m) = mounts.iter().find(|m| m.starts_with(dir)) {
            bail!(
                "{} is a mount point, so the data cannot be swapped",
                m.display()
            );
        }
    }
    units(cx, "stop", &service.units)?;
    for dir in &service.paths {
        let staged = beside(dir, "restore");
        remove(&staged)?;
        let from = format!("{}:{}", snapshot.id, dir.display());
        let target = staged.display().to_string();
        system::run(
            &cfg.restic(&["restore", &from, "--target", &target, "--verify"]),
            cx.json,
        )?;
    }
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    let mut aside = vec![];
    for dir in &service.paths {
        let staged = beside(dir, "restore");
        let now = fs::metadata(dir)?;
        fs::set_permissions(&staged, now.permissions())?;
        if service.reown {
            own(&staged, now.uid(), now.gid())?;
        } else {
            lchown(&staged, Some(now.uid()), Some(now.gid()))?;
        }
        let old = beside(dir, &format!("aside.{stamp}"));
        fs::rename(dir, &old).with_context(|| format!("cannot move {} aside", dir.display()))?;
        fs::rename(&staged, dir)
            .with_context(|| format!("cannot move the restored data to {}", dir.display()))?;
        aside.push(old);
    }
    units(cx, "start", &service.units)?;
    Ok((snapshot, aside))
}

/// `dir` with `.suffix` appended to its name.
fn beside(dir: &Path, suffix: &str) -> PathBuf {
    let mut name = dir.as_os_str().to_os_string();
    name.push(".");
    name.push(suffix);
    PathBuf::from(name)
}

fn remove(dir: &Path) -> Result<()> {
    match fs::remove_dir_all(dir) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            Err(e).with_context(|| format!("cannot remove {}", dir.display()))
        }
        _ => Ok(()),
    }
}

/// Give `path` and everything in it to `uid`:`gid`, following no link.
fn own(path: &Path, uid: u32, gid: u32) -> Result<()> {
    lchown(path, Some(uid), Some(gid))
        .with_context(|| format!("cannot change the owner of {}", path.display()))?;
    if fs::symlink_metadata(path)?.is_dir() {
        for entry in fs::read_dir(path)? {
            own(&entry?.path(), uid, gid)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_path_belongs_to_its_deepest_mount() {
        let info = "22 1 0:1 / / rw - ext4 /dev/vda rw\n\
                    40 22 0:2 / /mnt/backup rw - ext4 /dev/vdb rw\n\
                    41 22 0:3 / /mnt/with\\040space rw - ext4 /dev/vdc rw";
        let mounts = mount_points(info);
        let on = |p: &str| mounted_on(&mounts, Path::new(p));
        assert_eq!(on("/mnt/backup/restic"), Path::new("/mnt/backup"));
        assert_eq!(on("/mnt/backup2/restic"), Path::new("/"));
        assert_eq!(on("/mnt/with space/r"), Path::new("/mnt/with space"));
    }

    #[test]
    fn the_snapshot_is_read_from_restics_summary() {
        let out = "{\"message_type\":\"status\"}\n\
                   {\"message_type\":\"summary\",\"snapshot_id\":\"abc123\"}";
        assert_eq!(snapshot_id(out).unwrap(), "abc123");
        assert!(snapshot_id("").is_err());
    }
}
