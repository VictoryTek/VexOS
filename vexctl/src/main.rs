//! vexctl: the only tool that writes the host state file.

mod migrate;
mod path;
mod state;

use anyhow::{bail, Result};
use clap::{Parser, Subcommand};
use serde_json::{json, Value};
use std::{path::PathBuf, process::ExitCode};

#[derive(Parser)]
#[command(version, about = "Typed CLI for the VexOS host state file")]
struct Cli {
    /// State file to read and write.
    #[arg(long, global = true, default_value = "/etc/nixos/vexos.json")]
    file: PathBuf,

    /// Print one JSON object instead of text.
    #[arg(long, global = true)]
    json: bool,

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
    Set { key: String, value: String },
    /// Remove a setting, so its default applies again.
    Unset { key: String },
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
        Command::Set { key, value } => {
            refuse_immutable(key)?;
            let mut doc = state::load(&cli.file)?;
            let new = serde_json::from_str(value).unwrap_or_else(|_| Value::String(value.clone()));
            let changed = path::get(&doc, key)? != Some(&new);
            path::set(&mut doc, key, new)?;
            if changed {
                state::write_checked(&cli.file, &doc)?;
            }
            Ok(Outcome::ok(
                format!("{key} set"),
                json!({ "changed": changed }),
            ))
        }
        Command::Unset { key } => {
            refuse_immutable(key)?;
            let mut doc = state::load(&cli.file)?;
            let changed = path::unset(&mut doc, key)?;
            if changed {
                state::write_checked(&cli.file, &doc)?;
            }
            Ok(Outcome::ok(
                if changed {
                    format!("{key} removed")
                } else {
                    format!("{key} was not set")
                },
                json!({ "changed": changed }),
            ))
        }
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
