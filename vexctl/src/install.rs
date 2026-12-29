//! `vexctl install`: the answers an install needs, the state file and the
//! commands built from them (docs/adr/0018-installer.md). The glue that runs
//! the commands is `install` in main.rs; everything decidable without a disk
//! lives here, so the tests cover it.

use anyhow::{anyhow, bail, Context, Result};
use clap::{Args, ValueEnum};
use serde_json::{json, Value};
use std::{
    collections::BTreeSet,
    fs,
    io::{BufRead, BufReader, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

use crate::system::{step, Step};

/// On the new system from formatting until the install has finished.
const UNFINISHED: &str = "etc/vexos-install-incomplete";
/// `O_EXCL` without `O_CREAT`: opening a block device that is in use (mounted,
/// swap, part of an array, pool or volume) fails with `EBUSY`, open(2).
const O_EXCL: i32 = 0o200;

/// Partition labels disko gives the layout's partitions (`disk-<disk>-<partition>`).
const ESP_LABEL: &str = "disk-main-ESP";
const ROOT_LABEL: &str = "disk-main-root";

#[derive(Clone, Copy, PartialEq, Eq, Debug, ValueEnum)]
pub enum Mode {
    /// A live ISO: partition a disk, then install onto it.
    Iso,
    /// An installed NixOS: switch it to VexOS in place.
    Existing,
}

impl Mode {
    pub fn as_str(self) -> &'static str {
        match self {
            Mode::Iso => "iso",
            Mode::Existing => "existing",
        }
    }
}

/// Every answer has a flag; an unset flag falls back to `VEXOS_ANSWER_<NAME>`
/// and then to a prompt (never with --yes).
#[derive(Args, Clone, Default)]
pub struct InstallArgs {
    /// Role of the machine, for example desktop.
    #[arg(long)]
    pub role: Option<String>,
    /// Disk to install to; ERASED (live ISO only).
    #[arg(long)]
    pub disk: Option<String>,
    /// Network host name.
    #[arg(long)]
    pub hostname: Option<String>,
    /// Login name of the primary user.
    #[arg(long)]
    pub user: Option<String>,
    /// crypt(3) hash of the user's password, for example from `mkpasswd -m yescrypt`.
    #[arg(long)]
    pub password_hash: Option<String>,
    /// System locale [default: en_US.UTF-8].
    #[arg(long)]
    pub locale: Option<String>,
    /// IANA time zone [default: the running system's, else UTC].
    #[arg(long)]
    pub timezone: Option<String>,
    /// limine or grub; grub only on BIOS [default: limine].
    #[arg(long)]
    pub bootloader: Option<String>,
    /// Disk the boot loader goes on, BIOS on an installed system only.
    #[arg(long)]
    pub boot_device: Option<String>,
    /// metal or qemu [default: detected].
    #[arg(long)]
    pub platform: Option<String>,
    /// yes or no: allow SSH password login [default: no].
    #[arg(long)]
    pub ssh_password_login: Option<String>,
    /// yes or no: the server role runs a desktop session [default: yes]. Server only.
    #[arg(long)]
    pub display: Option<String>,
    /// Reformat the disk even when an earlier attempt could be resumed.
    #[arg(long)]
    pub wipe: bool,
    /// Reboot when finished.
    #[arg(long, conflicts_with = "no_reboot")]
    pub reboot: bool,
    /// Do not reboot when finished.
    #[arg(long)]
    pub no_reboot: bool,
    /// Never prompt: every answer comes from a flag, the environment or a default.
    #[arg(short, long)]
    pub yes: bool,
    /// Print the commands and change nothing.
    #[arg(long)]
    pub dry_run: bool,

    /// Override the detected firmware, uefi or bios.
    #[arg(long, hide = true)]
    pub firmware: Option<String>,
    /// Override the detected mode. `iso` still needs live media unless --dry-run.
    #[arg(long, hide = true)]
    pub mode: Option<Mode>,
    /// Where the new system is mounted (live ISO).
    #[arg(long, hide = true, default_value = "/mnt")]
    pub root: PathBuf,
    /// The repository's profiles/ directory, holding each role's disk layout.
    #[arg(long, hide = true)]
    pub profiles_dir: PathBuf,
    /// The wrapper flake written to the machine.
    #[arg(long, hide = true)]
    pub template: PathBuf,
    /// The NixOS release this build installs, for example 26.11.
    #[arg(long, hide = true)]
    pub state_version: String,
    /// Stop after the disk is formatted (the resume test).
    #[arg(long, hide = true)]
    pub stop_after_format: bool,
}

/// What the running machine reveals; the defaults come from here.
pub struct Facts {
    pub uefi: bool,
    pub virt: Option<String>,
    pub timezone: Option<String>,
    pub mounts: String,
    /// `/etc/NIXOS`, which every NixOS system has.
    pub nixos: bool,
    pub os_release: String,
}

impl Facts {
    pub fn detect() -> Self {
        let capture = |s: Step| crate::system::capture(&s).ok().filter(|t| !t.is_empty());
        Self {
            uefi: Path::new("/sys/firmware/efi").exists(),
            virt: capture(step(["systemd-detect-virt"])).filter(|v| v != "none"),
            timezone: capture(step(["timedatectl", "show", "-p", "Timezone", "--value"])),
            mounts: fs::read_to_string("/proc/mounts").unwrap_or_default(),
            nixos: Path::new("/etc/NIXOS").exists(),
            os_release: fs::read_to_string("/etc/os-release").unwrap_or_default(),
        }
    }

    /// Positive identification of NixOS installation media (ISO or netboot):
    /// root in memory, the squashfs store, and the installer variant. An
    /// installed system may have its root in memory, but not the other two.
    pub fn live_media(&self) -> bool {
        self.nixos
            && fstype_at(&self.mounts, "/")
                .is_some_and(|t| matches!(t, "tmpfs" | "overlay" | "squashfs" | "ramfs"))
            && fstype_at(&self.mounts, "/nix/.ro-store") == Some("squashfs")
            && self
                .os_release
                .lines()
                .filter_map(|l| l.strip_prefix("VARIANT_ID="))
                .any(|v| v.trim_matches('"') == "installer")
    }

    /// Anything not identified as live media is an installed system: the
    /// installer never formats a disk there.
    pub fn mode(&self) -> Mode {
        if self.live_media() {
            Mode::Iso
        } else {
            Mode::Existing
        }
    }

    fn platform(&self) -> &'static str {
        match self.virt.as_deref() {
            Some("kvm" | "qemu") => "qemu",
            _ => "metal",
        }
    }
}

/// The file system mounted last at `target`.
fn fstype_at<'a>(mounts: &'a str, target: &str) -> Option<&'a str> {
    mounts
        .lines()
        .filter_map(|l| {
            let mut f = l.split_whitespace();
            let (_, mount, fstype) = (f.next()?, f.next()?, f.next()?);
            (mount == target).then_some(fstype)
        })
        .next_back()
}

/// Questions and answers with the person at the keyboard.
pub trait Ask {
    fn line(&mut self, question: &str, default: Option<&str>) -> Result<String>;
    fn secret(&mut self, question: &str) -> Result<String>;
}

/// Prompts on the controlling terminal, so `curl … | bash` can still ask.
pub struct Tty;

impl Tty {
    fn read(&self, question: &str, trim: bool) -> Result<String> {
        let mut out = fs::OpenOptions::new()
            .write(true)
            .open("/dev/tty")
            .context("no terminal to ask on; answer with flags and add --yes")?;
        write!(out, "{question}")?;
        out.flush()?;
        let mut line = String::new();
        BufReader::new(fs::File::open("/dev/tty")?).read_line(&mut line)?;
        let line = line.trim_end_matches(['\n', '\r']);
        Ok(if trim { line.trim() } else { line }.to_string())
    }

    fn echo(&self, on: bool) -> Result<()> {
        Command::new("stty")
            .arg(if on { "echo" } else { "-echo" })
            .stdin(fs::File::open("/dev/tty")?)
            .status()
            .context("cannot run stty")?;
        Ok(())
    }
}

impl Ask for Tty {
    fn line(&mut self, question: &str, default: Option<&str>) -> Result<String> {
        loop {
            let hint = default.map(|d| format!(" [{d}]")).unwrap_or_default();
            let answer = self.read(&format!("{question}{hint}: "), true)?;
            match (answer.is_empty(), default) {
                (false, _) => return Ok(answer),
                (true, Some(d)) => return Ok(d.to_string()),
                (true, None) => continue,
            }
        }
    }

    fn secret(&mut self, question: &str) -> Result<String> {
        self.echo(false)?;
        let answer = self.read(&format!("{question}: "), false);
        self.echo(true)?;
        println!();
        answer
    }
}

/// Turns a password into a crypt(3) hash.
pub type Hasher<'a> = &'a dyn Fn(&str) -> Result<String>;

/// `mkpasswd` reads the password on stdin, so it never shows in a process list.
pub fn mkpasswd(password: &str) -> Result<String> {
    let mut child = Command::new("mkpasswd")
        .args(["-m", "yescrypt", "--stdin"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .context("cannot run mkpasswd")?;
    child
        .stdin
        .take()
        .expect("piped")
        .write_all(password.as_bytes())?;
    let out = child.wait_with_output()?;
    if !out.status.success() {
        bail!("mkpasswd failed ({})", out.status);
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

/// Everything the install needs, after flags, environment, defaults and prompts.
#[derive(Debug, PartialEq)]
pub struct Answers {
    pub role: String,
    pub disk: Option<String>,
    pub hostname: String,
    pub user: String,
    pub password_hash: String,
    pub locale: String,
    pub time_zone: String,
    pub loader: String,
    pub firmware: &'static str,
    pub boot_device: Option<String>,
    pub platform: String,
    pub ssh_password_login: bool,
    /// Whether a server runs a desktop session; no answer for other roles.
    pub display: Option<bool>,
    pub wipe: bool,
    pub reboot: bool,
}

struct Resolver<'a> {
    yes: bool,
    env: &'a dyn Fn(&str) -> Option<String>,
    ask: &'a mut dyn Ask,
}

impl Resolver<'_> {
    /// Flag, then `VEXOS_ANSWER_<name>`, then (unless --yes) a prompt.
    fn text(
        &mut self,
        name: &str,
        flag: &Option<String>,
        question: &str,
        default: Option<&str>,
    ) -> Result<String> {
        if let Some(v) = flag {
            return Ok(v.clone());
        }
        if let Some(v) = (self.env)(&format!("VEXOS_ANSWER_{name}")) {
            return Ok(v);
        }
        if self.yes {
            let flag_name = format!("--{}", name.to_lowercase().replace('_', "-"));
            return default.map(str::to_string).ok_or_else(|| {
                anyhow!(
                    "unattended install (--yes) needs an answer for {flag_name} (or VEXOS_ANSWER_{name})"
                )
            });
        }
        self.ask.line(question, default)
    }

    fn yes_no(
        &mut self,
        name: &str,
        flag: &Option<String>,
        question: &str,
        default: bool,
    ) -> Result<bool> {
        let default = if default { "yes" } else { "no" };
        let v = self.text(name, flag, &format!("{question} (yes/no)"), Some(default))?;
        match v.to_lowercase().as_str() {
            "yes" | "y" | "true" => Ok(true),
            "no" | "n" | "false" => Ok(false),
            other => bail!("{name}: expected yes or no, got '{other}'"),
        }
    }

    fn password_hash(&mut self, flag: &Option<String>, hash: Hasher) -> Result<String> {
        if let Some(v) = flag
            .clone()
            .or_else(|| (self.env)("VEXOS_ANSWER_PASSWORD_HASH"))
        {
            // A plain password here would be stored as the hash and lock the user out.
            if !v.starts_with('$') {
                bail!("--password-hash must be a crypt(3) hash starting with $ (make one with `mkpasswd -m yescrypt`)");
            }
            return Ok(v);
        }
        if self.yes {
            bail!("unattended install (--yes) needs an answer for --password-hash (or VEXOS_ANSWER_PASSWORD_HASH)");
        }
        loop {
            let first = self.ask.secret("Password for the primary user")?;
            if first.is_empty() {
                continue;
            }
            if first == self.ask.secret("Repeat the password")? {
                return hash(&first);
            }
            eprintln!("The passwords differ; try again.");
        }
    }
}

/// Resolve every answer for `mode`.
pub fn collect(
    args: &InstallArgs,
    mode: Mode,
    facts: &Facts,
    env: &dyn Fn(&str) -> Option<String>,
    ask: &mut dyn Ask,
    hash: Hasher,
) -> Result<Answers> {
    let mut r = Resolver {
        yes: args.yes,
        env,
        ask,
    };
    let role = r.text("ROLE", &args.role, "Role (desktop)", None)?;
    let display = if role == "server" {
        Some(r.yes_no("DISPLAY", &args.display, "Run a desktop session?", true)?)
    } else if args.display.is_some() {
        bail!("--display only applies to the server role");
    } else {
        None
    };
    let disk = match mode {
        Mode::Iso => Some(r.text(
            "DISK",
            &args.disk,
            "Disk to ERASE and install to (/dev/…)",
            None,
        )?),
        Mode::Existing => None,
    };
    let hostname = r.text("HOSTNAME", &args.hostname, "Host name", None)?;
    let user = r.text("USER", &args.user, "Primary user's login name", None)?;
    let password_hash = r.password_hash(&args.password_hash, hash)?;
    let locale = r.text("LOCALE", &args.locale, "Locale", Some("en_US.UTF-8"))?;
    let time_zone = r.text(
        "TIMEZONE",
        &args.timezone,
        "Time zone",
        Some(facts.timezone.as_deref().unwrap_or("UTC")),
    )?;
    let firmware = match args.firmware.as_deref() {
        Some("uefi") => "uefi",
        Some("bios") => "bios",
        Some(other) => bail!("--firmware: expected uefi or bios, got '{other}'"),
        None if facts.uefi => "uefi",
        None => "bios",
    };
    let loader = r.text(
        "BOOTLOADER",
        &args.bootloader,
        "Boot loader (limine/grub)",
        Some("limine"),
    )?;
    let boot_device = match (firmware, mode) {
        ("bios", Mode::Iso) => disk.clone(),
        ("bios", Mode::Existing) => Some(r.text(
            "BOOT_DEVICE",
            &args.boot_device,
            "Disk the boot loader goes on (/dev/disk/by-id/…)",
            None,
        )?),
        _ => None,
    };
    let platform = r.text(
        "PLATFORM",
        &args.platform,
        "Platform (metal/qemu)",
        Some(facts.platform()),
    )?;
    let ssh_password_login = r.yes_no(
        "SSH_PASSWORD_LOGIN",
        &args.ssh_password_login,
        "Allow SSH password login?",
        false,
    )?;
    let reboot_flag = match (args.reboot, args.no_reboot) {
        (true, _) => Some("yes".to_string()),
        (_, true) => Some("no".to_string()),
        _ => None,
    };
    let reboot = r.yes_no("REBOOT", &reboot_flag, "Reboot when finished?", false)?;
    Ok(Answers {
        role,
        disk,
        hostname,
        user,
        password_hash,
        locale,
        time_zone,
        loader,
        firmware,
        boot_device,
        platform,
        ssh_password_login,
        display,
        wipe: args.wipe
            || env("VEXOS_ANSWER_WIPE").is_some_and(|v| matches!(v.as_str(), "yes" | "true" | "1")),
        reboot,
    })
}

/// The state file a fresh install starts with. The password hash is not in it.
pub fn state(a: &Answers, version: u64, state_version: &str) -> Value {
    let mut boot = json!({ "loader": a.loader, "firmware": a.firmware });
    if let Some(device) = &a.boot_device {
        boot["device"] = json!(device);
    }
    let mut doc = json!({
        "version": version,
        "stateVersion": state_version,
        "hostName": a.hostname,
        "role": a.role,
        "platform": a.platform,
        "locale": a.locale,
        "timeZone": a.time_zone,
        "boot": boot,
        "ssh": { "passwordLogin": a.ssh_password_login },
        "user": { "name": a.user },
    });
    if let Some(display) = a.display {
        doc["display"] = json!(display);
    }
    doc
}

/// Whether the disk holds the installer's layout: `lsblk_step` shows disko's ESP (vfat) and
/// root (btrfs) partitions. Subvolumes are not looked at; `disko --mode mount`
/// reports a missing one.
fn has_layout(lsblk: &Value) -> bool {
    let mut found = (false, false);
    fn walk(node: &Value, found: &mut (bool, bool)) {
        let label = node["partlabel"].as_str();
        let fstype = node["fstype"].as_str();
        if label == Some(ESP_LABEL) && fstype == Some("vfat") {
            found.0 = true;
        }
        if label == Some(ROOT_LABEL) && fstype == Some("btrfs") {
            found.1 = true;
        }
        for child in node["children"].as_array().into_iter().flatten() {
            walk(child, found);
        }
    }
    for dev in lsblk["blockdevices"].as_array().into_iter().flatten() {
        walk(dev, &mut found);
    }
    found.0 && found.1
}

/// What `lsblk` says about the install disk.
#[derive(Debug, PartialEq)]
pub struct Disk {
    /// It holds the installer's partitions.
    pub layout: bool,
    /// Something on it is mounted under the install root.
    pub mounted: bool,
    /// Its partitions that carry the installer's labels.
    labelled: BTreeSet<String>,
}

/// Paths of the partitions carrying a label of the installer's layout.
fn labelled(node: &Value, out: &mut BTreeSet<String>) {
    if let (Some(ESP_LABEL | ROOT_LABEL), Some(path)) =
        (node["partlabel"].as_str(), node["path"].as_str())
    {
        out.insert(path.to_string());
    }
    for list in ["blockdevices", "children"] {
        for child in node[list].as_array().into_iter().flatten() {
            labelled(child, out);
        }
    }
}

/// disko finds its partitions by label, so another disk with the same labels
/// could be mounted or formatted in place of the chosen one. `all` is
/// `lsblk_step` for every device.
pub fn only_labels(all: &str, disk: &Disk) -> Result<()> {
    let v: Value = serde_json::from_str(all).context("cannot inspect the other disks")?;
    if !v["blockdevices"].is_array() {
        bail!("cannot inspect the other disks: unexpected lsblk output");
    }
    let mut found = BTreeSet::new();
    labelled(&v, &mut found);
    if let Some(other) = found.difference(&disk.labelled).next() {
        bail!("{other} has the same partition label as the install layout; disconnect that disk first");
    }
    Ok(())
}

/// Read `lsblk_step`'s output. Refuses whatever is not plainly a whole disk
/// that the running system does not use.
pub fn inspect(lsblk: &str, root: &Path) -> Result<Disk> {
    fn walk(node: &Value, root: &Path, mounted: &mut bool) -> Result<()> {
        let unreadable = || anyhow!("cannot inspect the disk: unexpected lsblk output");
        let path = node["path"].as_str().ok_or_else(unreadable)?;
        for m in node["mountpoints"].as_array().ok_or_else(unreadable)? {
            if m.is_null() {
                continue;
            }
            let m = m.as_str().ok_or_else(unreadable)?;
            if !Path::new(m).starts_with(root) {
                bail!("{path} is in use ({m}); the installer does not touch a disk in use");
            }
            *mounted = true;
        }
        for child in node["children"].as_array().into_iter().flatten() {
            walk(child, root, mounted)?;
        }
        Ok(())
    }
    let v: Value = serde_json::from_str(lsblk).context("cannot inspect the disk")?;
    let Some([disk]) = v["blockdevices"].as_array().map(Vec::as_slice) else {
        bail!("cannot inspect the disk: lsblk did not report exactly one device");
    };
    if disk["type"].as_str() != Some("disk") {
        bail!("the install target must be a whole disk, not a partition or other device");
    }
    let mut mounted = false;
    walk(disk, root, &mut mounted)?;
    let mut found = BTreeSet::new();
    labelled(disk, &mut found);
    Ok(Disk {
        layout: has_layout(&v),
        mounted,
        labelled: found,
    })
}

/// Fails when the kernel holds the disk or one of its partitions.
pub fn claim(disk: &Path) -> Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    fs::OpenOptions::new()
        .read(true)
        .custom_flags(O_EXCL)
        .open(disk)
        .map(drop)
        .with_context(|| {
            format!(
                "{} is in use or cannot be opened; the installer does not touch a disk in use",
                disk.display()
            )
        })
}

/// The machine as `prepare_disk` sees it.
pub trait Machine {
    /// `lsblk_step`'s output, for one disk or for every device.
    fn lsblk(&mut self, disk: Option<&str>) -> Result<String>;
    fn claim(&mut self, disk: &str) -> Result<()>;
    fn exec(&mut self, step: Step) -> Result<()>;
}

fn look(machine: &mut dyn Machine, disk: &str, root: &Path) -> Result<Disk> {
    let found = inspect(&machine.lsblk(Some(disk))?, root)?;
    only_labels(&machine.lsblk(None)?, &found)?;
    Ok(found)
}

/// Partition, format and mount the disk, or mount an unfinished install to
/// resume it. Returns whether it resumes. A finished install is erased only
/// with `--wipe`. A dry run lists the step and refuses nothing.
pub fn prepare_disk(
    a: &Answers,
    args: &InstallArgs,
    layout: &Path,
    machine: &mut dyn Machine,
    ask: &mut dyn Ask,
) -> Result<bool> {
    let disk = a.disk.as_deref().unwrap_or_default();
    let root = &args.root;
    if args.dry_run {
        let resume = !a.wipe
            && machine
                .lsblk(Some(disk))
                .and_then(|t| inspect(&t, root))
                .is_ok_and(|d| d.layout);
        machine.exec(disko_step(a, layout, root, resume))?;
        return Ok(resume);
    }
    let unmount = step(["umount", "-R", &root.to_string_lossy()]);
    let mut found = look(machine, disk, root)?;
    if found.mounted {
        if !found.layout {
            bail!(
                "{disk} is mounted under {} and holds no earlier attempt; unmount it first",
                root.display()
            );
        }
        // Left from an earlier attempt. Unmounted, the kernel can tell
        // whether anything else holds the disk.
        machine.exec(unmount.clone())?;
        found = look(machine, disk, root)?;
    }
    machine.claim(disk)?;
    if found.layout && !a.wipe {
        machine.exec(disko_step(a, layout, root, true))?;
        if !root.join(UNFINISHED).is_file() {
            machine.exec(unmount)?;
            bail!("{disk} holds a finished install, or a layout this installer did not make; add --wipe to erase it");
        }
        let resume = args.yes
            || {
                let q = format!(
                "An earlier install attempt is on {disk}. Resume it (yes), or erase the disk and start over (no)?"
            );
                ask.line(&q, Some("yes"))?.starts_with(['y', 'Y'])
            };
        if resume {
            return Ok(true);
        }
        machine.exec(unmount)?;
    }
    if !args.yes {
        let q = format!("This ERASES {disk}. Type the disk path to continue");
        if ask.line(&q, None)? != disk {
            bail!("not confirmed; nothing was erased");
        }
        // A disk may have been mounted or plugged in while the question waited.
        if look(machine, disk, root)?.mounted {
            bail!("{disk} was mounted while waiting; nothing was erased");
        }
        machine.claim(disk)?;
    }
    machine.exec(disko_step(a, layout, root, false))?;
    let marker = root.join(UNFINISHED);
    fs::create_dir_all(root.join("etc"))
        .and_then(|()| fs::write(&marker, ""))
        .with_context(|| format!("cannot write {}", marker.display()))?;
    Ok(false)
}

/// The install under `root` is complete: it is not resumed or overwritten.
pub fn finish(root: &Path) -> Result<()> {
    let marker = root.join(UNFINISHED);
    fs::remove_file(&marker).with_context(|| format!("cannot remove {}", marker.display()))
}

/// A resumed install must be for the role already on the disk.
pub fn check_resume_role(old_state: Option<&Value>, role: &str) -> Result<()> {
    match old_state.and_then(|s| s["role"].as_str()) {
        Some(old) if old != role => bail!(
            "the earlier attempt on this disk was for role '{old}', not '{role}'; add --wipe to start over"
        ),
        _ => Ok(()),
    }
}

pub fn layout(profiles_dir: &Path, role: &str) -> Result<PathBuf> {
    let file = profiles_dir.join(role).join("disk-layout.nix");
    if !file.is_file() {
        bail!("role '{role}' has no disk layout at {}", file.display());
    }
    Ok(file)
}

/// partition, format and mount the disk (or, resuming, only mount it) at `root`.
pub fn disko_step(a: &Answers, layout: &Path, root: &Path, resume: bool) -> Step {
    let mode = if resume {
        "mount"
    } else {
        "destroy,format,mount"
    };
    step([
        "disko",
        "--mode",
        mode,
        "--yes-wipe-all-disks",
        "--root-mountpoint",
        &root.to_string_lossy(),
        "--argstr",
        "disk",
        a.disk.as_deref().unwrap_or_default(),
        &layout.to_string_lossy(),
    ])
}

/// lsblk nests partitions under their disk only when NAME is a column.
pub fn lsblk_step(disk: Option<&str>) -> Step {
    let mut out = step([
        "lsblk",
        "--json",
        "--output",
        "NAME,PATH,TYPE,PARTLABEL,FSTYPE,MOUNTPOINTS",
    ]);
    out.extend(disk.map(str::to_string));
    out
}

pub fn generate_config_step(root: &Path) -> Step {
    step(["nixos-generate-config", "--root", &root.to_string_lossy()])
}

pub fn lock_step(flake: &Path) -> Step {
    step([
        "nix",
        "--extra-experimental-features",
        "nix-command flakes",
        "flake",
        "lock",
        &flake.to_string_lossy(),
    ])
}

pub fn install_step(flake: &Path, root: &Path) -> Step {
    step([
        "nixos-install",
        "--root",
        &root.to_string_lossy(),
        "--flake",
        &format!("{}#vexos", flake.display()),
        "--no-root-passwd",
        "--no-channel-copy",
    ])
}

/// The command that sets the user's password from `user:hash` on stdin.
pub fn chpasswd_step(root: Option<&Path>) -> Step {
    match root {
        Some(r) => step([
            "nixos-enter",
            "--root",
            &r.to_string_lossy(),
            "--",
            "chpasswd",
            "-e",
        ]),
        None => step(["chpasswd", "-e"]),
    }
}

pub fn lock_root_step() -> Step {
    step(["passwd", "-l", "root"])
}

/// What an existing system keeps out of the way: every file and directory of
/// `dir` (a `.git` included, which would hide the new flake from Nix) but the
/// hardware configuration.
pub fn files_to_back_up(dir: &Path) -> Result<Vec<PathBuf>> {
    let mut out = vec![];
    for entry in fs::read_dir(dir).with_context(|| format!("cannot read {}", dir.display()))? {
        let p = entry?.path();
        if p.file_name()
            .is_some_and(|n| n != "hardware-configuration.nix")
        {
            out.push(p);
        }
    }
    out.sort();
    Ok(out)
}

/// The stable `/dev/disk/by-id` name of `disk`, so a rebuild after the disks
/// are renumbered still finds the boot disk. Falls back to `disk` itself.
pub fn by_id(dir: &Path, disk: &Path) -> String {
    let Ok(real) = fs::canonicalize(disk) else {
        return disk.to_string_lossy().into_owned();
    };
    let mut names: Vec<PathBuf> = fs::read_dir(dir)
        .map(|d| d.filter_map(|e| e.ok().map(|e| e.path())).collect())
        .unwrap_or_default();
    names.sort();
    let matches = |p: &PathBuf| fs::canonicalize(p).is_ok_and(|r| r == real);
    let plain = |p: &PathBuf| {
        p.file_name().is_some_and(|n| {
            !n.to_string_lossy().starts_with("wwn-")
                && !n.to_string_lossy().starts_with("nvme-eui.")
        })
    };
    names
        .iter()
        .filter(|p| matches(p))
        .find(|p| plain(p))
        .or_else(|| names.iter().find(|p| matches(p)))
        .unwrap_or(&disk.to_path_buf())
        .to_string_lossy()
        .into_owned()
}

pub fn useradd_step(user: &str) -> Step {
    step(["useradd", "--create-home", user])
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;

    struct Script(VecDeque<String>);
    impl Ask for Script {
        fn line(&mut self, q: &str, d: Option<&str>) -> Result<String> {
            match (self.0.pop_front(), d) {
                (Some(a), _) if !a.is_empty() => Ok(a),
                (_, Some(d)) => Ok(d.to_string()),
                _ => bail!("no scripted answer for {q}"),
            }
        }
        fn secret(&mut self, q: &str) -> Result<String> {
            self.0
                .pop_front()
                .ok_or_else(|| anyhow!("no scripted secret for {q}"))
        }
    }

    fn script(answers: &[&str]) -> Script {
        Script(answers.iter().map(|s| s.to_string()).collect())
    }

    fn facts() -> Facts {
        Facts {
            uefi: true,
            virt: Some("kvm".into()),
            timezone: Some("Europe/Berlin".into()),
            mounts: String::new(),
            nixos: true,
            os_release: "ID=nixos\nVARIANT_ID=installer\n".into(),
        }
    }

    fn args() -> InstallArgs {
        InstallArgs {
            role: Some("desktop".into()),
            disk: Some("/dev/vda".into()),
            hostname: Some("box".into()),
            user: Some("vex".into()),
            password_hash: Some("$y$hash".into()),
            yes: true,
            profiles_dir: "p".into(),
            template: "t".into(),
            state_version: "26.11".into(),
            ..Default::default()
        }
    }

    fn no_env(_: &str) -> Option<String> {
        None
    }

    fn hash(p: &str) -> Result<String> {
        Ok(format!("hashed:{p}"))
    }

    fn run(a: &InstallArgs, mode: Mode, env: &dyn Fn(&str) -> Option<String>) -> Result<Answers> {
        collect(a, mode, &facts(), env, &mut script(&[]), &hash)
    }

    #[test]
    fn flags_fill_every_answer_and_defaults_cover_the_rest() {
        let a = run(&args(), Mode::Iso, &no_env).unwrap();
        assert_eq!(a.role, "desktop");
        assert_eq!(a.disk.as_deref(), Some("/dev/vda"));
        assert_eq!(a.locale, "en_US.UTF-8");
        assert_eq!(a.time_zone, "Europe/Berlin");
        assert_eq!(a.loader, "limine");
        assert_eq!(a.firmware, "uefi");
        assert_eq!(a.platform, "qemu");
        assert!(!a.ssh_password_login);
        assert!(!a.reboot);
        assert_eq!(a.boot_device, None);
    }

    #[test]
    fn a_flag_beats_the_environment() {
        let env = |n: &str| (n == "VEXOS_ANSWER_HOSTNAME").then(|| "from-env".to_string());
        assert_eq!(run(&args(), Mode::Iso, &env).unwrap().hostname, "box");
        let mut a = args();
        a.hostname = None;
        assert_eq!(run(&a, Mode::Iso, &env).unwrap().hostname, "from-env");
    }

    #[test]
    fn unattended_with_a_missing_answer_names_its_flag() {
        let mut a = args();
        a.user = None;
        let e = run(&a, Mode::Iso, &no_env).unwrap_err().to_string();
        assert!(
            e.contains("--user") && e.contains("VEXOS_ANSWER_USER"),
            "{e}"
        );
        let mut a = args();
        a.password_hash = None;
        let e = run(&a, Mode::Iso, &no_env).unwrap_err().to_string();
        assert!(e.contains("--password-hash"), "{e}");
    }

    #[test]
    fn the_password_hash_may_come_from_the_environment() {
        let mut a = args();
        a.password_hash = None;
        let env = |n: &str| (n == "VEXOS_ANSWER_PASSWORD_HASH").then(|| "$y$env".to_string());
        assert_eq!(run(&a, Mode::Iso, &env).unwrap().password_hash, "$y$env");
    }

    #[test]
    fn prompts_fill_what_is_left_and_the_password_is_hashed() {
        let mut a = args();
        a.yes = false;
        a.hostname = None;
        a.password_hash = None;
        let mut ask = script(&["laptop", "pw", "pw"]);
        let got = collect(&a, Mode::Iso, &facts(), &no_env, &mut ask, &hash).unwrap();
        assert_eq!(got.hostname, "laptop");
        assert_eq!(got.password_hash, "hashed:pw");
    }

    #[test]
    fn existing_mode_asks_no_disk_and_bios_asks_for_a_boot_device() {
        let mut f = facts();
        f.uefi = false;
        let mut a = args();
        a.disk = None;
        let e = collect(&a, Mode::Existing, &f, &no_env, &mut script(&[]), &hash)
            .unwrap_err()
            .to_string();
        assert!(e.contains("--boot-device"), "{e}");
        a.boot_device = Some("/dev/disk/by-id/x".into());
        let got = collect(&a, Mode::Existing, &f, &no_env, &mut script(&[]), &hash).unwrap();
        assert_eq!(got.disk, None);
        assert_eq!(got.boot_device.as_deref(), Some("/dev/disk/by-id/x"));
        // On a live ISO the boot loader goes on the install disk.
        let got = collect(&args(), Mode::Iso, &f, &no_env, &mut script(&[]), &hash).unwrap();
        assert_eq!(got.boot_device.as_deref(), Some("/dev/vda"));
    }

    #[test]
    fn a_bad_yes_no_is_an_error() {
        let mut a = args();
        a.ssh_password_login = Some("maybe".into());
        assert!(run(&a, Mode::Iso, &no_env).is_err());
        a.ssh_password_login = Some("yes".into());
        assert!(run(&a, Mode::Iso, &no_env).unwrap().ssh_password_login);
    }

    fn server_args() -> InstallArgs {
        InstallArgs {
            role: Some("server".into()),
            ..args()
        }
    }

    #[test]
    fn a_server_runs_a_display_unless_told_otherwise() {
        assert_eq!(
            run(&server_args(), Mode::Iso, &no_env).unwrap().display,
            Some(true)
        );
        let mut a = server_args();
        a.display = Some("no".into());
        assert_eq!(run(&a, Mode::Iso, &no_env).unwrap().display, Some(false));
    }

    #[test]
    fn the_display_answer_may_come_from_the_environment_and_a_flag_beats_it() {
        let env = |n: &str| (n == "VEXOS_ANSWER_DISPLAY").then(|| "no".to_string());
        assert_eq!(
            run(&server_args(), Mode::Iso, &env).unwrap().display,
            Some(false)
        );
        let mut a = server_args();
        a.display = Some("yes".into());
        assert_eq!(run(&a, Mode::Iso, &env).unwrap().display, Some(true));
    }

    #[test]
    fn a_server_without_yes_is_asked_about_the_display() {
        let mut a = server_args();
        a.yes = false;
        a.ssh_password_login = Some("no".into());
        a.reboot = true;
        a.locale = Some("en_US.UTF-8".into());
        a.timezone = Some("UTC".into());
        a.bootloader = Some("limine".into());
        a.platform = Some("qemu".into());
        let got = collect(
            &a,
            Mode::Iso,
            &facts(),
            &no_env,
            &mut script(&["no"]),
            &hash,
        )
        .unwrap();
        assert_eq!(got.display, Some(false));
    }

    #[test]
    fn other_roles_have_no_display_answer() {
        assert_eq!(run(&args(), Mode::Iso, &no_env).unwrap().display, None);
        let env = |n: &str| (n == "VEXOS_ANSWER_DISPLAY").then(|| "no".to_string());
        assert_eq!(run(&args(), Mode::Iso, &env).unwrap().display, None);
        let mut a = args();
        a.display = Some("no".into());
        let e = run(&a, Mode::Iso, &no_env).unwrap_err().to_string();
        assert!(e.contains("--display") && e.contains("server"), "{e}");
    }

    #[test]
    fn the_state_records_the_display_for_a_server_only() {
        let mut a = server_args();
        a.display = Some("no".into());
        let s = state(&run(&a, Mode::Iso, &no_env).unwrap(), 2, "26.11");
        assert_eq!(s["display"], json!(false));
        assert!(crate::state::validate(&s).unwrap().is_empty());
        let s = state(&run(&args(), Mode::Iso, &no_env).unwrap(), 2, "26.11");
        assert!(s.get("display").is_none());
    }

    #[test]
    fn the_state_has_the_answers_and_not_the_password() {
        let a = run(&args(), Mode::Iso, &no_env).unwrap();
        let s = state(&a, 2, "26.11");
        assert_eq!(s["user"], json!({"name": "vex"}));
        assert_eq!(s["ssh"], json!({"passwordLogin": false}));
        assert_eq!(s["boot"], json!({"loader": "limine", "firmware": "uefi"}));
        assert!(!s.to_string().contains("hash"));
        assert!(crate::state::validate(&s).unwrap().is_empty());
    }

    const LIVE: &str = "tmpfs / tmpfs rw 0 0\n/dev/loop0 /nix/.ro-store squashfs ro 0 0\n";

    #[test]
    fn only_installation_media_is_live() {
        let mut f = facts();
        f.mounts = LIVE.into();
        assert_eq!(f.mode(), Mode::Iso);
        f.os_release = "VARIANT_ID=\"installer\"".into();
        assert_eq!(f.mode(), Mode::Iso);
        f.nixos = false;
        assert_eq!(f.mode(), Mode::Existing);
    }

    #[test]
    fn installed_systems_are_not_live() {
        let mut f = facts();
        // Ordinary installed NixOS.
        f.mounts = "/dev/sda2 / ext4 rw 0 0\n".into();
        assert_eq!(f.mode(), Mode::Existing);
        // Installed with its root in memory, even calling itself an installer.
        f.mounts = "tmpfs / tmpfs rw 0 0\n/dev/sda2 /persist ext4 rw 0 0\n".into();
        assert_eq!(f.mode(), Mode::Existing);
        // The squashfs store without the variant is ambiguous.
        f.mounts = LIVE.into();
        f.os_release = "ID=nixos\n".into();
        assert_eq!(f.mode(), Mode::Existing);
    }

    fn part(label: &str, fstype: &str, mount: Option<&str>) -> Value {
        json!({"path": "/dev/vda2", "type": "part", "partlabel": label,
               "fstype": fstype, "mountpoints": [mount]})
    }

    fn lsblk(parts: Vec<Value>) -> String {
        json!({"blockdevices": [{
            "path": "/dev/vda", "type": "disk", "partlabel": null, "fstype": null,
            "mountpoints": [null], "children": parts
        }]})
        .to_string()
    }

    fn layout_parts(mount: Option<&str>) -> Vec<Value> {
        vec![
            part(ESP_LABEL, "vfat", None),
            part(ROOT_LABEL, "btrfs", mount),
        ]
    }

    fn inspected(text: &str) -> Result<Disk> {
        inspect(text, Path::new("/mnt"))
    }

    #[test]
    fn lsblk_is_asked_for_a_tree() {
        assert!(lsblk_step(Some("/dev/vda"))
            .iter()
            .any(|a| a.starts_with("NAME,")));
    }

    #[test]
    fn only_disko_s_own_layout_is_recognized() {
        assert!(inspected(&lsblk(layout_parts(None))).unwrap().layout);
        for (esp, root) in [("vfat", "ext4"), ("ext4", "btrfs")] {
            let parts = vec![part(ESP_LABEL, esp, None), part(ROOT_LABEL, root, None)];
            assert!(!inspected(&lsblk(parts)).unwrap().layout);
        }
        assert!(!inspected(&lsblk(vec![])).unwrap().layout);
    }

    #[test]
    fn a_disk_in_use_or_unreadable_is_refused() {
        for mount in ["/", "/persist", "/iso", "[SWAP]", "/mntx"] {
            let text = lsblk(layout_parts(Some(mount)));
            assert!(inspected(&text).is_err(), "{mount}");
        }
        assert!(
            inspected(&lsblk(layout_parts(Some("/mnt/home"))))
                .unwrap()
                .mounted
        );
        for text in [
            "",
            "not json",
            "{}",
            r#"{"blockdevices": []}"#,
            r#"{"blockdevices": [{"path": "/dev/vda", "type": "disk"}]}"#,
            r#"{"blockdevices": [{"path": "/dev/vda1", "type": "part", "mountpoints": [null]}]}"#,
        ] {
            assert!(inspected(text).is_err(), "{text}");
        }
    }

    /// Records the steps; a disko `mount` shows what is on the disk.
    struct Fake {
        lsblk: Option<String>,
        /// Every device, when it differs from the chosen disk.
        all: Option<String>,
        /// The chosen disk on every look after the first.
        later: Option<String>,
        busy: bool,
        unfinished: bool,
        root: PathBuf,
        ran: Vec<String>,
    }

    impl Machine for Fake {
        fn lsblk(&mut self, disk: Option<&str>) -> Result<String> {
            if disk.is_none() {
                if let Some(all) = &self.all {
                    return Ok(all.clone());
                }
            } else if let Some(later) = self.later.take() {
                let first = self.lsblk.replace(later);
                return first.ok_or_else(|| anyhow!("lsblk failed"));
            }
            self.lsblk.clone().ok_or_else(|| anyhow!("lsblk failed"))
        }
        fn claim(&mut self, _: &str) -> Result<()> {
            if self.busy {
                bail!("busy");
            }
            Ok(())
        }
        fn exec(&mut self, step: Step) -> Result<()> {
            if step[0] == "disko" && step[2] == "mount" && self.unfinished {
                fs::create_dir_all(self.root.join("etc"))?;
                fs::write(self.root.join(UNFINISHED), "")?;
            }
            self.ran.push(match step[0].as_str() {
                "disko" => step[2].clone(),
                other => other.to_string(),
            });
            Ok(())
        }
    }

    const FORMAT: &str = "destroy,format,mount";

    fn prepare(
        lsblk: Option<String>,
        busy: bool,
        unfinished: bool,
        wipe: bool,
    ) -> (Result<bool>, Vec<String>, bool) {
        let dir = tempfile::tempdir().unwrap();
        let mut args = args();
        args.root = dir.path().to_path_buf();
        args.wipe = wipe;
        let a = run(&args, Mode::Iso, &no_env).unwrap();
        let mut fake = Fake {
            lsblk,
            all: None,
            later: None,
            busy,
            unfinished,
            root: args.root.clone(),
            ran: vec![],
        };
        let got = prepare_disk(&a, &args, Path::new("l"), &mut fake, &mut script(&[]));
        (got, fake.ran, dir.path().join(UNFINISHED).is_file())
    }

    #[test]
    fn refused_disks_never_reach_formatting() {
        for wipe in [false, true] {
            for (lsblk_out, busy) in [
                (None, false),
                (Some("garbage".to_string()), false),
                (Some(lsblk(layout_parts(Some("/persist")))), false),
                (Some(lsblk(vec![])), true),
            ] {
                let (got, ran, _) = prepare(lsblk_out, busy, false, wipe);
                assert!(got.is_err());
                assert!(ran.is_empty(), "{ran:?}");
            }
        }
    }

    fn attempt(fake: &mut Fake, args: &InstallArgs, answers: &[&str]) -> Result<bool> {
        let a = run(args, Mode::Iso, &no_env).unwrap();
        prepare_disk(&a, args, Path::new("l"), fake, &mut script(answers))
    }

    fn fake(root: &Path, lsblk: String) -> Fake {
        Fake {
            lsblk: Some(lsblk),
            all: None,
            later: None,
            busy: false,
            unfinished: true,
            root: root.to_path_buf(),
            ran: vec![],
        }
    }

    #[test]
    fn a_second_disk_with_the_layout_s_labels_is_refused() {
        let mut other = part(ROOT_LABEL, "btrfs", None);
        other["path"] = json!("/dev/vdb3");
        for wipe in [false, true] {
            for own in [lsblk(vec![]), lsblk(layout_parts(None))] {
                let dir = tempfile::tempdir().unwrap();
                let mut args = args();
                args.root = dir.path().to_path_buf();
                args.wipe = wipe;
                let mut all: Value = serde_json::from_str(&own).unwrap();
                all["blockdevices"]
                    .as_array_mut()
                    .unwrap()
                    .push(other.clone());
                let mut f = fake(dir.path(), own);
                f.all = Some(all.to_string());
                let e = attempt(&mut f, &args, &[]).unwrap_err().to_string();
                assert!(e.contains("/dev/vdb3"), "{e}");
                assert!(f.ran.is_empty(), "{:?}", f.ran);
            }
        }
    }

    #[test]
    fn a_mounted_disk_without_the_layout_is_not_erased() {
        let dir = tempfile::tempdir().unwrap();
        let mut args = args();
        args.root = dir.path().to_path_buf();
        let at = dir.path().to_string_lossy().into_owned();
        let data = lsblk(vec![part("data", "ext4", Some(&at))]);
        let mut f = fake(dir.path(), data);
        assert!(attempt(&mut f, &args, &[]).is_err());
        assert!(f.ran.is_empty(), "{:?}", f.ran);
    }

    #[test]
    fn a_disk_mounted_while_confirming_is_not_erased() {
        let dir = tempfile::tempdir().unwrap();
        let mut args = args();
        args.root = dir.path().to_path_buf();
        args.yes = false;
        args.locale = Some("C".into());
        args.timezone = Some("UTC".into());
        args.bootloader = Some("limine".into());
        args.platform = Some("qemu".into());
        args.ssh_password_login = Some("no".into());
        args.no_reboot = true;
        let mut f = fake(dir.path(), lsblk(vec![]));
        f.later = Some(lsblk(vec![part("data", "ext4", Some("/media/x"))]));
        assert!(attempt(&mut f, &args, &["/dev/vda"]).is_err());
        assert!(f.ran.is_empty(), "{:?}", f.ran);
    }

    #[test]
    fn a_finished_install_is_kept_unless_wiped() {
        let disk = || Some(lsblk(layout_parts(None)));
        let (got, ran, _) = prepare(disk(), false, false, false);
        let e = got.unwrap_err().to_string();
        assert!(e.contains("--wipe"), "{e}");
        assert_eq!(ran, ["mount", "umount"]);
        let (got, ran, marked) = prepare(disk(), false, false, true);
        assert!(!got.unwrap());
        assert_eq!(ran, [FORMAT]);
        assert!(marked);
    }

    #[test]
    fn an_unfinished_install_resumes_without_formatting() {
        let (got, ran, marked) = prepare(Some(lsblk(layout_parts(None))), false, true, false);
        assert!(got.unwrap());
        assert_eq!(ran, ["mount"]);
        assert!(marked);
    }

    #[test]
    fn an_empty_disk_is_formatted_and_marked_until_finished() {
        let (got, ran, marked) = prepare(Some(lsblk(vec![])), false, false, false);
        assert!(!got.unwrap());
        assert_eq!(ran, [FORMAT]);
        assert!(marked);
    }

    #[test]
    fn a_resumed_install_keeps_its_role() {
        assert!(check_resume_role(None, "desktop").is_ok());
        assert!(check_resume_role(Some(&json!({"role": "desktop"})), "desktop").is_ok());
        let e = check_resume_role(Some(&json!({"role": "server"})), "desktop")
            .unwrap_err()
            .to_string();
        assert!(e.contains("server") && e.contains("--wipe"), "{e}");
    }

    #[test]
    fn disko_formats_unless_resuming() {
        let a = run(&args(), Mode::Iso, &no_env).unwrap();
        let l = Path::new("/l/disk-layout.nix");
        let fresh = disko_step(&a, l, Path::new("/mnt"), false);
        assert!(fresh.contains(&"destroy,format,mount".to_string()));
        assert!(fresh.windows(2).any(|w| w == ["--argstr", "disk"]));
        assert!(disko_step(&a, l, Path::new("/mnt"), true).contains(&"mount".to_string()));
    }

    #[test]
    fn a_role_needs_a_disk_layout() {
        let dir = tempfile::tempdir().unwrap();
        assert!(layout(dir.path(), "desktop").is_err());
        fs::create_dir(dir.path().join("desktop")).unwrap();
        fs::write(dir.path().join("desktop/disk-layout.nix"), "").unwrap();
        assert!(layout(dir.path(), "desktop").is_ok());
    }

    #[test]
    fn backups_take_directories_and_git_but_not_the_hardware_configuration() {
        let dir = tempfile::tempdir().unwrap();
        for f in [
            "hardware-configuration.nix",
            "configuration.nix",
            "flake.nix",
        ] {
            fs::write(dir.path().join(f), "").unwrap();
        }
        fs::create_dir(dir.path().join(".git")).unwrap();
        fs::create_dir(dir.path().join("secrets")).unwrap();
        let names: Vec<_> = files_to_back_up(dir.path())
            .unwrap()
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, [".git", "configuration.nix", "flake.nix", "secrets"]);
    }

    #[test]
    fn the_boot_disk_gets_its_stable_by_id_name() {
        use std::os::unix::fs::symlink;
        let dir = tempfile::tempdir().unwrap();
        let disk = dir.path().join("sda");
        fs::write(&disk, "").unwrap();
        let ids = dir.path().join("by-id");
        fs::create_dir(&ids).unwrap();
        symlink(&disk, ids.join("wwn-0x1")).unwrap();
        symlink(&disk, ids.join("ata-MODEL_SERIAL")).unwrap();
        assert_eq!(
            by_id(&ids, &disk),
            ids.join("ata-MODEL_SERIAL").to_string_lossy()
        );
        assert_eq!(
            by_id(&ids, Path::new("/dev/nonexistent")),
            "/dev/nonexistent"
        );
        let other = dir.path().join("sdb");
        fs::write(&other, "").unwrap();
        assert_eq!(by_id(&ids, &other), other.to_string_lossy());
    }

    #[test]
    fn a_plain_password_is_not_accepted_as_a_hash() {
        let mut a = args();
        a.password_hash = Some("hunter2".into());
        let e = run(&a, Mode::Iso, &no_env).unwrap_err().to_string();
        assert!(e.contains("starting with $"), "{e}");
    }
}
