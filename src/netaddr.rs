//! Finds the addresses other devices can reach this machine on: the local
//! network plus overlay networks like Tailscale, ZeroTier and WireGuard.
//! Loopback and container bridges are left out.

use std::ffi::CStr;
use std::net::Ipv4Addr;

pub struct NetAddress {
    pub ip: Ipv4Addr,
    pub label: String,
    pub kind: String,
}

const IGNORED_PREFIXES: &[&str] = &[
    "lo", "docker", "br-", "veth", "virbr", "vnet", "podman", "cni", "flannel", "kube",
    "lxc", "lxd", "vmnet", "vboxnet", "waydroid",
];

fn classify(iface: &str, ip: Ipv4Addr) -> Option<(&'static str, &'static str)> {
    if ip.is_loopback() || ip.is_link_local() || ip.is_unspecified() {
        return None;
    }
    let o = ip.octets();
    let cgnat = o[0] == 100 && (64..128).contains(&o[1]);
    if iface.starts_with("tailscale") || (iface.starts_with("tun") && cgnat) {
        return Some(("Tailscale", "tailscale"));
    }
    if iface.starts_with("zt") {
        return Some(("ZeroTier", "zerotier"));
    }
    if iface.starts_with("nb-") || iface == "wt0" {
        return Some(("NetBird", "netbird"));
    }
    if iface.starts_with("nebula") {
        return Some(("Nebula", "nebula"));
    }
    if iface.starts_with("ham") {
        return Some(("Hamachi", "hamachi"));
    }
    if iface.starts_with("wg") || iface.starts_with("tun") || iface.starts_with("tap") {
        return Some(("VPN", "vpn"));
    }
    if IGNORED_PREFIXES.iter().any(|p| iface.starts_with(p)) {
        return None;
    }
    if ip.is_private() {
        return Some(("Local network", "lan"));
    }
    Some(("Public address", "public"))
}

/// Usable IPv4 addresses, local network first, then overlay networks.
pub fn usable_addresses() -> Vec<NetAddress> {
    let mut out: Vec<(u8, String, NetAddress)> = Vec::new();
    unsafe {
        let mut head: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut head) != 0 {
            return Vec::new();
        }
        let mut cur = head;
        while !cur.is_null() {
            let ifa = &*cur;
            cur = ifa.ifa_next;
            if ifa.ifa_addr.is_null()
                || (*ifa.ifa_addr).sa_family as i32 != libc::AF_INET
                || ifa.ifa_flags & libc::IFF_UP as u32 == 0
            {
                continue;
            }
            let name = CStr::from_ptr(ifa.ifa_name).to_string_lossy().to_string();
            let sin = &*(ifa.ifa_addr as *const libc::sockaddr_in);
            let ip = Ipv4Addr::from(u32::from_be(sin.sin_addr.s_addr));
            let Some((label, kind)) = classify(&name, ip) else {
                continue;
            };
            if out.iter().any(|(_, _, a)| a.ip == ip) {
                continue;
            }
            let rank = match kind {
                "lan" => 0,
                "public" => 2,
                _ => 1,
            };
            out.push((
                rank,
                name,
                NetAddress {
                    ip,
                    label: label.to_string(),
                    kind: kind.to_string(),
                },
            ));
        }
        libc::freeifaddrs(head);
    }
    out.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));

    // Disambiguate repeated labels, e.g. wired and wireless on the same machine.
    let mut seen = std::collections::HashMap::new();
    let total: std::collections::HashMap<String, usize> =
        out.iter().fold(Default::default(), |mut m, (_, _, a)| {
            *m.entry(a.label.clone()).or_insert(0) += 1;
            m
        });
    out.into_iter()
        .map(|(_, iface, mut a)| {
            if total[&a.label] > 1 {
                let n = seen.entry(a.label.clone()).or_insert(0);
                *n += 1;
                a.label = format!("{} ({})", a.label, iface);
            }
            a
        })
        .collect()
}

