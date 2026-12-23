//! Network settings in the state file: the static wired address and the remote
//! storage mounts (docs/adr/0022-network-settings.md). These functions edit the
//! parsed state; the schema check before every write catches malformed values.

use anyhow::{bail, Result};
use serde_json::{json, Map, Value};

/// A share to mount, as `vexctl remote-storage attach` receives it.
pub struct Share {
    pub kind: String,
    pub server: String,
    pub export: String,
    pub mount_point: String,
    pub credentials_file: Option<String>,
    pub uid: Option<u64>,
    pub gid: Option<u64>,
}

/// Set `network.staticWired`. Returns whether the state changed.
pub fn set_static_ip(
    state: &mut Value,
    address: &str,
    gateway: &str,
    dns: &[String],
) -> Result<bool> {
    let mut wired = Map::new();
    wired.insert("address".into(), json!(address));
    wired.insert("gateway".into(), json!(gateway));
    if !dns.is_empty() {
        wired.insert("dns".into(), json!(dns));
    }
    let new = Value::Object(wired);
    let changed = state["network"]["staticWired"] != new;
    crate::path::set(state, "network.staticWired", new)?;
    Ok(changed)
}

/// Remove `network.staticWired`, so DHCP applies again. Returns whether it was set.
pub fn remove_static_ip(state: &mut Value) -> Result<bool> {
    crate::path::unset(state, "network.staticWired")
}

/// The configured shares, in file order.
pub fn shares(state: &Value) -> &[Value] {
    state["storage"]["remote"]
        .as_array()
        .map_or(&[], Vec::as_slice)
}

/// Add a share, or replace the one on the same mount point. Returns whether
/// the state changed. Refuses what the module's assertions would refuse at
/// build time, so the file never holds a state that cannot build.
pub fn attach(state: &mut Value, share: &Share) -> Result<bool> {
    if share.kind == "cifs" && share.credentials_file.is_none() {
        bail!("a cifs share needs --credentials-file: a file on this machine with username= and password= lines");
    }
    if let Some(f) = &share.credentials_file {
        if f.starts_with("/etc/nixos/") {
            bail!("{f} is inside /etc/nixos, which a flake build can copy into the world-readable Nix store; keep the credentials elsewhere, for example /var/lib/vexos/");
        }
    }
    if share.kind == "nfs" && !share.export.starts_with('/') {
        bail!("an NFS export is an absolute path such as /tank/media");
    }
    if share.kind == "cifs" && share.export.contains('/') {
        bail!("a CIFS share is a name such as media, without slashes");
    }
    if share.kind == "nfs" && (share.credentials_file.is_some() || share.uid.is_some()) {
        bail!("--credentials-file and --uid apply to cifs only; an NFS server decides ownership");
    }
    let mut entry = Map::new();
    entry.insert("type".into(), json!(share.kind));
    entry.insert("server".into(), json!(share.server));
    entry.insert("export".into(), json!(share.export));
    entry.insert("mountPoint".into(), json!(share.mount_point));
    if let Some(f) = &share.credentials_file {
        entry.insert("credentialsFile".into(), json!(f));
    }
    if let Some(u) = share.uid {
        entry.insert("uid".into(), json!(u));
    }
    if let Some(g) = share.gid {
        entry.insert("gid".into(), json!(g));
    }
    let entry = Value::Object(entry);

    let mut list: Vec<Value> = shares(state).to_vec();
    if let Some(gid) = share.gid {
        let other = list.iter().find(|s| {
            s["mountPoint"] != json!(share.mount_point)
                && s["gid"].as_u64().is_some_and(|g| g != gid)
        });
        if let Some(other) = other {
            bail!(
                "gid {gid} differs from {} on {}; every share uses one local media group",
                other["gid"],
                other["mountPoint"]
            );
        }
    }
    let changed = match list
        .iter_mut()
        .find(|s| s["mountPoint"] == json!(share.mount_point))
    {
        Some(existing) if *existing == entry => false,
        Some(existing) => {
            *existing = entry;
            true
        }
        None => {
            list.push(entry);
            true
        }
    };
    crate::path::set(state, "storage.remote", Value::Array(list))?;
    Ok(changed)
}

/// Remove the share on `mount_point`; the list goes when it is empty. Returns
/// false when no share used that mount point.
pub fn detach(state: &mut Value, mount_point: &str) -> Result<bool> {
    let mut list: Vec<Value> = shares(state).to_vec();
    let before = list.len();
    list.retain(|s| s["mountPoint"] != json!(mount_point));
    if list.len() == before {
        return Ok(false);
    }
    if list.is_empty() {
        crate::path::unset(state, "storage.remote")?;
    } else {
        crate::path::set(state, "storage.remote", Value::Array(list))?;
    }
    Ok(true)
}

/// One line per share for people.
pub fn describe(share: &Value) -> String {
    let device = if share["type"] == "nfs" {
        format!(
            "{}:{}",
            share["server"].as_str().unwrap_or(""),
            share["export"].as_str().unwrap_or("")
        )
    } else {
        format!(
            "//{}/{}",
            share["server"].as_str().unwrap_or(""),
            share["export"].as_str().unwrap_or("")
        )
    };
    format!(
        "{} {} {}",
        share["mountPoint"].as_str().unwrap_or(""),
        share["type"].as_str().unwrap_or(""),
        device
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn nfs(mount: &str) -> Share {
        Share {
            kind: "nfs".into(),
            server: "10.0.0.2".into(),
            export: "/tank".into(),
            mount_point: mount.into(),
            credentials_file: None,
            uid: None,
            gid: None,
        }
    }

    #[test]
    fn static_ip_is_set_replaced_and_removed() {
        let mut s = json!({});
        assert!(set_static_ip(&mut s, "10.0.0.5/24", "10.0.0.1", &[]).unwrap());
        assert_eq!(
            s["network"]["staticWired"],
            json!({"address": "10.0.0.5/24", "gateway": "10.0.0.1"})
        );
        assert!(!set_static_ip(&mut s, "10.0.0.5/24", "10.0.0.1", &[]).unwrap());
        let dns = vec!["9.9.9.9".to_string()];
        assert!(set_static_ip(&mut s, "10.0.0.5/24", "10.0.0.1", &dns).unwrap());
        assert_eq!(s["network"]["staticWired"]["dns"], json!(["9.9.9.9"]));
        assert!(remove_static_ip(&mut s).unwrap());
        assert_eq!(s, json!({}));
        assert!(!remove_static_ip(&mut s).unwrap());
    }

    #[test]
    fn attach_adds_replaces_and_detach_empties_the_list() {
        let mut s = json!({});
        assert!(attach(&mut s, &nfs("/mnt/a")).unwrap());
        assert!(!attach(&mut s, &nfs("/mnt/a")).unwrap());
        let mut moved = nfs("/mnt/a");
        moved.server = "10.0.0.3".into();
        assert!(attach(&mut s, &moved).unwrap());
        assert_eq!(shares(&s).len(), 1);
        assert!(attach(&mut s, &nfs("/mnt/b")).unwrap());
        assert_eq!(shares(&s).len(), 2);
        assert!(detach(&mut s, "/mnt/a").unwrap());
        assert!(!detach(&mut s, "/mnt/a").unwrap());
        assert!(detach(&mut s, "/mnt/b").unwrap());
        assert_eq!(s, json!({}));
    }

    #[test]
    fn cifs_needs_credentials_and_nfs_refuses_them() {
        let mut s = json!({});
        let mut cifs = nfs("/mnt/c");
        cifs.kind = "cifs".into();
        cifs.export = "media".into();
        assert!(attach(&mut s, &cifs).is_err());
        cifs.credentials_file = Some("/var/lib/vexos/nas-credentials".into());
        assert!(attach(&mut s, &cifs).unwrap());
        let mut n = nfs("/mnt/n");
        n.credentials_file = Some("/x".into());
        assert!(attach(&mut s, &n).is_err());
    }

    #[test]
    fn credentials_stay_out_of_etc_nixos_and_exports_match_the_protocol() {
        let mut s = json!({});
        let mut c = nfs("/mnt/c");
        c.kind = "cifs".into();
        c.export = "media".into();
        c.credentials_file = Some("/etc/nixos/nas-credentials".into());
        assert!(attach(&mut s, &c).is_err());
        c.credentials_file = Some("/var/lib/vexos/nas-credentials".into());
        assert!(attach(&mut s, &c).unwrap());
        c.export = "a/b".into();
        assert!(attach(&mut s, &c).is_err());
        let mut n = nfs("/mnt/n");
        n.export = "tank".into();
        assert!(attach(&mut s, &n).is_err());
    }

    #[test]
    fn every_share_uses_one_gid() {
        let mut s = json!({});
        let mut a = nfs("/mnt/a");
        a.gid = Some(3000);
        attach(&mut s, &a).unwrap();
        let mut b = nfs("/mnt/b");
        b.gid = Some(3001);
        let e = attach(&mut s, &b).unwrap_err().to_string();
        assert!(e.contains("one local media group"), "{e}");
        // Re-attaching the same mount point with a new gid is a change of that share.
        a.gid = Some(3001);
        assert!(attach(&mut s, &a).unwrap());
    }
}
