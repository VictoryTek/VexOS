//! vexctl: the only tool that writes the host state file.

mod migrate;
mod path;
mod state;
mod system;
mod update;

use anyhow::{bail, Context, Result};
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

    /// Git repository whose tags are the releases.
    #[arg(
        long,
        global = true,
        hide = true,
        default_value = "https://github.com/VictoryTek/VexOS"
    )]
    releases_from: String,

    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Check the file against the schema.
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
    /// Bring the file to the format version this vexctl reads.
    Migrate {
        /// Change nothing; fail when a migration is pending.
        #[arg(long)]
        check: bool,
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
    let outcome = run(&cli).unwrap_or_else(failure);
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

/// An invalid state keeps one entry per schema problem; anything else is one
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
            if changed {
                state::write_checked(&cli.file, &doc)?;
            }
            Ok(after_change(cli, format!("{key} set"), changed, *rebuild)?)
        }
        Command::Unset { key, rebuild } => {
            refuse_immutable(key)?;
            if *rebuild {
                system::require_root()?;
            }
            let mut doc = state::load(&cli.file)?;
            let changed = path::unset(&mut doc, key)?;
            if changed {
                state::write_checked(&cli.file, &doc)?;
            }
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

    /// Make `toplevel` take effect: live when that is safe, else as the next
    /// boot, with a marker that a reboot is due.
    fn activate(&mut self, cli: &Cli, toplevel: &Path) -> Result<Activation> {
        let how = system::decide(
            system::display_manager(&cli.current_system).as_deref(),
            system::display_manager(toplevel).as_deref(),
        );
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

const BOOT_NOTE: &str = "The display manager changes, so this generation is the next boot default \
and the running session is untouched. Reboot to start it.";

fn toplevel_attr(cli: &Cli) -> String {
    format!(
        "{}#nixosConfigurations.vexos.config.system.build.toplevel",
        cli.flake.display()
    )
}

/// The files an update edits, as they were, so a blocked or failed update leaves them alone.
struct Snapshot(Vec<(PathBuf, Option<Vec<u8>>)>);

impl Snapshot {
    fn take(paths: &[PathBuf]) -> Result<Self> {
        let mut saved = vec![];
        for p in paths {
            let content = match fs::read(p) {
                Ok(c) => Some(c),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
                Err(e) => return Err(e).with_context(|| format!("cannot read {}", p.display())),
            };
            saved.push((p.clone(), content));
        }
        Ok(Self(saved))
    }

    fn restore(&self) -> Result<()> {
        for (p, content) in &self.0 {
            match content {
                Some(c) => fs::write(p, c),
                None => match fs::remove_file(p) {
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
                    r => r,
                },
            }
            .with_context(|| format!("cannot restore {}", p.display()))?;
        }
        Ok(())
    }
}

/// Move the flake to the newest release (and, with `all`, every input), and
/// rebuild when that is cheap. The flake files are put back when the update
/// is blocked, fails, or is only checked.
fn update(cli: &Cli, all: bool, check: bool) -> Result<Outcome> {
    if !check {
        system::require_root()?;
    }
    let flake_nix = cli.flake.join("flake.nix");
    let saved = Snapshot::take(&[flake_nix.clone(), cli.flake.join("flake.lock")])?;
    let attempt = (|| -> Result<Outcome> {
        let text = fs::read_to_string(&flake_nix)
            .with_context(|| format!("cannot read {}", flake_nix.display()))?;
        let from = update::pinned(&text)?;
        let tags = system::capture(&step([
            "git",
            "ls-remote",
            "--tags",
            "--refs",
            &cli.releases_from,
        ]))?;
        let to = update::newest(&tags)
            .filter(|n| *n > from)
            .unwrap_or_else(|| from.clone());
        if to != from {
            fs::write(&flake_nix, update::set_pin(&text, &to)?)
                .with_context(|| format!("cannot write {}", flake_nix.display()))?;
        }
        let dir = cli.flake.to_string_lossy();
        let mut lock = vec!["nix", "flake", "update", "--flake", &dir];
        if !all {
            lock.push("vexos");
        }
        system::run(
            &lock.iter().map(|s| s.to_string()).collect::<Step>(),
            cli.json,
        )?;
        let dry = system::capture_stderr(&step([
            "nix",
            "build",
            "--dry-run",
            "--no-link",
            &toplevel_attr(cli),
        ]))?;
        let plan = update::plan(&dry);
        let mut fields = json!({
            "releaseFrom": from.tag(),
            "releaseTo": to.tag(),
            "localBuilds": plan.builds.len(),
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
        let mut done = rebuild(cli, false)?;
        if let (Some(o), Some(f)) = (done.fields.as_object_mut(), fields.as_object()) {
            o.extend(f.clone());
        }
        done.text = format!(
            "{from} -> {to}\n{}",
            done.text,
            from = from.tag(),
            to = to.tag()
        );
        Ok(done)
    })();
    // Only a finished, unblocked update keeps the new flake files.
    let keep = matches!(&attempt, Ok(o) if o.ok) && !check;
    if !keep {
        saved.restore()?;
    }
    attempt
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
