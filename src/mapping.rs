use serde::{Deserialize, Serialize};
use std::{collections::HashSet, fmt, net::Ipv4Addr, str::FromStr};

/// A fixed forward from a local port to `target_host:remote`, resolved and connected from the SSH host.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct Mapping {
    pub local: u16,
    /// Host the SSH server connects to; `None` means 127.0.0.1 on the SSH host itself.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_host: Option<String>,
    pub remote: u16,
}

impl Mapping {
    pub const DEFAULT_TARGET: &str = "127.0.0.1";

    pub fn target(&self) -> &str {
        self.target_host.as_deref().unwrap_or(Self::DEFAULT_TARGET)
    }
}

impl FromStr for Mapping {
    type Err = String;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        fn port(value: &str) -> Result<u16, String> {
            if value.is_empty() || !value.bytes().all(|c| c.is_ascii_digit()) {
                return Err("ports must be decimal integers in 1..=65535".into());
            }
            value
                .parse::<u16>()
                .ok()
                .filter(|p| *p != 0)
                .ok_or_else(|| "ports must be decimal integers in 1..=65535".into())
        }
        let parts = value.split(':').collect::<Vec<_>>();
        let (local, target_host, remote) = match parts.as_slice() {
            [port_only] => (*port_only, None, *port_only),
            [local, remote] => (*local, None, *remote),
            [local, host, remote] => {
                validate_target(host)?;
                (*local, Some((*host).to_string()), *remote)
            }
            _ => return Err("use PORT, LOCAL:REMOTE, or LOCAL:HOST:REMOTE".into()),
        };
        Ok(Self {
            local: port(local)?,
            target_host,
            remote: port(remote)?,
        })
    }
}

impl fmt::Display for Mapping {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match &self.target_host {
            Some(host) => write!(f, "{}:{host}:{}", self.local, self.remote),
            None => write!(f, "{}:{}", self.local, self.remote),
        }
    }
}

/// A forward target as the SSH server will resolve it: a hostname or IPv4 address. It is one element of `-L`, never a
/// separate argument, but is still restricted so it cannot carry ssh syntax such as `:`, `[`, or whitespace.
pub fn validate_target(host: &str) -> Result<(), String> {
    if host.is_empty()
        || host.len() > 253
        || host.starts_with(['-', '.'])
        || !host
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-._".contains(&c))
    {
        return Err(
            "target host must be a hostname or IPv4 address (letters, digits, '.', '-', '_'); IPv6 is not supported"
                .into(),
        );
    }
    Ok(())
}

pub fn validate_host(host: &str) -> Result<(), String> {
    if host.is_empty()
        || host.starts_with('-')
        || host.chars().any(|c| c.is_whitespace() || c.is_control())
        || !host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-._@".contains(c))
    {
        return Err("host must be an SSH alias, hostname, IPv4 address, or user@host; use an alias for IPv6".into());
    }
    if host.split('@').count() > 2 || host.starts_with('@') || host.ends_with('@') {
        return Err("invalid user@host destination".into());
    }
    Ok(())
}

pub fn local_ports<'a>(
    mappings: &'a [Mapping],
    socks: &'a [u16],
) -> impl Iterator<Item = u16> + 'a {
    mappings
        .iter()
        .map(|mapping| mapping.local)
        .chain(socks.iter().copied())
}

pub fn describe(
    mappings: &[Mapping],
    socks: &[u16],
    reverse_socks: &[u16],
    bind: Option<Ipv4Addr>,
) -> String {
    let forwards = mappings
        .iter()
        .map(ToString::to_string)
        .chain(socks.iter().map(|port| format!("socks:{port}")))
        .chain(
            reverse_socks
                .iter()
                .map(|port| format!("reverse-socks:{port}")),
        )
        .collect::<Vec<_>>()
        .join(",");
    match bind {
        Some(address) => format!("{forwards} (bind {address})"),
        None => forwards,
    }
}

pub fn validate_mappings(
    mappings: &[Mapping],
    socks: &[u16],
    reverse_socks: &[u16],
) -> Result<(), String> {
    let mut ports = HashSet::new();
    for mapping in mappings {
        if mapping.remote == 0 {
            return Err("remote target ports must be in 1..=65535".into());
        }
    }
    for port in local_ports(mappings, socks) {
        if port == 0 || !ports.insert(port) {
            return Err(format!("invalid or duplicate local port: {port}"));
        }
    }
    ports.clear();
    for port in reverse_socks {
        if *port == 0 || !ports.insert(*port) {
            return Err(format!("invalid or duplicate reverse SOCKS port: {port}"));
        }
    }
    if mappings.is_empty() && socks.is_empty() && reverse_socks.is_empty() {
        return Err("at least one port mapping, --socks, or --reverse-socks is required".into());
    }
    Ok(())
}

pub fn validate_jump(jump: &str) -> Result<(), String> {
    let (host, port) = jump
        .split_once(':')
        .map_or((jump, None), |(host, port)| (host, Some(port)));
    validate_host(host).map_err(
        |_| "jump host must be an SSH alias, hostname, IPv4 address, or user@host[:port]",
    )?;
    if host
        .rsplit('@')
        .next()
        .is_some_and(|name| name.starts_with('-'))
    {
        return Err("jump hostname cannot begin with '-'".into());
    }
    if let Some(port) = port
        && (port.is_empty()
            || !port.bytes().all(|byte| byte.is_ascii_digit())
            || port.parse::<u16>().ok().is_none_or(|port| port == 0))
    {
        return Err("jump port must be a decimal integer in 1..=65535".into());
    }
    Ok(())
}

pub fn validate_name(name: &str) -> Result<(), String> {
    if name.is_empty()
        || name.len() > 64
        || !name
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_".contains(&c))
    {
        return Err(
            "name must contain 1 to 64 ASCII letters, digits, hyphens, or underscores".into(),
        );
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ports_and_mappings() {
        assert_eq!(
            "3000".parse::<Mapping>().unwrap(),
            Mapping {
                local: 3000,
                target_host: None,
                remote: 3000
            }
        );
        assert_eq!(
            "8080:300".parse::<Mapping>().unwrap(),
            Mapping {
                local: 8080,
                target_host: None,
                remote: 300
            }
        );
        let remote_target = "15900:192.168.50.20:5900".parse::<Mapping>().unwrap();
        assert_eq!(
            remote_target,
            Mapping {
                local: 15900,
                target_host: Some("192.168.50.20".into()),
                remote: 5900
            }
        );
        assert_eq!(remote_target.target(), "192.168.50.20");
        assert_eq!(remote_target.to_string(), "15900:192.168.50.20:5900");
        assert_eq!(
            "8080:db.internal:80"
                .parse::<Mapping>()
                .unwrap()
                .to_string(),
            "8080:db.internal:80"
        );
        assert_eq!("3000".parse::<Mapping>().unwrap().target(), "127.0.0.1");
        assert!(
            format!("{}:{}", u16::MAX, u16::MAX)
                .parse::<Mapping>()
                .is_ok()
        );
        for invalid in [
            "0",
            "65536",
            "-1",
            "+1",
            "",
            ":80",
            "80:",
            "1.0",
            " 80",
            "1::3",
            "1:-oProxyCommand=x:3",
            "1:.host:3",
            "1:a b:3",
            "1:[::1]:3",
            "1:a:b:3",
            "1:host:0",
            "0:host:1",
            "1:host:",
            "1:a/b:3",
        ] {
            assert!(invalid.parse::<Mapping>().is_err(), "accepted {invalid:?}");
        }
        assert!(
            validate_mappings(
                &["3000".parse().unwrap(), "3000:80".parse().unwrap()],
                &[],
                &[]
            )
            .is_err()
        );
        assert!(
            validate_mappings(
                &["3000:80".parse().unwrap(), "3001:80".parse().unwrap()],
                &[],
                &[]
            )
            .is_ok()
        );
    }

    #[test]
    fn destination_and_name_boundaries() {
        for host in ["devbox", "user@example.com", "127.0.0.1", "my-host.example"] {
            assert!(validate_host(host).is_ok());
        }
        for host in [
            "",
            "-oProxyCommand=bad",
            "a b",
            "a\nb",
            "$(bad)",
            "a;bad",
            "@host",
            "a@",
            "a@b@c",
            "::1",
        ] {
            assert!(validate_host(host).is_err(), "accepted {host:?}");
        }
        assert!(validate_name("web-1_test").is_ok());
        for name in ["", "../web", "a b", "/tmp/test"] {
            assert!(validate_name(name).is_err());
        }
    }
}
