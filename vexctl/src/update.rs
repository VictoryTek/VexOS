//! Moving a host to the newest release and deciding whether that is cheap
//! enough to build here (docs/adr/0016-vex-recipes.md): pure functions over
//! the text of GitHub's release list, `flake.nix` and `nix build --dry-run`.

use anyhow::{anyhow, bail, Context, Result};
use serde_json::Value;

/// The text before the release tag in the wrapper flake's `vexos` input.
pub const PIN_PREFIX: &str = "github:VictoryTek/VexOS/";

/// More compiled packages than this stop an update, whatever they are: small
/// packages whose cost adds up (ADR 0015 has no cache for in-house ones).
/// Derivations that only assemble the system are not counted (see `assembly`).
pub const MAX_LOCAL_BUILDS: usize = 50;

/// Packages whose build takes hours. The kernel (`linux-<version>`) is matched
/// separately: its module aggregates are cheap and must not match.
const HEAVY: &[&str] = &[
    "chromium",
    "electron",
    "firefox",
    "firefox-esr",
    "libreoffice",
    "libreoffice-fresh",
    "libreoffice-still",
    "llvm",
    "qtwebengine",
    "rustc",
    "thunderbird",
    "ungoogled-chromium",
    "webkitgtk",
];

/// Derivations a system build always has to run here, because they hold this
/// machine's own configuration (unit files, /etc, the system closure). They are
/// seconds each and no cache can have them.
const ASSEMBLY: &[&str] = &[
    "X-Restart-Triggers-",
    "activate",
    "boot.json",
    "etc",
    "nixos-",
    "system-",
    "unit-",
    "user-environment",
    "users-groups",
];

/// A release tag `vMAJOR.MINOR.PATCH`; compares by number, not by text.
#[derive(Debug, PartialEq, Eq, PartialOrd, Ord, Clone)]
pub struct Release([u64; 3]);

impl Release {
    pub fn parse(tag: &str) -> Option<Self> {
        let mut parts = tag.strip_prefix('v')?.split('.');
        let mut n = [0u64; 3];
        for slot in &mut n {
            let part = parts.next()?;
            if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            *slot = part.parse().ok()?;
        }
        parts.next().is_none().then_some(Self(n))
    }

    pub fn tag(&self) -> String {
        format!("v{}.{}.{}", self.0[0], self.0[1], self.0[2])
    }
}

/// The newest release a host may move to, from GitHub's "list releases" answer:
/// published (neither draft nor prerelease) and tagged `vN.N.N`. A tag with no
/// published release is not in the answer, so it is never picked. An answer
/// that is not such a list, or holds no eligible release, is an error.
pub fn newest(releases: &str) -> Result<Release> {
    let releases: Vec<Value> =
        serde_json::from_str(releases).context("the answer is not a list of releases")?;
    let mut newest = None;
    for r in &releases {
        let (Some(tag), Some(draft), Some(prerelease)) = (
            r["tag_name"].as_str(),
            r["draft"].as_bool(),
            r["prerelease"].as_bool(),
        ) else {
            bail!("the answer is not a list of releases");
        };
        if !draft && !prerelease {
            newest = newest.max(Release::parse(tag));
        }
    }
    newest.ok_or_else(|| anyhow!("there is no published release"))
}

/// The span of the one release tag the `vexos` input is pinned to.
fn pin_span(flake: &str, prefix: &str) -> Result<(usize, usize)> {
    // Comments may mention the repository; only the code pins it.
    let mut line_start = 0;
    let mut hits = vec![];
    for line in flake.split_inclusive('\n') {
        if let Some(i) = line.find(prefix).filter(|&i| !line[..i].contains('#')) {
            hits.push(line_start + i);
        }
        line_start += line.len();
    }
    let mut found = hits.into_iter();
    let at = found
        .next()
        .ok_or_else(|| anyhow!("flake.nix has no input pinned to {prefix}<release>"))?;
    if found.next().is_some() {
        bail!("flake.nix pins {prefix} more than once; cannot tell which to move");
    }
    let start = at + prefix.len();
    let len = flake[start..]
        .find(|c: char| !(c == 'v' || c == '.' || c.is_ascii_digit()))
        .unwrap_or(flake.len() - start);
    Ok((start, start + len))
}

/// The release `flake` is pinned to.
pub fn pinned(flake: &str, prefix: &str) -> Result<Release> {
    let (a, b) = pin_span(flake, prefix)?;
    Release::parse(&flake[a..b]).ok_or_else(|| {
        anyhow!(
            "flake.nix pins '{}', which is not a release tag vN.N.N",
            &flake[a..b]
        )
    })
}

/// `flake` with its pin moved to `to`; nothing else changes.
pub fn set_pin(flake: &str, prefix: &str, to: &Release) -> Result<String> {
    let (a, b) = pin_span(flake, prefix)?;
    Ok(format!("{}{}{}", &flake[..a], to.tag(), &flake[b..]))
}

/// What a dry-run build says has to be compiled here.
#[derive(Debug, PartialEq, Eq)]
pub struct Plan {
    /// Package names (no store hash, no `.drv`) of the derivations to build.
    pub builds: Vec<String>,
}

impl Plan {
    /// The derivations that are real compilation, not system assembly.
    pub fn compiled(&self) -> Vec<&String> {
        self.builds.iter().filter(|n| !assembly(n)).collect()
    }
}

fn assembly(name: &str) -> bool {
    ASSEMBLY.iter().any(|p| match p.strip_suffix('-') {
        Some(_) => name.starts_with(p),
        // A bare word is the name itself: `etc` and `etc-1`, not `etcd`.
        None => name == *p || name.strip_prefix(p).is_some_and(|r| r.starts_with('-')),
    })
}

/// Read the derivations under "will be built:" in the output of
/// `nix build --dry-run`. A section ends at the next unindented line.
pub fn plan(dry_run: &str) -> Result<Plan> {
    let mut builds = vec![];
    let mut in_builds = false;
    for line in dry_run.lines() {
        if !line.starts_with([' ', '\t']) {
            in_builds = line.contains("will be built:");
        } else if in_builds {
            if let Some(name) = store_name(line.trim()) {
                builds.push(name);
            }
        }
    }
    // Output that lists store paths but none of the headings above is not
    // understood; refusing beats letting a kernel build through.
    let known = dry_run.contains("will be built") || dry_run.contains("will be fetched");
    if !known && dry_run.contains("/nix/store/") {
        bail!(
            "cannot read the plan of `nix build --dry-run`:\n{}",
            dry_run.trim()
        );
    }
    Ok(Plan { builds })
}

/// `/nix/store/<hash>-<name>[.drv]` to `<name>`.
fn store_name(path: &str) -> Option<String> {
    let rest = path.strip_prefix("/nix/store/")?;
    let (_, name) = rest.split_once('-')?;
    Some(name.strip_suffix(".drv").unwrap_or(name).to_string())
}

/// The package name before its version: `firefox-unwrapped-130.0` is `firefox-unwrapped`.
fn base(name: &str) -> &str {
    let bytes = name.as_bytes();
    (1..bytes.len())
        .find(|&i| bytes[i - 1] == b'-' && bytes[i].is_ascii_digit())
        .map_or(name, |i| &name[..i - 1])
}

fn is_heavy(name: &str) -> bool {
    if let Some(v) = name.strip_prefix("linux-") {
        let v = v.split_once("-rc").map_or(v, |(v, _)| v);
        if v.starts_with(|c: char| c.is_ascii_digit())
            && v.bytes().all(|b| b.is_ascii_digit() || b == b'.')
        {
            return true;
        }
    }
    let b = base(name);
    HEAVY
        .iter()
        .any(|h| b == *h || b.strip_suffix("-unwrapped") == Some(*h))
}

/// Why an update must wait, or None when it may go ahead.
pub fn block_reason(plan: &Plan) -> Option<(String, Vec<String>)> {
    let heavy: Vec<String> = plan
        .builds
        .iter()
        .filter(|n| is_heavy(n))
        .cloned()
        .collect();
    if !heavy.is_empty() {
        let reason = format!(
            "{} would be compiled here and takes hours; try again once the cache has it",
            heavy.join(", ")
        );
        return Some((reason, heavy));
    }
    let compiled = plan.compiled().len();
    if compiled > MAX_LOCAL_BUILDS {
        let reason = format!(
            "{compiled} packages would be compiled here (limit {MAX_LOCAL_BUILDS}); try again once the cache has them"
        );
        return Some((reason, vec![]));
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const FLAKE: &str =
        "{\n  inputs.vexos.url = \"github:VictoryTek/VexOS/v0.1.0\";\n  # keep\n}\n";

    #[test]
    fn releases_compare_by_number() {
        assert!(Release::parse("v0.10.0") > Release::parse("v0.9.0"));
        assert_eq!(Release::parse("v1.2.3").unwrap().tag(), "v1.2.3");
        for bad in [
            "1.2.3",
            "v1.2",
            "v1.2.3.4",
            "v1.2.3-rc1",
            "v1.x.3",
            "vv1.2.3",
            "v1..3",
        ] {
            assert_eq!(Release::parse(bad), None, "{bad}");
        }
    }

    fn list(releases: &[(&str, bool, bool)]) -> String {
        let all: Vec<_> = releases
            .iter()
            .map(|(tag, draft, pre)| json!({ "tag_name": tag, "draft": draft, "prerelease": pre }))
            .collect();
        json!(all).to_string()
    }

    #[test]
    fn newest_is_the_highest_published_stable_release() {
        let out = list(&[
            ("v0.9.0", false, false),
            ("v0.10.0", false, false),
            ("v0.12.0", true, false),
            ("v0.11.0", false, true),
            ("v1.0.0-rc1", false, false),
            ("nightly", false, false),
        ]);
        assert_eq!(newest(&out).unwrap().tag(), "v0.10.0");
    }

    #[test]
    fn no_eligible_release_or_an_unreadable_list_is_an_error() {
        for bad in [
            "",
            "[]",
            r#"{"message":"Not Found"}"#,
            r#"[{"tag_name":"v1.0.0"}]"#,
            &list(&[("v1.0.0", true, false)]),
        ] {
            assert!(newest(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn the_pin_is_read_and_moved_alone() {
        assert_eq!(pinned(FLAKE, PIN_PREFIX).unwrap().tag(), "v0.1.0");
        let to = Release::parse("v0.12.3").unwrap();
        let moved = set_pin(FLAKE, PIN_PREFIX, &to).unwrap();
        assert_eq!(moved, FLAKE.replace("v0.1.0", "v0.12.3"));
        assert_eq!(pinned(&moved, PIN_PREFIX).unwrap(), to);
    }

    #[test]
    fn a_missing_or_doubled_pin_is_an_error() {
        assert!(pinned("{ }", PIN_PREFIX).is_err());
        let twice = format!("{FLAKE}{FLAKE}");
        assert!(pinned(&twice, PIN_PREFIX).is_err());
        assert!(set_pin(&twice, PIN_PREFIX, &Release::parse("v1.0.0").unwrap()).is_err());
        assert!(pinned("url = \"github:VictoryTek/VexOS/main\";", PIN_PREFIX).is_err());
    }

    const DRY: &str = "\
these 2 derivations will be built:
  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-vexctl-0.2.0.drv
  /nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-linux-6.14.2-modules.drv
these 3 paths will be fetched (10.0 MiB download, 50.0 MiB unpacked):
  /nix/store/cccccccccccccccccccccccccccccccc-firefox-130.0
";

    #[test]
    fn the_plan_lists_builds_not_fetches() {
        assert_eq!(
            plan(DRY).unwrap().builds,
            vec!["vexctl-0.2.0", "linux-6.14.2-modules"]
        );
        let one = "this derivation will be built:\n  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-hello-2.12.drv\n";
        assert_eq!(plan(one).unwrap().builds, vec!["hello-2.12"]);
        assert!(plan("").unwrap().builds.is_empty());
    }

    #[test]
    fn cheap_builds_go_ahead_and_the_kernel_blocks() {
        assert_eq!(block_reason(&plan(DRY).unwrap()), None);
        for name in [
            "linux-6.14.2",
            "linux-6.15-rc3",
            "firefox-unwrapped-130.0",
            "chromium-130.0.1",
            "rustc-1.85.0",
            "llvm-19.1.0",
        ] {
            assert!(is_heavy(name), "{name}");
        }
        for name in [
            "linux-6.14.2-modules",
            "linux-firmware-2025",
            "vexctl-0.2.0",
            "libreoffice-icons-1",
        ] {
            assert!(!is_heavy(name), "{name}");
        }
        let dry = "this derivation will be built:\n  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-linux-6.14.2.drv\n";
        let (reason, heavy) = block_reason(&plan(dry).unwrap()).unwrap();
        assert_eq!(heavy, vec!["linux-6.14.2"]);
        assert!(reason.contains("linux-6.14.2"));
    }

    #[test]
    fn many_small_builds_block_too() {
        let many = Plan {
            builds: (0..=MAX_LOCAL_BUILDS)
                .map(|i| format!("pkg{i}-1.0"))
                .collect(),
        };
        let (reason, heavy) = block_reason(&many).unwrap();
        assert!(heavy.is_empty());
        assert!(reason.contains("limit"));
        let few = Plan {
            builds: many.builds[..MAX_LOCAL_BUILDS].to_vec(),
        };
        assert_eq!(block_reason(&few), None);
    }

    #[test]
    fn system_assembly_is_not_counted_as_compilation() {
        let mut builds: Vec<String> = (0..120).map(|i| format!("unit-svc{i}.service-1")).collect();
        builds.extend(
            [
                "etc-1",
                "system-path",
                "system-units",
                "X-Restart-Triggers-sshd",
            ]
            .map(String::from),
        );
        let many_units = Plan { builds };
        assert!(many_units.compiled().is_empty());
        assert_eq!(block_reason(&many_units), None);
        // A package that merely starts like an assembly word is a package.
        assert_eq!(
            Plan {
                builds: vec!["etcd-3.5".into()]
            }
            .compiled()
            .len(),
            1
        );
    }

    #[test]
    fn heavy_variants_block() {
        for name in [
            "libreoffice-fresh-24.8.1",
            "firefox-esr-128.3",
            "thunderbird-128.3",
            "ungoogled-chromium-130",
            "chromium-unwrapped-130",
        ] {
            assert!(is_heavy(name), "{name}");
        }
    }

    #[test]
    fn an_unreadable_plan_is_an_error_not_a_pass() {
        let reworded = "these derivations will be compiled:\n  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-linux-6.14.2.drv\n";
        assert!(plan(reworded).is_err());
        assert!(plan("").is_ok());
        assert!(plan("these 3 paths will be fetched (1 MiB download):\n  /nix/store/cccccccccccccccccccccccccccccccc-x-1\n").is_ok());
    }

    #[test]
    fn a_comment_that_mentions_the_repository_is_not_a_pin() {
        let flake = format!("# was github:VictoryTek/VexOS/v0.0.9\n{FLAKE}");
        assert_eq!(pinned(&flake, PIN_PREFIX).unwrap().tag(), "v0.1.0");
        let moved = set_pin(&flake, PIN_PREFIX, &Release::parse("v0.2.0").unwrap()).unwrap();
        assert!(moved.starts_with("# was github:VictoryTek/VexOS/v0.0.9\n"));
        assert_eq!(pinned(&moved, PIN_PREFIX).unwrap().tag(), "v0.2.0");
    }
}
