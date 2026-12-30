//! The files an update changes, prepared in a scratch copy of the machine's
//! flake and put in place together (docs/releasing.md, "A failed update").

use anyhow::{anyhow, bail, Context, Result};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
};

/// What an update may change. They only work as a set: the wrapper pins the
/// release, the lock holds its inputs, and the release reads one state version.
const FILES: [&str; 3] = ["flake.nix", "flake.lock", "vexos.json"];

/// Under the flake directory: the files as they were before the last update
/// that changed them.
pub const SAVED: &str = ".before-update";

type Contents = [Option<Vec<u8>>; 3];

/// A private copy of the machine's flake directory, removed when dropped.
/// An update works here, so an interrupted or refused one never touches the
/// live files, and a plain user can `--check`.
pub struct Scratch {
    dir: PathBuf,
    live: PathBuf,
    /// The live files when the copy was made.
    before: Contents,
}

impl Scratch {
    /// Copies the regular files at the top of `live`: the flake, its lock,
    /// the state file, hardware configuration and the like.
    pub fn copy_of(live: &Path) -> Result<Self> {
        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
        let before = contents(live)?;
        let dir = tempfile_dir();
        let _ = fs::remove_dir_all(&dir);
        fs::DirBuilder::new()
            .mode(0o700)
            .create(&dir)
            .with_context(|| format!("cannot create {}", dir.display()))?;
        let scratch = Scratch {
            dir,
            live: live.to_path_buf(),
            before,
        };
        for entry in
            fs::read_dir(live).with_context(|| format!("cannot read {}", live.display()))?
        {
            let entry = entry?;
            let name = entry.file_name();
            if name.to_string_lossy().starts_with('.') || !fs::metadata(entry.path())?.is_file() {
                continue;
            }
            let to = scratch.dir.join(&name);
            fs::copy(entry.path(), &to)
                .with_context(|| format!("cannot copy {}", entry.path().display()))?;
            fs::set_permissions(&to, fs::Permissions::from_mode(0o600))?;
        }
        Ok(scratch)
    }

    pub fn path(&self) -> &Path {
        &self.dir
    }

    /// Put the changed files in place and run `rebuild`. They go back when
    /// they cannot all be written, or when the rebuild fails while
    /// `generation` still reads what it did: once the system profile has
    /// moved, the machine is on the new release and the files must say so.
    pub fn apply<T>(
        &self,
        generation: impl Fn() -> Option<u64>,
        rebuild: impl FnOnce() -> Result<T>,
    ) -> Result<T> {
        let new = contents(&self.dir)?;
        let changed: Vec<usize> = (0..FILES.len())
            .filter(|&i| new[i].is_some() && new[i] != self.before[i])
            .collect();
        if changed.is_empty() {
            return rebuild();
        }
        if contents(&self.live)? != self.before {
            bail!(
                "{} changed while the update ran; nothing written, run it again",
                self.live.display()
            );
        }
        self.save()?;
        let start = generation();
        let done = changed
            .iter()
            .try_for_each(|&i| replace(&self.live.join(FILES[i]), new[i].as_deref()))
            .and_then(|()| rebuild());
        done.map_err(|e| {
            if generation() != start {
                return e;
            }
            let restored: Vec<String> = changed
                .iter()
                .filter_map(|&i| {
                    replace(&self.live.join(FILES[i]), self.before[i].as_deref()).err()
                })
                .map(|r| format!("{r:#}"))
                .collect();
            if restored.is_empty() {
                e
            } else {
                anyhow!(
                    "{e:#}; and restoring the previous files failed ({}); copy them back from {}",
                    restored.join("; "),
                    self.live.join(SAVED).display()
                )
            }
        })
    }

    /// Keep the previous files, for a machine that stops half way or is
    /// rolled back.
    fn save(&self) -> Result<()> {
        let saved = self.live.join(SAVED);
        fs::create_dir_all(&saved).with_context(|| format!("cannot create {}", saved.display()))?;
        for (name, content) in FILES.iter().zip(&self.before) {
            replace(&saved.join(name), content.as_deref())?;
        }
        Ok(())
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

fn tempfile_dir() -> PathBuf {
    use std::sync::atomic::{AtomicU32, Ordering};
    static NEXT: AtomicU32 = AtomicU32::new(0);
    std::env::temp_dir().join(format!(
        "vexctl-update-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ))
}

fn contents(dir: &Path) -> Result<Contents> {
    let read = |name: &str| {
        let p = dir.join(name);
        match fs::read(&p) {
            Ok(c) => Ok(Some(c)),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e).with_context(|| format!("cannot read {}", p.display())),
        }
    };
    Ok([read(FILES[0])?, read(FILES[1])?, read(FILES[2])?])
}

/// Make `path` hold `content`, or not exist, by an atomic rename. An existing
/// file keeps its mode, and a symlink keeps pointing at the file.
fn replace(path: &Path, content: Option<&[u8]>) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let path = &fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let Some(content) = content else {
        return match fs::remove_file(path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                Err(e).with_context(|| format!("cannot remove {}", path.display()))
            }
            _ => Ok(()),
        };
    };
    let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
        bail!("{} is not a file", path.display());
    };
    let tmp = dir.join(format!(".{}.vexctl", name.to_string_lossy()));
    (|| -> std::io::Result<()> {
        let mut f = fs::File::create(&tmp)?;
        f.set_permissions(
            fs::metadata(path)
                .map(|m| m.permissions())
                .unwrap_or_else(|_| fs::Permissions::from_mode(0o644)),
        )?;
        f.write_all(content)?;
        f.sync_all()?;
        fs::rename(&tmp, path)?;
        fs::File::open(dir)?.sync_all()
    })()
    .inspect_err(|_| {
        let _ = fs::remove_file(&tmp);
    })
    .with_context(|| format!("cannot write {}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    const OLD: [&str; 3] = ["old flake", "old lock", "old state"];
    const NEW: [&str; 3] = ["new flake", "new lock", "new state"];

    fn write_all(dir: &Path, contents: [&str; 3]) {
        for (name, c) in FILES.iter().zip(contents) {
            fs::write(dir.join(name), c).unwrap();
        }
    }

    fn read_all(dir: &Path) -> Vec<String> {
        FILES
            .iter()
            .map(|n| fs::read_to_string(dir.join(n)).unwrap())
            .collect()
    }

    /// A machine on the old files and a scratch copy holding the new ones.
    fn prepared() -> (tempfile::TempDir, Scratch) {
        let live = tempfile::tempdir().unwrap();
        write_all(live.path(), OLD);
        let scratch = Scratch::copy_of(live.path()).unwrap();
        write_all(scratch.path(), NEW);
        (live, scratch)
    }

    #[test]
    fn a_successful_update_moves_all_three_and_keeps_the_old_ones() {
        let (live, scratch) = prepared();
        scratch
            .apply(
                || Some(1),
                || {
                    assert_eq!(read_all(live.path()), NEW, "rebuild sees the new set");
                    Ok(())
                },
            )
            .unwrap();
        assert_eq!(read_all(live.path()), NEW);
        assert_eq!(read_all(&live.path().join(SAVED)), OLD);
    }

    #[test]
    fn a_failure_before_the_profile_moves_restores_all_three() {
        let (live, scratch) = prepared();
        let e = scratch
            .apply(|| Some(1), || Err::<(), _>(anyhow!("build failed")))
            .unwrap_err();
        assert_eq!(e.to_string(), "build failed");
        assert_eq!(read_all(live.path()), OLD);
    }

    #[test]
    fn a_failure_after_the_profile_moved_keeps_the_new_files() {
        let (live, scratch) = prepared();
        let generation = Cell::new(1);
        scratch
            .apply(
                || Some(generation.get()),
                || {
                    generation.set(2);
                    Err::<(), _>(anyhow!("activation failed"))
                },
            )
            .unwrap_err();
        assert_eq!(read_all(live.path()), NEW);
        assert_eq!(read_all(&live.path().join(SAVED)), OLD);
    }

    #[test]
    fn a_partial_installation_is_undone() {
        let (live, scratch) = prepared();
        // The lock cannot be written: its temporary name is taken by a directory.
        fs::create_dir(live.path().join(".flake.lock.vexctl")).unwrap();
        let e = scratch
            .apply(
                || Some(1),
                || -> Result<()> { panic!("must not rebuild on half a set") },
            )
            .unwrap_err();
        assert!(format!("{e:#}").contains("flake.lock"), "{e:#}");
        assert_eq!(read_all(live.path()), OLD);
    }

    #[test]
    fn a_state_changed_meanwhile_is_not_overwritten() {
        let (live, scratch) = prepared();
        fs::write(live.path().join("vexos.json"), "edited").unwrap();
        let e = scratch
            .apply(|| Some(1), || -> Result<()> { panic!("must not rebuild") })
            .unwrap_err();
        assert!(e.to_string().contains("changed while"), "{e}");
        assert_eq!(read_all(live.path()), ["old flake", "old lock", "edited"]);
    }

    #[test]
    fn nothing_to_change_just_rebuilds() {
        let live = tempfile::tempdir().unwrap();
        write_all(live.path(), OLD);
        let scratch = Scratch::copy_of(live.path()).unwrap();
        scratch.apply(|| Some(1), || Ok(())).unwrap();
        assert!(!live.path().join(SAVED).exists());
    }
}
