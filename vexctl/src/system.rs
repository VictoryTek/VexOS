//! Building, switching and rolling back the running system: which generation
//! to move to, and whether it may take effect now or only at the next boot.

use anyhow::{anyhow, bail, Context, Result};
use std::{
    fs,
    os::{fd::AsFd, unix::fs::MetadataExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

/// Where the running system's profile lives; `system-N-link` entries sit here.
pub const PROFILE_DIR: &str = "/nix/var/nix/profiles";
pub const CURRENT_SYSTEM: &str = "/run/current-system";
/// Cleared by a reboot (/run is tmpfs); GUIs read it.
pub const REBOOT_REQUIRED: &str = "/run/reboot-required";

/// How a generation takes effect.
#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Activation {
    /// Applied to the running system.
    Switch,
    /// Made the boot default only, because applying it live would pull
    /// something out from under the running system.
    Boot,
}

impl Activation {
    pub fn as_str(self) -> &'static str {
        match self {
            Activation::Switch => "switch",
            Activation::Boot => "boot",
        }
    }
}

/// The store path display-manager.service resolves to in the built system at
/// `toplevel`; None when it has none. gdm, sddm and lightdm all name their unit
/// display-manager.service, so only the resolved path tells them apart (and
/// any change to the unit shows as a change).
pub fn display_manager(toplevel: &Path) -> Option<String> {
    let unit = toplevel.join("etc/systemd/system/display-manager.service");
    Some(fs::canonicalize(unit).ok()?.to_string_lossy().into_owned())
}

/// Whether the built system at `toplevel` mounts a tmpfs on /tmp.
fn tmpfs_on_tmp(toplevel: &Path) -> bool {
    toplevel.join("etc/systemd/system/tmp.mount").exists()
}

/// Whether the built system at `toplevel` runs ZFS.
fn has_zfs(toplevel: &Path) -> bool {
    toplevel
        .join("etc/systemd/system/zfs-mount.service")
        .exists()
}

/// Three changes cannot be applied live: ZFS appearing, whose kernel module
/// modprobe looks for in the booted system only; a different display manager
/// (or none against one), which would end the running session; and /tmp leaving
/// a tmpfs behind, whose unmount stops the units that need /tmp, D-Bus among
/// them.
pub fn decide(current: &Path, new: &Path) -> Activation {
    if display_manager(current) != display_manager(new)
        || (tmpfs_on_tmp(current) && !tmpfs_on_tmp(new))
        || (!has_zfs(current) && has_zfs(new))
    {
        Activation::Boot
    } else {
        Activation::Switch
    }
}

/// The generation numbers in `dir`, from its `system-N-link` entries, ascending.
pub fn generations(dir: &Path) -> Result<Vec<u64>> {
    let mut found = vec![];
    for entry in fs::read_dir(dir).with_context(|| format!("cannot read {}", dir.display()))? {
        let name = entry?.file_name().to_string_lossy().into_owned();
        if let Some(n) = name
            .strip_prefix("system-")
            .and_then(|r| r.strip_suffix("-link"))
            .and_then(|n| n.parse().ok())
        {
            found.push(n);
        }
    }
    found.sort_unstable();
    Ok(found)
}

/// The generation `<dir>/system` points to.
pub fn current_generation(dir: &Path) -> Result<u64> {
    let target = fs::read_link(dir.join("system"))
        .with_context(|| format!("{} has no system profile", dir.display()))?;
    target
        .file_name()
        .and_then(|n| n.to_str())
        .and_then(|n| {
            n.strip_prefix("system-")?
                .strip_suffix("-link")?
                .parse()
                .ok()
        })
        .ok_or_else(|| anyhow!("cannot read a generation number from {}", target.display()))
}

#[derive(Clone, Copy)]
pub enum Direction {
    Previous,
    Next,
}

/// The generation next to `current`, if there is one.
pub fn neighbour(gens: &[u64], current: u64, dir: Direction) -> Option<u64> {
    match dir {
        Direction::Previous => gens.iter().rev().find(|g| **g < current).copied(),
        Direction::Next => gens.iter().find(|g| **g > current).copied(),
    }
}

/// One command a subcommand runs, in order.
pub type Step = Vec<String>;

pub fn step<const N: usize>(parts: [&str; N]) -> Step {
    parts.iter().map(|s| s.to_string()).collect()
}

/// Whether this process may change the system.
pub fn is_root() -> bool {
    fs::metadata("/proc/self")
        .map(|m| m.uid() == 0)
        .unwrap_or(false)
}

pub fn require_root() -> Result<()> {
    if !is_root() {
        bail!("this changes the running system: run it as root (sudo vex <recipe>)");
    }
    Ok(())
}

/// Run `step`. Its output goes to stderr when `quiet_stdout`, so `--json`
/// keeps stdout to one object.
pub fn run(step: &Step, quiet_stdout: bool) -> Result<()> {
    let (prog, args) = step.split_first().expect("a step has a program");
    let mut cmd = Command::new(prog);
    cmd.args(args);
    if quiet_stdout {
        cmd.stdout(Stdio::from(std::io::stderr().as_fd().try_clone_to_owned()?));
    }
    let status = cmd.status().with_context(|| format!("cannot run {prog}"))?;
    if !status.success() {
        bail!("`{}` failed ({status})", step.join(" "));
    }
    Ok(())
}

/// Run `step` with `input` on its stdin; the input stays out of the process list.
pub fn run_with_stdin(step: &Step, input: &str, quiet_stdout: bool) -> Result<()> {
    use std::io::Write;
    let (prog, args) = step.split_first().expect("a step has a program");
    let mut cmd = Command::new(prog);
    cmd.args(args).stdin(Stdio::piped());
    if quiet_stdout {
        cmd.stdout(Stdio::from(std::io::stderr().as_fd().try_clone_to_owned()?));
    }
    let mut child = cmd.spawn().with_context(|| format!("cannot run {prog}"))?;
    child
        .stdin
        .take()
        .expect("piped")
        .write_all(input.as_bytes())
        .with_context(|| format!("cannot write to {prog}"))?;
    let status = child.wait()?;
    if !status.success() {
        bail!("`{}` failed ({status})", step.join(" "));
    }
    Ok(())
}

/// Run `step` and return what it printed.
pub fn capture(step: &Step) -> Result<String> {
    let (prog, args) = step.split_first().expect("a step has a program");
    let out = Command::new(prog)
        .args(args)
        .stderr(Stdio::inherit())
        .output()
        .with_context(|| format!("cannot run {prog}"))?;
    if !out.status.success() {
        bail!("`{}` failed ({})", step.join(" "), out.status);
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

/// Run `step` and return what it printed on stderr (where `nix build --dry-run`
/// writes its plan).
pub fn capture_stderr(step: &Step) -> Result<String> {
    let (prog, args) = step.split_first().expect("a step has a program");
    let out = Command::new(prog)
        .args(args)
        .stdout(Stdio::null())
        .output()
        .with_context(|| format!("cannot run {prog}"))?;
    let text = String::from_utf8_lossy(&out.stderr).into_owned();
    if !out.status.success() {
        bail!(
            "`{}` failed ({}):\n{}",
            step.join(" "),
            out.status,
            text.trim()
        );
    }
    Ok(text)
}

/// The commands that make `toplevel` take effect as `how` says.
pub fn activation_steps(toplevel: &Path, how: Activation) -> Vec<Step> {
    let switch = toplevel.join("bin/switch-to-configuration");
    let switch = switch.to_string_lossy();
    vec![step([&switch, how.as_str()])]
}

pub fn profile_system(profile_dir: &Path) -> PathBuf {
    profile_dir.join("system")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    /// A built system with a display manager whose unit is `unit`.
    fn toplevel(root: &Path, name: &str, unit: Option<&str>) -> PathBuf {
        let top = root.join(name);
        let systemd = top.join("etc/systemd/system");
        fs::create_dir_all(&systemd).unwrap();
        if let Some(unit) = unit {
            let real = root.join(format!("{name}-store")).join(unit);
            fs::create_dir_all(real.parent().unwrap()).unwrap();
            fs::write(&real, "").unwrap();
            symlink(&real, systemd.join("display-manager.service")).unwrap();
        }
        top
    }

    #[test]
    fn display_manager_is_the_resolved_unit() {
        let d = tempfile::tempdir().unwrap();
        let gdm = toplevel(d.path(), "a", Some("display-manager.service"));
        let sddm = toplevel(d.path(), "b", Some("display-manager.service"));
        let headless = toplevel(d.path(), "c", None);
        let (a, b) = (display_manager(&gdm), display_manager(&sddm));
        assert!(a.is_some() && b.is_some());
        // Same unit name, different units: a gdm to sddm swap must not look unchanged.
        assert_ne!(a, b);
        assert_eq!(display_manager(&headless), None);
    }

    #[test]
    fn same_manager_switches_live() {
        let d = tempfile::tempdir().unwrap();
        let gdm = toplevel(d.path(), "a", Some("display-manager.service"));
        let headless = toplevel(d.path(), "b", None);
        assert_eq!(decide(&gdm, &gdm), Activation::Switch);
        assert_eq!(decide(&headless, &headless), Activation::Switch);
    }

    #[test]
    fn a_changed_added_or_removed_manager_waits_for_boot() {
        let d = tempfile::tempdir().unwrap();
        let gdm = toplevel(d.path(), "a", Some("display-manager.service"));
        let other = toplevel(d.path(), "b", Some("display-manager.service"));
        let headless = toplevel(d.path(), "c", None);
        assert_eq!(decide(&gdm, &other), Activation::Boot);
        assert_eq!(decide(&headless, &gdm), Activation::Boot);
        assert_eq!(decide(&gdm, &headless), Activation::Boot);
    }

    #[test]
    fn adding_zfs_waits_for_boot_and_dropping_it_does_not() {
        let d = tempfile::tempdir().unwrap();
        let plain = toplevel(d.path(), "a", None);
        let zfs = toplevel(d.path(), "b", None);
        fs::write(zfs.join("etc/systemd/system/zfs-mount.service"), "").unwrap();
        assert_eq!(decide(&plain, &zfs), Activation::Boot);
        assert_eq!(decide(&zfs, &zfs), Activation::Switch);
        assert_eq!(decide(&zfs, &plain), Activation::Switch);
    }

    #[test]
    fn dropping_the_tmpfs_on_tmp_waits_for_boot_and_adding_it_does_not() {
        let d = tempfile::tempdir().unwrap();
        let plain = toplevel(d.path(), "a", None);
        let tmpfs = toplevel(d.path(), "b", None);
        fs::write(tmpfs.join("etc/systemd/system/tmp.mount"), "").unwrap();
        assert_eq!(decide(&tmpfs, &plain), Activation::Boot);
        assert_eq!(decide(&plain, &tmpfs), Activation::Switch);
    }

    #[test]
    fn generations_sort_numerically_and_ignore_other_entries() {
        let d = tempfile::tempdir().unwrap();
        for n in [
            "system-2-link",
            "system-10-link",
            "system-9-link",
            "system",
            "other-3-link",
        ] {
            symlink("/nowhere", d.path().join(n)).unwrap();
        }
        assert_eq!(generations(d.path()).unwrap(), vec![2, 9, 10]);
    }

    #[test]
    fn current_generation_follows_the_system_link() {
        let d = tempfile::tempdir().unwrap();
        symlink("system-9-link", d.path().join("system")).unwrap();
        assert_eq!(current_generation(d.path()).unwrap(), 9);
    }

    #[test]
    fn neighbours_skip_deleted_generations() {
        let gens = [2, 5, 9];
        assert_eq!(neighbour(&gens, 9, Direction::Previous), Some(5));
        assert_eq!(neighbour(&gens, 5, Direction::Next), Some(9));
        assert_eq!(neighbour(&gens, 2, Direction::Previous), None);
        assert_eq!(neighbour(&gens, 9, Direction::Next), None);
        assert_eq!(neighbour(&gens, 6, Direction::Previous), Some(5));
    }
}
