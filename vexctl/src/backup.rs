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
    /// Declared mounts the data lives on, all mounted before it is read.
    #[serde(default)]
    mounts: Vec<PathBuf>,
    /// Commands that make a running server read restored files.
    #[serde(default)]
    apply: Vec<Vec<String>>,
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

struct Mount {
    point: PathBuf,
    /// The device or share mounted there.
    source: String,
}

fn parse_mounts(mountinfo: &str) -> Vec<Mount> {
    mountinfo
        .lines()
        .filter_map(|l| {
            let (before, after) = l.split_once(" - ")?;
            Some(Mount {
                point: before.split(' ').nth(4)?.replace("\\040", " ").into(),
                source: after.split(' ').nth(1)?.to_string(),
            })
        })
        .collect()
}

/// The mount that holds `path`; of two on one point, the later one is on top.
fn mounted_on<'a>(mounts: &'a [Mount], path: &Path) -> Option<&'a Mount> {
    mounts
        .iter()
        .filter(|m| path.starts_with(&m.point))
        .max_by_key(|m| m.point.components().count())
}

/// Whether `path` is kept on the disk `/` is on, as a btrfs subvolume of it is.
fn on_system_disk(mounts: &[Mount], path: &Path) -> bool {
    let root = mounted_on(mounts, Path::new("/")).map(|m| &m.source);
    mounted_on(mounts, path).map(|m| &m.source) == root
}

fn read_mounts(cx: &Host) -> Result<Vec<Mount>> {
    let text = fs::read_to_string(&cx.mountinfo)
        .with_context(|| format!("cannot read {}", cx.mountinfo.display()))?;
    Ok(parse_mounts(&text))
}

/// Fail when a declared mount the service's data is on is not mounted.
fn require_mounted(mounts: &[Mount], service: &Service) -> Result<()> {
    let missing = service
        .mounts
        .iter()
        .find(|wanted| !mounts.iter().any(|m| m.point == **wanted));
    if let Some(m) = missing {
        bail!("{} is not mounted", m.display());
    }
    Ok(())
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
    if local.starts_with('/') && on_system_disk(&read_mounts(cx)?, Path::new(local)) {
        bail!(
            "{local} is on the system disk, where a backup is lost with the disk; \
             mount the backup disk or share first"
        );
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
    // Units an earlier run could not start again come first, so that their
    // names are not overwritten.
    start_stopped(cx)?;
    require_mounted(&read_mounts(cx)?, service)?;
    for file in &service.required {
        if !fs::metadata(file).is_ok_and(|m| m.len() > 0) {
            bail!(
                "{} is missing or empty, so nothing is backed up",
                file.display()
            );
        }
    }
    let running = running(&service.units)?;
    let stopped = stopped_file(cx);
    fs::write(&stopped, running.join("\n"))
        .with_context(|| format!("cannot write {}", stopped.display()))?;
    let summary = units(cx, "stop", &running).and_then(|()| {
        let mut command = cfg.restic(&["backup", "--json", "--quiet", "--tag", name]);
        command.extend(service.paths.iter().map(|p| p.display().to_string()));
        let output = system::capture(&command)?;
        // A system switch can start a unit while its data is being read.
        if let Some(unit) = self::running(&service.units)?.first() {
            bail!("{unit} was started while its data was read, so the backup is not complete");
        }
        Ok(output)
    });
    // Whatever happened, the services come back.
    start_stopped(cx)?;
    let id = snapshot_id(&summary?)?;
    system::run(&cfg.restic(&["tag", "--add", COMPLETE, &id]), cx.json)
}

/// The units that run or are starting.
fn running(units: &[String]) -> Result<Vec<String>> {
    let mut found = vec![];
    for unit in units {
        let state = system::capture(&step([
            "systemctl",
            "show",
            "--property=ActiveState",
            "--value",
            unit,
        ]))?;
        if !matches!(state.as_str(), "inactive" | "failed") {
            found.push(unit.clone());
        }
    }
    Ok(found)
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

fn start_stopped(cx: &Host) -> Result<()> {
    let file = stopped_file(cx);
    let Ok(text) = fs::read_to_string(&file) else {
        return Ok(());
    };
    let names: Vec<String> = text.lines().map(str::to_string).collect();
    units(cx, "start", &names)?;
    fs::remove_file(&file).with_context(|| format!("cannot remove {}", file.display()))
}

/// The unit's clean-up, for a run that was killed with the services down. A
/// backup or restore that holds the lock looks after them itself.
pub fn resume(cx: &Host) -> Result<()> {
    match lock(cx) {
        Ok(_lock) => start_stopped(cx),
        Err(_) => Ok(()),
    }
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
    // A killed backup's clean-up stands back while this holds the lock.
    start_stopped(cx)?;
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
    require_mounted(&mounts, service)?;
    for dir in &service.paths {
        if !dir.is_dir() {
            bail!("{} is not a directory: enable {name} first", dir.display());
        }
        if let Some(m) = mounts.iter().find(|m| m.point.starts_with(dir)) {
            bail!(
                "{} is a mount point, so the data cannot be swapped",
                m.point.display()
            );
        }
    }
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    // New names on every run: nothing that is already there is written over.
    let staged: Vec<PathBuf> = service
        .paths
        .iter()
        .map(|d| beside(d, &format!("restore.{stamp}")))
        .collect();
    // A clock set back could repeat a name; what is there may be someone's data.
    for dir in &service.paths {
        for suffix in ["restore", "aside"] {
            let taken = beside(dir, &format!("{suffix}.{stamp}"));
            // A dangling link takes the name too.
            if taken.symlink_metadata().is_ok() {
                bail!("{} exists already; run the restore again", taken.display());
            }
        }
    }
    units(cx, "stop", &service.units)?;
    for (dir, staged) in service.paths.iter().zip(&staged) {
        let from = format!("{}:{}", snapshot.id, dir.display());
        let target = staged.display().to_string();
        let restored = system::run(
            &cfg.restic(&["restore", &from, "--target", &target, "--verify"]),
            cx.json,
        );
        if restored.is_err() {
            for dir in &service.paths {
                let _ = fs::remove_dir_all(beside(dir, &format!("restore.{stamp}")));
            }
        }
        restored?;
    }
    let mut aside = vec![];
    for (dir, staged) in service.paths.iter().zip(&staged) {
        let now = fs::metadata(dir)?;
        fs::set_permissions(staged, now.permissions())?;
        if service.reown {
            own(staged, now.uid(), now.gid())?;
        } else {
            lchown(staged, Some(now.uid()), Some(now.gid()))?;
        }
        // In one step, so that the data directory is never missing.
        let (from, to) = (staged.display().to_string(), dir.display().to_string());
        system::run(&step(["mv", "--exchange", "-T", &from, &to]), cx.json)?;
        let old = beside(dir, &format!("aside.{stamp}"));
        fs::rename(staged, &old)
            .with_context(|| format!("the old data stays in {}", staged.display()))?;
        aside.push(old);
    }
    // The data is restored by now: a failure says where the old data is.
    units(cx, "start", &service.units)
        .and_then(|()| {
            service
                .apply
                .iter()
                .try_for_each(|c| system::run(c, cx.json))
        })
        .with_context(|| {
            let old: Vec<String> = aside.iter().map(|p| p.display().to_string()).collect();
            format!(
                "{name} is restored, and the data it had is in {}, but",
                old.join(" and ")
            )
        })?;
    Ok((snapshot, aside))
}

/// `dir` with `.suffix` appended to its name.
fn beside(dir: &Path, suffix: &str) -> PathBuf {
    let mut name = dir.as_os_str().to_os_string();
    name.push(".");
    name.push(suffix);
    PathBuf::from(name)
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
    fn a_path_is_on_the_disk_of_its_deepest_mount() {
        let mounts = parse_mounts(
            "22 1 0:1 /@ / rw - btrfs /dev/vda2 rw\n\
             23 22 0:2 /@home /home rw - btrfs /dev/vda2 rw\n\
             40 22 0:3 / /mnt/backup rw - ext4 /dev/vdb rw\n\
             41 22 0:4 / /mnt/with\\040space rw shared:1 - ext4 /dev/vdc rw",
        );
        let on_system = |p: &str| on_system_disk(&mounts, Path::new(p));
        assert!(!on_system("/mnt/backup/restic"));
        assert!(!on_system("/mnt/with space/r"));
        assert!(on_system("/mnt/backup2/restic"));
        assert!(on_system("/home/me/restic"));
    }

    #[test]
    fn the_snapshot_is_read_from_restics_summary() {
        let out = "{\"message_type\":\"status\"}\n\
                   {\"message_type\":\"summary\",\"snapshot_id\":\"abc123\"}";
        assert_eq!(snapshot_id(out).unwrap(), "abc123");
        assert!(snapshot_id("").is_err());
    }
}
