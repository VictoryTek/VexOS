//! vexctl: the only tool that writes the host state file.

mod apply;
mod backup;
mod disk;
mod install;
mod mergerfs;
mod migrate;
mod network;
mod path;
mod service;
mod state;
mod system;
mod update;
mod zfs;

use anyhow::{bail, Context, Result};
use apply::Scratch;
use clap::{Parser, Subcommand};
use serde_json::{json, Value};
use std::{
    fs,
    path::{Path, PathBuf},
    process::ExitCode,
};
use system::{step, Activation, Direction, Step};

#[derive(Parser)]
#[command(version, about = "Typed CLI for the VexOS host state file")]
struct Cli {
    /// State file to read and write.
    #[arg(long, global = true, default_value = "/etc/nixos/vexos.json")]
    file: PathBuf,

    /// Print one JSON object instead of text.
    #[arg(long, global = true)]
    json: bool,

    /// Directory holding the system profile and its generations.
    #[arg(long, global = true, hide = true, default_value = system::PROFILE_DIR)]
    profile_dir: PathBuf,

    /// The running system.
    #[arg(long, global = true, hide = true, default_value = system::CURRENT_SYSTEM)]
    current_system: PathBuf,

    /// Directory of the machine's flake, next to the state file.
    #[arg(long, global = true, hide = true, default_value = "/etc/nixos")]
    flake: PathBuf,

    /// URL of the release list, as GitHub's API returns it.
    #[arg(
        long,
        global = true,
        hide = true,
        default_value = "https://api.github.com/repos/VictoryTek/VexOS/releases?per_page=100"
    )]
    releases_from: String,

    /// What the wrapper flake's `vexos` input reads before the release tag.
    #[arg(long, global = true, hide = true, default_value = update::PIN_PREFIX)]
    release_flake: String,

    /// Read the schema from this file instead of the embedded one.
    #[arg(long, global = true, hide = true)]
    schema: Option<PathBuf>,

    /// The host's SSH key that sops-nix derives the age key from.
    #[arg(
        long,
        global = true,
        hide = true,
        default_value = "/etc/ssh/ssh_host_ed25519_key"
    )]
    host_key: PathBuf,

    /// The machine's id, the source of a new ZFS host id.
    #[arg(long, global = true, hide = true, default_value = "/etc/machine-id")]
    machine_id: PathBuf,

    /// What to back up, as the system wrote it.
    #[arg(
        long,
        global = true,
        hide = true,
        default_value = "/etc/vexos/backup.json"
    )]
    backup_config: PathBuf,

    /// Directory for the backup's lock and list of stopped units.
    #[arg(long, global = true, hide = true, default_value = "/run")]
    runtime_dir: PathBuf,

    /// The mounts of this process.
    #[arg(
        long,
        global = true,
        hide = true,
        default_value = "/proc/self/mountinfo"
    )]
    mountinfo: PathBuf,

    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Check the file against the schema and the rules between its settings.
    Validate,
    /// Print one setting, addressed by a dotted key such as boot.loader.
    Get { key: String },
    /// Set a setting. The value is JSON when it parses as JSON, else a string.
    Set {
        key: String,
        value: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Remove a setting, so its default applies again.
    Unset {
        key: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Show the machine's role, settings, release and current generation.
    Status,
    /// Build the system from the flake and activate it.
    Rebuild {
        /// Print the commands and run nothing.
        #[arg(long)]
        dry_run: bool,
    },
    /// Move to the newest release, then rebuild, unless that needs hours of local builds.
    Update {
        /// Report what an update would do and change nothing.
        #[arg(long)]
        check: bool,
    },
    /// Like update, and also bring every other flake input up to date.
    UpdateAll {
        /// Report what an update would do and change nothing.
        #[arg(long)]
        check: bool,
    },
    /// Go back to the previous generation and make it the boot default.
    Rollback {
        /// Print the commands and run nothing.
        #[arg(long)]
        dry_run: bool,
    },
    /// Go forward to the next generation and make it the boot default.
    Rollforward {
        /// Print the commands and run nothing.
        #[arg(long)]
        dry_run: bool,
    },
    /// List, enable or disable the server services this release has.
    Service {
        #[command(subcommand)]
        action: ServiceAction,
    },
    /// Set or remove the static IPv4 address of the wired network.
    StaticIp {
        #[command(subcommand)]
        action: StaticIpAction,
    },
    /// List, attach or detach NFS and CIFS shares from another machine.
    RemoteStorage {
        #[command(subcommand)]
        action: RemoteStorageAction,
    },
    /// Turn ZFS on, and create, import or release its pools.
    Zfs {
        #[command(subcommand)]
        action: ZfsAction,
    },
    /// Pool disks into /storage with mergerfs, and protect them with SnapRAID.
    Mergerfs {
        /// Exists while a recovery is unfinished; the SnapRAID units check it.
        #[arg(
            long,
            hide = true,
            default_value = "/var/lib/vexos/snapraid-recovering"
        )]
        recovering: PathBuf,
        #[command(subcommand)]
        action: MergerfsAction,
    },
    /// Back up the services' data with restic, or restore it.
    Backup {
        #[command(subcommand)]
        action: BackupAction,
    },
    /// Make the host's age key for secrets and print its public recipient.
    SecretsInit,
    /// Install VexOS: partition a disk from a live ISO, or switch an installed NixOS over.
    Install(Box<install::InstallArgs>),
    /// Bring the file to the format version this vexctl reads.
    Migrate {
        /// Change nothing; fail when a migration is pending.
        #[arg(long)]
        check: bool,
    },
}

#[derive(Subcommand)]
enum ZfsAction {
    /// Use ZFS on this machine.
    Enable {
        /// 8 hexadecimal digits of this machine; empty keeps or makes one.
        #[arg(long)]
        host_id: Option<String>,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Create a pool mounted at /<name> and import it at every boot.
    Create {
        pool: String,
        /// Disks as /dev/disk/by-id paths, with mirror or raidz[123] before each group.
        layout: Vec<String>,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Import an existing pool, now and at every boot.
    Import {
        pool: String,
        /// Take a pool another machine last used.
        #[arg(long)]
        force: bool,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Release a pool, keeping its data, and stop importing it.
    Export {
        pool: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Add empty disks to a pool. This cannot be undone.
    Add { pool: String, layout: Vec<String> },
    /// Add a copy of a disk of a pool.
    Attach {
        pool: String,
        existing: String,
        new: String,
    },
    /// Put an empty disk in the place of one of a pool.
    Replace {
        pool: String,
        old: String,
        new: String,
    },
    /// Destroy a pool and all its data, after its name is typed again.
    Destroy {
        pool: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
}

#[derive(Subcommand)]
enum MergerfsAction {
    /// Restore the files of a replaced pool disk from the parity.
    Recover {
        /// Such as disk2.
        name: String,
        /// The SnapRAID configuration of the running system.
        #[arg(long, hide = true, default_value = "/etc/snapraid.conf")]
        snapraid_conf: PathBuf,
    },
    /// Let syncs run again, giving up what a recovery did not restore.
    RecoverDone,
    /// Write all parity again.
    RebuildParity {
        /// The SnapRAID configuration of the running system.
        #[arg(long, hide = true, default_value = "/etc/snapraid.conf")]
        snapraid_conf: PathBuf,
    },
    /// Format an empty disk and add it to the pool.
    Add {
        /// A /dev/disk/by-id path.
        disk: String,
        /// Hold SnapRAID parity instead of files.
        #[arg(long)]
        parity: bool,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Add a disk with the ext4 or xfs filesystem it has, keeping its files.
    Adopt {
        /// A /dev/disk/by-id path.
        disk: String,
        /// It holds SnapRAID parity.
        #[arg(long)]
        parity: bool,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Format an empty disk and give it the place of a listed one.
    Replace {
        /// Such as disk2 or parity1.
        name: String,
        /// A /dev/disk/by-id path.
        disk: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Take a disk out of the pool; it keeps its files.
    Remove {
        /// Such as disk2 or parity1.
        name: String,
        /// The SnapRAID configuration of the running system.
        #[arg(long, hide = true, default_value = "/etc/snapraid.conf")]
        snapraid_conf: PathBuf,
        /// Go on though files on other disks changed since the last sync.
        #[arg(long)]
        force: bool,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
}

#[derive(Subcommand)]
enum BackupAction {
    /// Create the repository on the backup disk, share or server.
    Init,
    /// Back up every enabled service now.
    Now,
    /// The backups that can be restored.
    List,
    /// Replace a service's data with a backup of it.
    Restore {
        name: String,
        /// A snapshot id from `backup list`.
        #[arg(long, default_value = "latest")]
        snapshot: String,
    },
    /// Start the services an interrupted backup left stopped.
    #[command(hide = true)]
    Resume,
}

#[derive(Subcommand)]
enum ServiceAction {
    /// Every service and whether it is on.
    List,
    /// Turn a service on.
    Enable {
        name: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Turn a service off.
    Disable {
        name: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
}

#[derive(Subcommand)]
enum StaticIpAction {
    /// Use this address on the wired network instead of DHCP.
    Set {
        /// IPv4 address with prefix length, for example 192.168.1.10/24.
        address: String,
        /// Default IPv4 gateway.
        gateway: String,
        /// DNS server; repeat for more. Without any, 1.1.1.1 and 9.9.9.9 apply.
        #[arg(long)]
        dns: Vec<String>,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Go back to DHCP.
    Remove {
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
}

#[derive(Clone, clap::ValueEnum)]
enum ShareType {
    Nfs,
    Cifs,
}

#[derive(Subcommand)]
enum RemoteStorageAction {
    /// Every share and where it mounts.
    List,
    /// Mount a share. One on the same mount point is replaced.
    Attach {
        #[arg(long = "type", value_enum)]
        kind: ShareType,
        /// Host name or IP address of the file server.
        #[arg(long)]
        server: String,
        /// NFS export path, or CIFS share name.
        #[arg(long)]
        export: String,
        /// Absolute local directory to mount on.
        #[arg(long)]
        mount_point: String,
        /// CIFS: file on this machine with username= and password= lines.
        #[arg(long)]
        credentials_file: Option<String>,
        /// CIFS: local user id the files belong to.
        #[arg(long)]
        uid: Option<u64>,
        /// Group id with write access on the server.
        #[arg(long)]
        gid: Option<u64>,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
    /// Unmount a share and forget it.
    Detach {
        /// The share's mount point.
        mount_point: String,
        /// Build and activate the system after the change.
        #[arg(long)]
        rebuild: bool,
    },
}

/// What a command reports. `fields` are merged into the JSON object next to `ok`.
struct Outcome {
    ok: bool,
    text: String,
    fields: Value,
    errors: Vec<state::Problem>,
}

impl Outcome {
    fn ok(text: impl Into<String>, fields: Value) -> Self {
        Self {
            ok: true,
            text: text.into(),
            fields,
            errors: vec![],
        }
    }
    fn failed(errors: Vec<state::Problem>) -> Self {
        Self {
            ok: false,
            text: String::new(),
            fields: json!({}),
            errors,
        }
    }
    fn json(&self) -> Value {
        let mut out = json!({ "ok": self.ok });
        if let (Some(o), Some(f)) = (out.as_object_mut(), self.fields.as_object()) {
            o.extend(f.clone());
        }
        if !self.ok {
            out["errors"] = self
                .errors
                .iter()
                .map(|p| json!({ "path": p.path, "message": p.message }))
                .collect();
        }
        out
    }
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let outcome = cli
        .schema
        .as_deref()
        .map_or(Ok(()), state::use_schema_file)
        .and_then(|()| run(&cli))
        .unwrap_or_else(failure);
    if cli.json {
        println!("{}", outcome.json());
    } else if outcome.ok {
        if !outcome.text.is_empty() {
            println!("{}", outcome.text);
        }
    } else {
        for p in &outcome.errors {
            eprintln!("{}: {}", state::display_path(&p.path), p.message);
        }
    }
    if outcome.ok {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

/// An invalid state keeps one entry per problem; anything else is one
/// message about the file as a whole.
fn failure(e: anyhow::Error) -> Outcome {
    match e.downcast::<state::Invalid>() {
        Ok(state::Invalid(problems)) => Outcome::failed(problems),
        Err(e) => Outcome::failed(vec![problem("", format!("{e:#}"))]),
    }
}

fn problem(path: impl Into<String>, message: impl Into<String>) -> state::Problem {
    state::Problem {
        path: path.into(),
        message: message.into(),
    }
}

fn run(cli: &Cli) -> Result<Outcome> {
    match &cli.command {
        Command::Validate => {
            let doc = state::load(&cli.file)?;
            let problems = state::validate(&doc)?;
            Ok(if problems.is_empty() {
                Outcome::ok(format!("{} is valid", cli.file.display()), json!({}))
            } else {
                Outcome::failed(problems)
            })
        }
        Command::Get { key } => {
            let doc = state::load(&cli.file)?;
            Ok(match path::get(&doc, key)? {
                Some(Value::String(s)) => Outcome::ok(s.clone(), json!({ "key": key, "value": s })),
                Some(v) => Outcome::ok(v.to_string(), json!({ "key": key, "value": v })),
                None => Outcome::failed(vec![problem(key.as_str(), "not set")]),
            })
        }
        Command::Set {
            key,
            value,
            rebuild,
        } => {
            refuse_immutable(key)?;
            if *rebuild {
                system::require_root()?;
            }
            let mut doc = state::load(&cli.file)?;
            let new = serde_json::from_str(value).unwrap_or_else(|_| Value::String(value.clone()));
            let changed = path::get(&doc, key)? != Some(&new);
            path::set(&mut doc, key, new)?;
            state::write_if_changed(&cli.file, &doc, changed)?;
            Ok(after_change(cli, format!("{key} set"), changed, *rebuild)?)
        }
        Command::Unset { key, rebuild } => {
            refuse_immutable(key)?;
            if *rebuild {
                system::require_root()?;
            }
            let mut doc = state::load(&cli.file)?;
            let changed = path::unset(&mut doc, key)?;
            state::write_if_changed(&cli.file, &doc, changed)?;
            Ok(after_change(
                cli,
                if changed {
                    format!("{key} removed")
                } else {
                    format!("{key} was not set")
                },
                changed,
                *rebuild,
            )?)
        }
        Command::Service { action } => service(cli, action),
        Command::StaticIp { action } => static_ip(cli, action),
        Command::RemoteStorage { action } => remote_storage(cli, action),
        Command::Zfs { action } => zfs_command(cli, action),
        Command::Mergerfs { recovering, action } => mergerfs_command(cli, recovering, action),
        Command::Backup { action } => backup_command(cli, action),
        Command::SecretsInit => secrets_init(cli),
        Command::Install(args) => install(cli, args),
        Command::Status => status(cli),
        Command::Rebuild { dry_run } => rebuild(cli, *dry_run),
        Command::Update { check } => update(cli, false, *check),
        Command::UpdateAll { check } => update(cli, true, *check),
        Command::Rollback { dry_run } => move_generation(cli, Direction::Previous, *dry_run),
        Command::Rollforward { dry_run } => move_generation(cli, Direction::Next, *dry_run),
        Command::Migrate { check } => {
            let doc = state::load(&cli.file)?;
            let from = migrate::file_version(&doc)?;
            let to = state::current_version();
            // Rejects a file newer than this vexctl, with or without --check.
            let migrated = migrate::run(doc, migrate::STEPS, to)?;
            let pending = from < to;
            let fields = json!({
                "from": from,
                "to": to,
                "pending": pending && *check,
                "migrated": pending && !check,
            });
            if pending && *check {
                let message = format!("file is version {from}, migration to {to} is pending");
                return Ok(Outcome {
                    ok: false,
                    text: String::new(),
                    fields,
                    errors: vec![problem("/version", message)],
                });
            }
            if pending {
                state::write_checked(&cli.file, &migrated)?;
                return Ok(Outcome::ok(format!("migrated {from} -> {to}"), fields));
            }
            Ok(Outcome::ok(format!("version {from} is current"), fields))
        }
    }
}

fn service(cli: &Cli, action: &ServiceAction) -> Result<Outcome> {
    let catalog = service::catalog(&state::schema());
    let (name, on, rebuild_now) = match action {
        ServiceAction::List => {
            let doc = state::load(&cli.file)?;
            let list: Vec<Value> = catalog
                .iter()
                .map(|n| json!({ "name": n, "enabled": service::enabled(&doc, n) }))
                .collect();
            let text = catalog
                .iter()
                .map(|n| {
                    format!(
                        "{n}: {}",
                        if service::enabled(&doc, n) {
                            "on"
                        } else {
                            "off"
                        }
                    )
                })
                .collect::<Vec<_>>()
                .join("\n");
            return Ok(Outcome::ok(text, json!({ "services": list })));
        }
        ServiceAction::Enable { name, rebuild } => (name, true, *rebuild),
        ServiceAction::Disable { name, rebuild } => (name, false, *rebuild),
    };
    service::require_known(&catalog, name)?;
    if rebuild_now {
        system::require_root()?;
    }
    let mut doc = state::load(&cli.file)?;
    let changed = service::enabled(&doc, name) != on;
    if changed {
        path::set(&mut doc, &format!("services.{name}.enable"), json!(on))?;
    }
    state::write_if_changed(&cli.file, &doc, changed)?;
    let verb = if on { "enabled" } else { "disabled" };
    let mut outcome = after_change(cli, format!("{name} {verb}"), changed, rebuild_now)?;
    if let Some(o) = outcome.fields.as_object_mut() {
        o.insert("service".into(), json!(name));
        o.insert("enabled".into(), json!(on));
    }
    Ok(outcome)
}

/// Pool disk commands (docs/adr/0031-mergerfs-snapraid.md).
fn mergerfs_command(cli: &Cli, marker: &Path, action: &MergerfsAction) -> Result<Outcome> {
    // Neither changes the state file.
    match action {
        MergerfsAction::Recover {
            name,
            snapraid_conf,
        } => {
            let doc = state::load(&cli.file)?;
            mergerfs::recover(&doc, name, snapraid_conf, marker, cli.json)?;
            return Ok(Outcome::ok(format!("{name} restored"), json!({})));
        }
        MergerfsAction::RebuildParity { snapraid_conf } => {
            let doc = state::load(&cli.file)?;
            mergerfs::rebuild_parity(&doc, snapraid_conf, marker, cli.json)?;
            return Ok(Outcome::ok("parity rebuilt".to_string(), json!({})));
        }
        MergerfsAction::RecoverDone => {
            mergerfs::recovered(marker)?;
            return Ok(Outcome::ok("syncs run again".to_string(), json!({})));
        }
        _ => {}
    }
    let rebuild_now = match action {
        MergerfsAction::Add { rebuild, .. }
        | MergerfsAction::Adopt { rebuild, .. }
        | MergerfsAction::Replace { rebuild, .. }
        | MergerfsAction::Remove { rebuild, .. } => *rebuild,
        MergerfsAction::Recover { .. }
        | MergerfsAction::RecoverDone
        | MergerfsAction::RebuildParity { .. } => false,
    };
    if rebuild_now {
        system::require_root()?;
    }
    let mut doc = state::load(&cli.file)?;
    let before = doc.clone();
    let kind = |parity: bool| {
        if parity {
            mergerfs::Kind::Parity
        } else {
            mergerfs::Kind::Data
        }
    };
    let text = match action {
        MergerfsAction::Add { disk, parity, .. } => {
            let name = mergerfs::add(&mut doc, kind(*parity), disk, cli.json)?;
            format!("{disk} is {name}")
        }
        MergerfsAction::Adopt { disk, parity, .. } => {
            let name = mergerfs::adopt(&mut doc, kind(*parity), disk)?;
            format!("{disk} is {name}")
        }
        MergerfsAction::Replace { name, disk, .. } => {
            mergerfs::replace(&mut doc, name, disk, cli.json)?;
            format!("{disk} is {name}")
        }
        MergerfsAction::Remove {
            name,
            snapraid_conf,
            force,
            ..
        } => {
            mergerfs::remove(&mut doc, name, snapraid_conf, marker, *force, cli.json)?;
            format!("{name} removed")
        }
        MergerfsAction::Recover { .. }
        | MergerfsAction::RecoverDone
        | MergerfsAction::RebuildParity { .. } => {
            unreachable!("handled above")
        }
    };
    let changed = doc != before;
    state::write_if_changed(&cli.file, &doc, changed)?;
    after_change(cli, text, changed, rebuild_now)
}

/// Pool commands (docs/adr/0030-zfs-pools.md).
fn zfs_command(cli: &Cli, action: &ZfsAction) -> Result<Outcome> {
    // Disk changes within a pool leave the state file as it is.
    match action {
        ZfsAction::Add { pool, layout } => {
            zfs::add(pool, layout, cli.json)?;
            return Ok(Outcome::ok(format!("disks added to {pool}"), json!({})));
        }
        ZfsAction::Attach {
            pool,
            existing: old,
            new,
        } => {
            zfs::join("attach", pool, old, new, cli.json)?;
            return Ok(Outcome::ok(format!("{new} attached"), json!({})));
        }
        ZfsAction::Replace { pool, old, new } => {
            zfs::join("replace", pool, old, new, cli.json)?;
            return Ok(Outcome::ok(format!("{new} replaces {old}"), json!({})));
        }
        _ => {}
    }
    let rebuild_now = match action {
        ZfsAction::Enable { rebuild, .. }
        | ZfsAction::Create { rebuild, .. }
        | ZfsAction::Import { rebuild, .. }
        | ZfsAction::Export { rebuild, .. }
        | ZfsAction::Destroy { rebuild, .. } => *rebuild,
        ZfsAction::Add { .. } | ZfsAction::Attach { .. } | ZfsAction::Replace { .. } => false,
    };
    if rebuild_now {
        system::require_root()?;
    }
    let mut doc = state::load(&cli.file)?;
    let (changed, text) = match action {
        ZfsAction::Enable { host_id, .. } => {
            let host_id = host_id.as_deref().filter(|id| !id.is_empty());
            let changed = zfs::enable(&mut doc, host_id, &cli.machine_id)?;
            (changed, "ZFS enabled".to_string())
        }
        ZfsAction::Create { pool, layout, .. } => (
            zfs::create(&mut doc, pool, layout, cli.json)?,
            format!("pool {pool} created"),
        ),
        ZfsAction::Import { pool, force, .. } => (
            zfs::import(&mut doc, pool, *force, cli.json)?,
            format!("pool {pool} imported"),
        ),
        ZfsAction::Export { pool, .. } => (
            zfs::release(&mut doc, pool, false, cli.json)?,
            format!("pool {pool} released"),
        ),
        ZfsAction::Destroy { pool, .. } => (
            zfs::release(&mut doc, pool, true, cli.json)?,
            format!("pool {pool} destroyed"),
        ),
        ZfsAction::Add { .. } | ZfsAction::Attach { .. } | ZfsAction::Replace { .. } => {
            unreachable!("handled above")
        }
    };
    state::write_if_changed(&cli.file, &doc, changed)?;
    after_change(cli, text, changed, rebuild_now)
}

fn backup_command(cli: &Cli, action: &BackupAction) -> Result<Outcome> {
    let host = backup::Host {
        runtime_dir: cli.runtime_dir.clone(),
        mountinfo: cli.mountinfo.clone(),
        json: cli.json,
    };
    if let BackupAction::Resume = action {
        backup::resume(&host)?;
        return Ok(Outcome::ok("", json!({})));
    }
    let cfg = backup::load(&cli.backup_config)?;
    match action {
        BackupAction::Init => {
            backup::init(&cfg, &host)?;
            Ok(Outcome::ok("repository created", json!({})))
        }
        BackupAction::Now => {
            let (saved, failed) = backup::now(&cfg, &host)?;
            let fields = json!({ "backedUp": saved });
            if failed.is_empty() {
                return Ok(Outcome::ok(
                    format!("backed up: {}", saved.join(", ")),
                    fields,
                ));
            }
            Ok(Outcome {
                ok: false,
                text: String::new(),
                fields,
                errors: failed
                    .into_iter()
                    .map(|(name, message)| problem(name, message))
                    .collect(),
            })
        }
        BackupAction::List => {
            let found = backup::list(&cfg)?;
            let text = found
                .iter()
                .map(|s| format!("{}  {}  {}", s.service, &s.id[..s.id.len().min(8)], s.time))
                .collect::<Vec<_>>()
                .join("\n");
            let list: Vec<Value> = found
                .iter()
                .map(|s| json!({ "service": s.service, "id": s.id, "time": s.time }))
                .collect();
            Ok(Outcome::ok(text, json!({ "snapshots": list })))
        }
        BackupAction::Restore { name, snapshot } => {
            let (used, aside) = backup::restore(&cfg, &host, name, snapshot)?;
            let aside: Vec<String> = aside.iter().map(|p| p.display().to_string()).collect();
            Ok(Outcome::ok(
                format!(
                    "{name} restored from {}. The data it had is in {}: delete it once {name} is checked.",
                    used.time,
                    aside.join(" and ")
                ),
                json!({ "service": name, "snapshot": used.id, "aside": aside }),
            ))
        }
        BackupAction::Resume => unreachable!("handled above"),
    }
}

fn static_ip(cli: &Cli, action: &StaticIpAction) -> Result<Outcome> {
    let rebuild_now = match action {
        StaticIpAction::Set { rebuild, .. } | StaticIpAction::Remove { rebuild } => *rebuild,
    };
    if rebuild_now {
        system::require_root()?;
    }
    let mut doc = state::load(&cli.file)?;
    let (changed, text) = match action {
        StaticIpAction::Set {
            address,
            gateway,
            dns,
            ..
        } => (
            network::set_static_ip(&mut doc, address, gateway, dns)?,
            format!("static address {address} set"),
        ),
        StaticIpAction::Remove { .. } => (
            network::remove_static_ip(&mut doc)?,
            "static address removed, DHCP applies".to_string(),
        ),
    };
    state::write_if_changed(&cli.file, &doc, changed)?;
    after_change(cli, text, changed, rebuild_now)
}

fn remote_storage(cli: &Cli, action: &RemoteStorageAction) -> Result<Outcome> {
    let rebuild_now = match action {
        RemoteStorageAction::List => false,
        RemoteStorageAction::Attach { rebuild, .. }
        | RemoteStorageAction::Detach { rebuild, .. } => *rebuild,
    };
    if rebuild_now {
        system::require_root()?;
    }
    let mut doc = state::load(&cli.file)?;
    let (changed, text) = match action {
        RemoteStorageAction::List => {
            let list = network::shares(&doc);
            let text = list
                .iter()
                .map(network::describe)
                .collect::<Vec<_>>()
                .join("\n");
            return Ok(Outcome::ok(text, json!({ "remoteStorage": list })));
        }
        RemoteStorageAction::Attach {
            kind,
            server,
            export,
            mount_point,
            credentials_file,
            uid,
            gid,
            ..
        } => {
            let share = network::Share {
                kind: match kind {
                    ShareType::Nfs => "nfs",
                    ShareType::Cifs => "cifs",
                }
                .into(),
                server: server.clone(),
                export: export.clone(),
                mount_point: mount_point.clone(),
                credentials_file: credentials_file.clone(),
                uid: *uid,
                gid: *gid,
            };
            (
                network::attach(&mut doc, &share)?,
                format!("{mount_point} attached"),
            )
        }
        RemoteStorageAction::Detach { mount_point, .. } => (
            network::detach(&mut doc, mount_point)?,
            format!("{mount_point} detached"),
        ),
    };
    state::write_if_changed(&cli.file, &doc, changed)?;
    after_change(cli, text, changed, rebuild_now)
}

/// Install VexOS (docs/adr/0018-installer.md). On a live ISO: partition the
/// disk (or resume an earlier attempt on it), generate the hardware
/// configuration, write the state file and wrapper flake, `nixos-install`. On an
/// installed NixOS: keep its hardware configuration, set the rest aside, write
/// the same two files and rebuild. Either way the user's password is set from a
/// hash and root stays locked.
fn install(cli: &Cli, args: &install::InstallArgs) -> Result<Outcome> {
    use install::Mode;
    if !args.dry_run {
        system::require_root()?;
    }
    let facts = install::Facts::detect();
    let mode = args.mode.unwrap_or_else(|| facts.mode());
    if mode == Mode::Iso && !args.dry_run && !facts.live_media() {
        bail!("this is not a NixOS live ISO or netboot system; the installer formats disks only there");
    }
    let env = |n: &str| std::env::var(n).ok().filter(|v| !v.is_empty());
    let mut a = install::collect(
        args,
        mode,
        &facts,
        &env,
        &mut install::Tty,
        &install::mkpasswd,
    )?;
    // The boot loader finds its disk by a name that survives renumbering.
    if !args.dry_run {
        a.boot_device = a
            .boot_device
            .map(|d| install::by_id(Path::new("/dev/disk/by-id"), Path::new(&d)));
    }

    // Everything is checked before the first change.
    let doc = install::state(&a, state::current_version(), &args.state_version);
    state::check(&doc)?;
    let (flake_dir, state_file) = match mode {
        Mode::Iso => {
            let dir = args.root.join("etc/nixos");
            (dir.clone(), dir.join("vexos.json"))
        }
        Mode::Existing => (cli.flake.clone(), cli.file.clone()),
    };
    let layout = match mode {
        Mode::Iso => Some(install::layout(&args.profiles_dir, &a.role)?),
        Mode::Existing => None,
    };
    let write_files = || -> Result<()> {
        fs::create_dir_all(&flake_dir)
            .with_context(|| format!("cannot create {}", flake_dir.display()))?;
        state::write_checked(&state_file, &doc)?;
        fs::copy(&args.template, flake_dir.join("flake.nix"))
            .with_context(|| format!("cannot write {}", flake_dir.join("flake.nix").display()))?;
        Ok(())
    };
    if mode == Mode::Existing && !args.dry_run {
        if !flake_dir.join("hardware-configuration.nix").is_file() {
            bail!(
                "{} has no hardware-configuration.nix: this is not an installed NixOS to switch over; boot the NixOS live ISO and run the installer there",
                flake_dir.display()
            );
        }
        if state_file.exists() {
            bail!(
                "{} exists: this machine already runs VexOS; change it with vexctl set, update or rebuild",
                state_file.display()
            );
        }
    }
    let login = format!("{}:{}\n", a.user, a.password_hash);

    let mut run = Runner {
        dry_run: args.dry_run,
        json: cli.json,
        steps: vec![],
    };
    let mut resumed = false;
    let mut rebuilt: Vec<Value> = vec![];
    let mut before_rebuild = 0;
    match mode {
        Mode::Iso => {
            let disk = a.disk.clone().unwrap_or_default();
            let layout = layout.unwrap_or_default();
            if !args.dry_run && !Path::new(&disk).exists() {
                bail!("{disk} does not exist");
            }
            resumed = install::prepare_disk(&a, args, &layout, &mut run, &mut install::Tty)?;
            if args.stop_after_format {
                return Ok(Outcome::ok(
                    "stopped after formatting",
                    json!({ "mode": "iso", "resume": resumed, "steps": run.steps }),
                ));
            }
            if resumed && !args.dry_run {
                let old = fs::read_to_string(&state_file)
                    .ok()
                    .and_then(|t| serde_json::from_str::<Value>(&t).ok());
                install::check_resume_role(old.as_ref(), &a.role)?;
            }
            run.exec(install::generate_config_step(&args.root))?;
            if !args.dry_run {
                write_files()?;
                // Not used: the wrapper flake is the configuration.
                let _ = fs::remove_file(flake_dir.join("configuration.nix"));
            }
            run.exec(install::lock_step(&flake_dir))?;
            run.exec(install::install_step(&flake_dir, &args.root))?;
            run.exec_stdin(install::chpasswd_step(Some(&args.root)), &login)?;
            if !args.dry_run {
                install::finish(&args.root)?;
            }
        }
        Mode::Existing => {
            let profile = system::profile_system(&cli.profile_dir);
            let before = fs::read_link(&profile).ok();
            let mut aside = None;
            if !args.dry_run {
                let moved = files_aside(&flake_dir)?;
                if let Err(e) = write_files() {
                    rollback(&moved, &flake_dir, &state_file);
                    return Err(e);
                }
                if let Some(dir) = &moved.dir {
                    eprintln!(
                        "The previous files in {} are in {}",
                        flake_dir.display(),
                        dir.display()
                    );
                }
                aside = Some(moved);
            }
            let built = (|| -> Result<()> {
                run.exec(install::lock_step(&flake_dir))?;
                before_rebuild = run.steps.len();
                let outcome = rebuild(cli, args.dry_run)?;
                if let Some(Value::Array(s)) = outcome.fields.get("steps") {
                    rebuilt = s.clone();
                }
                Ok(())
            })();
            if let Err(e) = built {
                // A build that failed before the system changed leaves nothing
                // behind: the old files return and the install can be run again.
                if let Some(moved) = &aside {
                    if fs::read_link(&profile).ok() == before {
                        rollback(moved, &flake_dir, &state_file);
                        return Err(
                            e.context("the previous files are back in place; nothing changed")
                        );
                    }
                }
                let user = &a.user;
                return Err(e.context(format!(
                    "the system profile changed but the activation did not finish: run `vexctl rebuild`, then `useradd --create-home {user}` if `id {user}` fails, `passwd {user}` and `passwd -l root`"
                )));
            }
            let user = a.user.clone();
            (|| -> Result<()> {
                // A rebuild that only takes effect at the next boot has not created the user yet.
                if !args.dry_run && system::capture(&step(["id", "-u", &a.user])).is_err() {
                    run.exec(install::useradd_step(&a.user))?;
                }
                run.exec_stdin(install::chpasswd_step(None), &login)?;
                run.exec(install::lock_root_step())
            })()
            .with_context(|| {
                format!("the system is switched but not finished: run `useradd --create-home {user}` if `id {user}` fails, `passwd {user}` and `passwd -l root`")
            })?;
        }
    }
    if a.reboot {
        run.exec(step(["reboot"]))?;
    }
    let mut steps: Vec<Value> = run.steps.iter().map(|s| json!(s)).collect();
    for (i, s) in rebuilt.into_iter().enumerate() {
        steps.insert(before_rebuild + i, s);
    }
    let text = steps
        .iter()
        .filter_map(|s| s.as_array())
        .map(|s| {
            s.iter()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join(" ")
        })
        .collect::<Vec<_>>()
        .join("\n");
    Ok(Outcome::ok(
        text,
        json!({
            "mode": mode.as_str(),
            "resume": resumed,
            "role": a.role,
            "hostName": a.hostname,
            "steps": steps,
        }),
    ))
}

/// Undo `files_aside` and the files written after it.
fn rollback(aside: &Aside, flake_dir: &Path, state_file: &Path) {
    for f in [
        state_file,
        &flake_dir.join("flake.nix"),
        &flake_dir.join("flake.lock"),
    ] {
        let _ = fs::remove_file(f);
    }
    aside.restore();
    if let Some(dir) = &aside.dir {
        // Only an empty directory goes.
        let _ = fs::remove_dir(dir);
    }
}

/// What `files_aside` moved, so a failed install can put it back.
struct Aside {
    dir: Option<PathBuf>,
    moved: Vec<(PathBuf, PathBuf)>,
}

impl Aside {
    fn restore(&self) {
        for (from, to) in &self.moved {
            let _ = fs::rename(to, from);
        }
    }
}

/// Move everything in an installed system's flake directory but its hardware
/// configuration into `<dir>.pre-vexos-<time>`.
fn files_aside(dir: &Path) -> Result<Aside> {
    let files = install::files_to_back_up(dir)?;
    if files.is_empty() {
        return Ok(Aside {
            dir: None,
            moved: vec![],
        });
    }
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default();
    let name = dir
        .file_name()
        .map(|n| n.to_string_lossy())
        .unwrap_or_default();
    let aside = dir.with_file_name(format!("{name}.pre-vexos-{secs}"));
    fs::create_dir_all(&aside)?;
    let mut out = Aside {
        dir: Some(aside.clone()),
        moved: vec![],
    };
    for f in files {
        let to = aside.join(f.file_name().unwrap_or_default());
        if let Err(e) = fs::rename(&f, &to) {
            out.restore();
            return Err(e).with_context(|| format!("cannot move {}", f.display()));
        }
        out.moved.push((f, to));
    }
    Ok(out)
}

/// Create the host's ed25519 key when it has none (that needs write access to
/// the key's directory, normally root), and print the age recipient sops-nix
/// derives from it, for the `.sops.yaml` of whoever encrypts `secrets.yaml`
/// (docs/adr/0007-no-personal-data-and-sops-secrets.md).
fn secrets_init(cli: &Cli) -> Result<Outcome> {
    let key = cli.host_key.to_string_lossy().into_owned();
    let created = !cli.host_key.exists();
    if created {
        system::run(
            &step(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", &key]),
            cli.json,
        )?;
    }
    let public = format!("{key}.pub");
    if !Path::new(&public).exists() {
        bail!(
            "{key} has no public half at {public}; restore it or remove the key to make a new one"
        );
    }
    let recipient = system::capture(&step(["ssh-to-age", "-i", &public]))?;
    let recipient = recipient.trim();
    Ok(Outcome::ok(
        recipient,
        json!({ "ageRecipient": recipient, "hostKey": key, "created": created }),
    ))
}

fn refuse_immutable(key: &str) -> Result<()> {
    let top = key.split('.').next().unwrap_or(key);
    if state::IMMUTABLE.contains(&top) {
        bail!("'{top}' is not changed by set or unset (version: use migrate; stateVersion and role: set at install)");
    }
    Ok(())
}

/// Report a state change, and rebuild when asked and something changed.
fn after_change(cli: &Cli, text: String, changed: bool, rebuild_now: bool) -> Result<Outcome> {
    if !(rebuild_now && changed) {
        return Ok(Outcome::ok(text, json!({ "changed": changed })));
    }
    let mut outcome = rebuild(cli, false)?;
    if let Some(o) = outcome.fields.as_object_mut() {
        o.insert("changed".into(), json!(changed));
    }
    outcome.text = format!("{text}\n{}", outcome.text);
    Ok(outcome)
}

fn status(cli: &Cli) -> Result<Outcome> {
    let doc = state::load(&cli.file)?;
    let mut fields = serde_json::Map::new();
    let mut lines = vec![];
    for key in ["role", "hostName", "gpu", "platform"] {
        if let Some(v) = path::get(&doc, key)?.and_then(Value::as_str) {
            fields.insert(key.into(), json!(v));
            lines.push(format!("{key}: {v}"));
        }
    }
    if let Some(release) = flake_release(&cli.flake) {
        lines.push(format!("release: {release}"));
        fields.insert("release".into(), json!(release));
    }
    if let Ok(generation) = system::current_generation(&cli.profile_dir) {
        lines.push(format!("generation: {generation}"));
        fields.insert("generation".into(), json!(generation));
    }
    Ok(Outcome::ok(lines.join("\n"), Value::Object(fields)))
}

/// The release tag the machine's flake pins `vexos` to, from its lock file.
fn flake_release(flake: &Path) -> Option<String> {
    let lock: Value =
        serde_json::from_str(&fs::read_to_string(flake.join("flake.lock")).ok()?).ok()?;
    lock["nodes"]["vexos"]["original"]["ref"]
        .as_str()
        .map(str::to_string)
}

impl install::Machine for Runner {
    fn lsblk(&mut self, disk: Option<&str>) -> Result<String> {
        system::capture(&install::lsblk_step(disk))
    }
    fn claim(&mut self, disk: &str) -> Result<()> {
        install::claim(Path::new(disk))
    }
    fn exec(&mut self, step: system::Step) -> Result<()> {
        Runner::exec(self, step)
    }
}

/// Runs steps, or only records them for `--dry-run`.
struct Runner {
    dry_run: bool,
    json: bool,
    steps: Vec<Step>,
}

impl Runner {
    fn exec(&mut self, step: Step) -> Result<()> {
        if !self.dry_run {
            system::run(&step, self.json)?;
        }
        self.steps.push(step);
        Ok(())
    }

    fn exec_stdin(&mut self, step: Step, input: &str) -> Result<()> {
        if !self.dry_run {
            system::run_with_stdin(&step, input, self.json)?;
        }
        self.steps.push(step);
        Ok(())
    }

    /// Make `toplevel` take effect: live when that is safe, else as the next
    /// boot, with a marker that a reboot is due.
    fn activate(&mut self, cli: &Cli, toplevel: &Path) -> Result<Activation> {
        let how = system::decide(&cli.current_system, toplevel);
        for s in system::activation_steps(toplevel, how) {
            self.exec(s)?;
        }
        if !self.dry_run {
            match how {
                Activation::Boot => fs::write(system::REBOOT_REQUIRED, "")
                    .with_context(|| format!("cannot write {}", system::REBOOT_REQUIRED))?,
                // The running session now matches the system: no reboot is due.
                Activation::Switch => {
                    let _ = fs::remove_file(system::REBOOT_REQUIRED);
                }
            }
        }
        Ok(how)
    }

    fn fields(&self, activation: Option<Activation>) -> serde_json::Map<String, Value> {
        let mut f = serde_json::Map::new();
        f.insert("steps".into(), json!(self.steps));
        if let Some(a) = activation {
            f.insert("activation".into(), json!(a.as_str()));
            f.insert("rebootRequired".into(), json!(a == Activation::Boot));
        }
        f
    }
}

const BOOT_NOTE: &str = "This change cannot be applied to the running system (ZFS is added, \
the display manager changes, or /tmp stops being a tmpfs), so this generation is the next boot default and the running \
system is untouched. Reboot to start it.";

fn toplevel_attr(cli: &Cli) -> String {
    toplevel_attr_in(&cli.flake)
}

fn toplevel_attr_in(flake: &Path) -> String {
    format!(
        "{}#nixosConfigurations.vexos.config.system.build.toplevel",
        flake.display()
    )
}

/// Move the flake to the newest release (and, with `all`, every input), and
/// rebuild when that is cheap. The work happens in a scratch copy, where the
/// target release's own vexctl migrates the state file; the live files change
/// only once the plan passes, and go back if the rebuild fails before it
/// changed the system.
fn update(cli: &Cli, all: bool, check: bool) -> Result<Outcome> {
    if !check {
        system::require_root()?;
    }
    let flake_nix = cli.flake.join("flake.nix");
    let text = fs::read_to_string(&flake_nix)
        .with_context(|| format!("cannot read {}", flake_nix.display()))?;
    let from = update::pinned(&text, &cli.release_flake)?;
    // Before anything else: without a readable release list nothing changes.
    let to = system::capture(&step([
        "curl",
        "--fail",
        "--silent",
        "--show-error",
        "--location",
        "--max-time",
        "30",
        &cli.releases_from,
    ]))
    .and_then(|list| update::newest(&list))
    .with_context(|| format!("cannot find the newest release at {}", cli.releases_from))?;
    // The pinned release was withdrawn and nothing newer is out: moving back
    // is a downgrade, and building the pin would activate it again.
    if to < from {
        bail!(
            "{} is pinned but not published (newest: {}); nothing changed until a newer release is out",
            from.tag(),
            to.tag()
        );
    }

    let scratch = Scratch::copy_of(&cli.flake)?;
    let work = scratch.path();
    if to != from {
        fs::write(
            work.join("flake.nix"),
            update::set_pin(&text, &cli.release_flake, &to)?,
        )
        .context("cannot write the scratch flake.nix")?;
    }
    let dir = work.to_string_lossy();
    let mut lock = vec!["nix", "flake", "update", "--flake", &dir];
    if !all {
        lock.push("vexos");
    }
    system::run(
        &lock.iter().map(|s| s.to_string()).collect::<Step>(),
        cli.json,
    )?;
    migrate_with_target(&dir, work)?;
    let dry = system::capture_stderr(&step([
        "nix",
        "build",
        "--dry-run",
        "--no-link",
        &toplevel_attr_in(work),
    ]))?;
    let plan = update::plan(&dry)?;
    let mut fields = json!({
        "releaseFrom": from.tag(),
        "releaseTo": to.tag(),
        "localBuilds": plan.compiled().len(),
    });
    if let Some((reason, heavy)) = update::block_reason(&plan) {
        fields["blocked"] = json!(true);
        fields["heavy"] = json!(heavy);
        return Ok(Outcome {
            ok: false,
            text: String::new(),
            fields,
            errors: vec![problem("", reason)],
        });
    }
    fields["blocked"] = json!(false);
    if check {
        return Ok(Outcome::ok(
            format!("update to {} is cheap enough to build here", to.tag()),
            fields,
        ));
    }

    let generation = || system::current_generation(&cli.profile_dir).ok();
    let mut done = scratch.apply(generation, || rebuild(cli, false))?;
    if let (Some(o), Some(f)) = (done.fields.as_object_mut(), fields.as_object()) {
        o.extend(f.clone());
    }
    done.text = format!("{} -> {}\n{}", from.tag(), to.tag(), done.text);
    Ok(done)
}

/// Bring the scratch state file to the format the locked `vexos` reads, with
/// that release's own vexctl. Building the tool evaluates none of this
/// machine's configuration, which an older state file would fail.
fn migrate_with_target(flake: &str, work: &Path) -> Result<()> {
    let tool = system::capture(&step([
        "nix",
        "build",
        "--no-link",
        "--print-out-paths",
        "--inputs-from",
        flake,
        "vexos#vexctl",
    ]))
    .context("cannot build the target release's vexctl")?;
    let tool = format!("{}/bin/vexctl", tool.lines().last().unwrap_or_default());
    let state = work.join("vexos.json");
    let state = state.to_string_lossy();
    // `validate` also covers a release whose rules changed without its version.
    for command in ["migrate", "validate"] {
        system::capture(&step([&tool, "--file", &state, command]))
            .with_context(|| format!("the target release cannot {command} this state file"))?;
    }
    Ok(())
}

fn rebuild(cli: &Cli, dry_run: bool) -> Result<Outcome> {
    if !dry_run {
        system::require_root()?;
    }
    let mut run = Runner {
        dry_run,
        json: cli.json,
        steps: vec![],
    };
    let attr = toplevel_attr(cli);
    let build = step(["nix", "build", "--no-link", "--print-out-paths", &attr]);
    let profile = system::profile_system(&cli.profile_dir);
    let (profile, current) = (
        profile.to_string_lossy(),
        cli.current_system.to_string_lossy(),
    );
    if dry_run {
        run.steps.push(build);
        run.steps
            .push(step(["nvd", "diff", &current, "<built system>"]));
        run.steps
            .push(step(["nix-env", "-p", &profile, "--set", "<built system>"]));
        return Ok(Outcome::ok(
            render(&run.steps),
            Value::Object(run.fields(None)),
        ));
    }
    let built = PathBuf::from(system::capture(&build)?.lines().last().unwrap_or_default());
    run.steps.push(build);
    // The diff is for the person reading; a failure of nvd does not stop the switch.
    let _ = run.exec(step(["nvd", "diff", &current, &built.to_string_lossy()]));
    run.exec(step([
        "nix-env",
        "-p",
        &profile,
        "--set",
        &built.to_string_lossy(),
    ]))?;
    let how = run.activate(cli, &built)?;
    Ok(Outcome::ok(
        if how == Activation::Boot {
            BOOT_NOTE
        } else {
            "system switched"
        },
        Value::Object(run.fields(Some(how))),
    ))
}

fn move_generation(cli: &Cli, direction: Direction, dry_run: bool) -> Result<Outcome> {
    if !dry_run {
        system::require_root()?;
    }
    let gens = system::generations(&cli.profile_dir)?;
    let here = system::current_generation(&cli.profile_dir)?;
    let Some(target) = system::neighbour(&gens, here, direction) else {
        let which = match direction {
            Direction::Previous => "previous",
            Direction::Next => "next",
        };
        return Ok(Outcome::failed(vec![problem(
            "",
            format!("no {which} generation to generation {here}"),
        )]));
    };
    let mut run = Runner {
        dry_run,
        json: cli.json,
        steps: vec![],
    };
    let profile = system::profile_system(&cli.profile_dir);
    run.exec(step([
        "nix-env",
        "-p",
        &profile.to_string_lossy(),
        "--switch-generation",
        &target.to_string(),
    ]))?;
    let toplevel = cli.profile_dir.join(format!("system-{target}-link"));
    let how = run.activate(cli, &toplevel)?;
    let mut fields = run.fields(Some(how));
    fields.insert("generation".into(), json!(target));
    Ok(Outcome::ok(
        if how == Activation::Boot {
            BOOT_NOTE.to_string()
        } else {
            format!("switched to generation {target}")
        },
        Value::Object(fields),
    ))
}

fn render(steps: &[Step]) -> String {
    steps
        .iter()
        .map(|s| s.join(" "))
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_rollback_restores_the_old_files_and_removes_the_new_ones() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("nixos");
        fs::create_dir_all(dir.join(".git")).unwrap();
        fs::write(dir.join("hardware-configuration.nix"), "hw").unwrap();
        fs::write(dir.join("flake.nix"), "old").unwrap();

        let moved = files_aside(&dir).unwrap();
        assert!(!dir.join("flake.nix").exists() && !dir.join(".git").exists());
        fs::write(dir.join("flake.nix"), "new").unwrap();
        fs::write(dir.join("vexos.json"), "{}").unwrap();
        fs::write(dir.join("flake.lock"), "{}").unwrap();

        rollback(&moved, &dir, &dir.join("vexos.json"));
        assert!(
            !moved.dir.as_ref().unwrap().exists(),
            "the empty backup directory is removed"
        );
        assert_eq!(fs::read_to_string(dir.join("flake.nix")).unwrap(), "old");
        assert!(dir.join(".git").is_dir());
        assert!(dir.join("hardware-configuration.nix").exists());
        assert!(!dir.join("vexos.json").exists() && !dir.join("flake.lock").exists());
    }
}
