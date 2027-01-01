//! Disks given to a pool, named by their `/dev/disk/by-id` path.

use crate::system;
use anyhow::{bail, Result};

const BY_ID: &str = "/dev/disk/by-id/";

/// Refuse anything but one name under `/dev/disk/by-id`.
pub fn by_id(disk: &str) -> Result<()> {
    // One name in that directory: `..` would lead anywhere.
    let name = disk.strip_prefix(BY_ID).unwrap_or_default();
    if name.is_empty() || name == ".." || name.contains('/') {
        bail!("name a disk as {BY_ID}… (`vex disks` lists them)");
    }
    Ok(())
}

/// Refuse a disk that holds anything. zpool looks at the filesystems of a GPT
/// disk only, and would overwrite the partitions of an MBR one.
pub fn blank(disk: &str) -> Result<()> {
    by_id(disk)?;
    let found = system::capture(&system::step(["wipefs", "--noheadings", disk]))?;
    if !found.is_empty() {
        bail!("{disk} is not empty:\n{found}\n`vex disk-wipe {disk}` erases it");
    }
    Ok(())
}
