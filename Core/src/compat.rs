use std::net::Ipv4Addr;

use easytier::{
    common::config::{process_secure_mode_cfg, ConfigLoader, NetworkIdentity, TomlConfigLoader},
    proto::common::SecureModeConfig,
};
use toml::{Table, Value};

#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct PostParseFixups {
    pub foreign_relay_bps_limit: Option<u64>,
    pub instance_recv_bps_limit: Option<u64>,
    pub is_credential_mode: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct AdaptedToml {
    pub toml: String,
    pub warnings: Vec<String>,
    pub fixups: PostParseFixups,
}

const BOOL_FLAGS: &[&str] = &[
    "enable_encryption",
    "enable_ipv6",
    "latency_first",
    "enable_exit_node",
    "no_tun",
    "use_smoltcp",
    "disable_p2p",
    "relay_all_peer_rpc",
    "disable_udp_hole_punching",
    "multi_thread",
    "bind_device",
    "enable_kcp_proxy",
    "disable_kcp_input",
    "disable_relay_kcp",
    "proxy_forward_by_system",
    "accept_dns",
    "private_mode",
    "enable_quic_proxy",
    "disable_quic_input",
    "disable_relay_quic",
    "enable_relay_foreign_network_kcp",
    "enable_relay_foreign_network_quic",
    "disable_sym_hole_punching",
    "p2p_only",
    "disable_tcp_hole_punching",
    "lazy_p2p",
    "need_p2p",
    "disable_upnp",
    "disable_relay_data",
    "enable_udp_broadcast_relay",
];

const STRING_FLAGS: &[&str] = &[
    "default_protocol",
    "dev_name",
    "relay_network_whitelist",
    "tld_dns_zone",
];

const U32_FLAGS: &[&str] = &["mtu", "quic_listen_port", "multi_thread_count"];

const REMOVED_BOOL_FLAGS: &[&str] = &[
    "prefer_peer_relay",
    "enable_udp_fec",
    "enable_udp_fec_kcp",
    "enable_udp_fec_quic",
];

/// Adapt an EasyTier 2.7.1 TOML configuration into a 2.6.4-compatible TOML
/// document plus post-parse fixups for fields 2.6.4's TOML parser cannot represent.
pub(crate) fn adapt_v271_toml_for_v264(raw: &str) -> Result<AdaptedToml, String> {
    let mut root: Table =
        toml::from_str(raw).map_err(|error| format!("failed to parse TOML config: {error}"))?;
    let mut warnings = Vec::new();
    let mut fixups = PostParseFixups::default();

    // Capture credential mode from raw TOML before 2.6.4 loader normalizes missing secrets.
    fixups.is_credential_mode = detect_credential_mode(&root);

    adapt_dhcp(&mut root, &mut warnings)?;
    adapt_dhcpv6(&mut root, &mut warnings);
    adapt_dns(&mut root, &mut warnings)?;
    adapt_vpn_portal(&mut root, &mut warnings)?;
    adapt_acl(&mut root)?;
    adapt_port_forwards(&mut root);
    adapt_source(&mut root);
    strip_v271_top_level_fields(&mut root, &mut warnings);
    adapt_flags(&mut root, &mut fixups, &mut warnings)?;

    let toml = toml::to_string(&root)
        .map_err(|error| format!("failed to serialize adapted TOML config: {error}"))?;

    Ok(AdaptedToml {
        toml,
        warnings,
        fixups,
    })
}

/// Load a 2.7.1 TOML configuration into EasyTier 2.6.4's `TomlConfigLoader`.
pub(crate) fn load_v264_compat_config(raw: &str) -> Result<TomlConfigLoader, String> {
    let adapted = adapt_v271_toml_for_v264(raw)?;
    for warning in &adapted.warnings {
        tracing::warn!(target: "easytier_ios::compat", "{warning}");
    }

    let loader = TomlConfigLoader::new_from_str(&adapted.toml).map_err(|e| e.to_string())?;

    if adapted.fixups.foreign_relay_bps_limit.is_some()
        || adapted.fixups.instance_recv_bps_limit.is_some()
    {
        let mut flags = loader.get_flags();
        if let Some(limit) = adapted.fixups.foreign_relay_bps_limit {
            flags.foreign_relay_bps_limit = limit;
        }
        if let Some(limit) = adapted.fixups.instance_recv_bps_limit {
            flags.instance_recv_bps_limit = limit;
        }
        loader.set_flags(flags);
    }

    if let Some(secure_mode) = loader.get_secure_mode() {
        let normalized = normalize_secure_mode_v264(secure_mode)?;
        loader.set_secure_mode(Some(normalized));
    }

    if adapted.fixups.is_credential_mode {
        let network_name = loader.get_network_identity().network_name;
        loader.set_network_identity(NetworkIdentity::new_credential(network_name));
    }

    Ok(loader)
}

fn normalize_secure_mode_v264(user_cfg: SecureModeConfig) -> Result<SecureModeConfig, String> {
    if !user_cfg.enabled {
        return Ok(user_cfg);
    }
    if user_cfg.local_private_key.is_none() && user_cfg.local_public_key.is_some() {
        return Err(
            "secure_mode.local_public_key requires secure_mode.local_private_key".to_string(),
        );
    }
    // 2.6.4 process_secure_mode_cfg shadows the derived public key when local_public_key is set
    // and includes invalid key text in decode errors; derive with None and verify explicitly.
    let derived = process_secure_mode_cfg(SecureModeConfig {
        enabled: true,
        local_private_key: user_cfg.local_private_key.clone(),
        local_public_key: None,
    })
    .map_err(|_| {
        "invalid secure_mode.local_private_key: expected valid base64-encoded 32-byte X25519 private key".to_string()
    })?;
    if let Some(supplied_pub) = user_cfg.local_public_key.as_deref() {
        if supplied_pub != derived.local_public_key.as_deref().unwrap_or_default() {
            return Err(
                "secure_mode.local_public_key does not match secure_mode.local_private_key"
                    .to_string(),
            );
        }
    }
    Ok(derived)
}

fn detect_credential_mode(root: &Table) -> bool {
    let Some(identity) = root.get("network_identity").and_then(Value::as_table) else {
        return false;
    };
    let secret_missing_or_empty = match identity.get("network_secret") {
        None => true,
        Some(Value::String(s)) => s.is_empty(),
        Some(_) => false,
    };
    let secure_mode_enabled = root
        .get("secure_mode")
        .and_then(Value::as_table)
        .and_then(|t| t.get("enabled"))
        .and_then(Value::as_bool)
        .unwrap_or(false);

    secret_missing_or_empty && secure_mode_enabled
}

fn parse_ipv4_cidr(raw: &str) -> Option<(Ipv4Addr, u8)> {
    let (ip_str, prefix_str) = raw.trim().split_once('/')?;
    let ip: Ipv4Addr = ip_str.parse().ok()?;
    let prefix: u8 = prefix_str.parse().ok()?;
    (prefix <= 32).then_some((ip, prefix))
}

fn adapt_dhcp(root: &mut Table, warnings: &mut Vec<String>) -> Result<(), String> {
    let Some(value) = root.get_mut("dhcp") else {
        return Ok(());
    };
    match value {
        Value::Boolean(_) => Ok(()),
        Value::String(raw) => {
            let trimmed = raw.trim();
            if trimmed.eq_ignore_ascii_case("false") {
                *value = Value::Boolean(false);
                return Ok(());
            }
            if trimmed.eq_ignore_ascii_case("true") {
                *value = Value::Boolean(true);
                return Ok(());
            }
            let Some((_, prefix)) = parse_ipv4_cidr(trimmed) else {
                return Err(format!("invalid dhcp CIDR: {raw}"));
            };
            if prefix > 30 {
                return Err(format!("invalid dhcp CIDR: {raw}"));
            }
            warnings.push(format!(
                "custom DHCP IPv4 CIDR ({trimmed}) is unsupported in EasyTier 2.6.4; falling back to dhcp = true"
            ));
            *value = Value::Boolean(true);
            Ok(())
        }
        other => Err(format!(
            "invalid dhcp value type ({}): expected boolean or CIDR string",
            other.type_str()
        )),
    }
}

fn adapt_dhcpv6(root: &mut Table, warnings: &mut Vec<String>) {
    let Some(removed) = root.remove("dhcpv6") else {
        return;
    };
    let enabled = match &removed {
        Value::Boolean(b) => *b,
        Value::String(s) => {
            let trimmed = s.trim();
            !trimmed.is_empty() && !trimmed.eq_ignore_ascii_case("false")
        }
        _ => true,
    };
    if enabled {
        warnings.push("dhcpv6 is unsupported in EasyTier 2.6.4 and was ignored".to_string());
    }
}

fn adapt_dns(root: &mut Table, warnings: &mut Vec<String>) -> Result<(), String> {
    let Some(removed) = root.remove("dns") else {
        return Ok(());
    };
    let Some(dns_table) = removed.as_table() else {
        return Err("dns must be a table".to_string());
    };

    if let Some(domain_val) = dns_table.get("domain") {
        let Some(domain) = domain_val.as_str() else {
            return Err("dns.domain must be a string".to_string());
        };
        let core = domain.trim().trim_end_matches('.');
        if !core.is_empty() {
            let fqdn = format!("{core}.");
            let flags = ensure_flags_table(root)?;
            if let Some(existing) = flags.get("tld_dns_zone") {
                if !existing.is_str() {
                    return Err(format!(
                        "flags.tld_dns_zone must be a string, got {}",
                        existing.type_str()
                    ));
                }
            }
            flags.insert("tld_dns_zone".to_string(), Value::String(fqdn));
        }
    }

    if let Some(zones) = dns_table.get("zone").and_then(Value::as_array) {
        if !zones.is_empty() {
            warnings.push(
                "custom DNS zones ([[dns.zone]]) are unsupported in EasyTier 2.6.4 and were ignored"
                    .to_string(),
            );
        }
    }

    Ok(())
}

fn ensure_flags_table(root: &mut Table) -> Result<&mut Table, String> {
    if !root.contains_key("flags") {
        root.insert("flags".to_string(), Value::Table(Table::new()));
    }
    root.get_mut("flags")
        .and_then(Value::as_table_mut)
        .ok_or_else(|| "flags must be a table".to_string())
}

fn adapt_vpn_portal(root: &mut Table, warnings: &mut Vec<String>) -> Result<(), String> {
    let Some(portal_val) = root.get_mut("vpn_portal_config") else {
        return Ok(());
    };
    let Some(portal) = portal_val.as_table_mut() else {
        return Err("vpn_portal_config must be a table".to_string());
    };

    if let Some(enabled_val) = portal.remove("enabled") {
        let Some(enabled) = enabled_val.as_bool() else {
            return Err("vpn_portal_config.enabled must be a boolean".to_string());
        };
        if !enabled {
            root.remove("vpn_portal_config");
            return Ok(());
        }
    }

    let has_private_key = portal
        .remove("wireguard_private_key")
        .and_then(|v| v.as_str().map(|s| !s.trim().is_empty()))
        .unwrap_or(false);

    let has_clients = portal
        .remove("clients")
        .as_ref()
        .and_then(Value::as_array)
        .is_some_and(|items| !items.is_empty());

    let has_client_cidr = portal
        .get("client_cidr")
        .and_then(Value::as_str)
        .is_some_and(|s| !s.trim().is_empty());

    if has_client_cidr && !has_private_key && !has_clients {
        return Ok(());
    }

    root.remove("vpn_portal_config");
    warnings.push(
        "VPN portal was disabled in EasyTier 2.6.4 because 2.6.4 does not support 2.7.1 WireGuard private keys or per-client access controls (and requires a legacy client_cidr)".to_string(),
    );
    Ok(())
}

fn adapt_acl(root: &mut Table) -> Result<(), String> {
    let Some(chains) = root
        .get_mut("acl")
        .and_then(Value::as_table_mut)
        .and_then(|acl| acl.get_mut("acl_v1"))
        .and_then(Value::as_table_mut)
        .and_then(|v1| v1.get_mut("chains"))
        .and_then(Value::as_array_mut)
    else {
        return Ok(());
    };

    for chain_val in chains {
        let Some(chain) = chain_val.as_table_mut() else {
            continue;
        };
        if let Some(chain_type) = chain.get_mut("chain_type") {
            convert_enum_field(chain_type, "acl chain_type", map_chain_type)?;
        }
        if let Some(default_action) = chain.get_mut("default_action") {
            convert_enum_field(default_action, "acl default_action", map_acl_action)?;
        }
        if let Some(rules) = chain.get_mut("rules").and_then(Value::as_array_mut) {
            for rule_val in rules {
                let Some(rule) = rule_val.as_table_mut() else {
                    continue;
                };
                if let Some(protocol) = rule.get_mut("protocol") {
                    convert_enum_field(protocol, "acl rule protocol", map_acl_protocol)?;
                }
                if let Some(action) = rule.get_mut("action") {
                    convert_enum_field(action, "acl rule action", map_acl_action)?;
                }
            }
        }
    }

    Ok(())
}

fn convert_enum_field(
    value: &mut Value,
    field_name: &str,
    mapper: fn(&str) -> Option<i64>,
) -> Result<(), String> {
    match value {
        Value::Integer(_) => Ok(()),
        Value::String(s) => {
            let normalized = s.trim().to_ascii_lowercase();
            let code = mapper(&normalized)
                .ok_or_else(|| format!("unknown {field_name} value: {s}"))?;
            *value = Value::Integer(code);
            Ok(())
        }
        other => Err(format!(
            "invalid {field_name} type ({}): expected string or integer",
            other.type_str()
        )),
    }
}

fn map_chain_type(name: &str) -> Option<i64> {
    match name {
        "unspecifiedchain" | "unspecified" => Some(0),
        "inbound" => Some(1),
        "outbound" => Some(2),
        "forward" => Some(3),
        _ => None,
    }
}

fn map_acl_action(name: &str) -> Option<i64> {
    match name {
        "noop" => Some(0),
        "allow" => Some(1),
        "drop" => Some(2),
        _ => None,
    }
}

fn map_acl_protocol(name: &str) -> Option<i64> {
    match name {
        "unspecified" => Some(0),
        "tcp" => Some(1),
        "udp" => Some(2),
        "icmp" => Some(3),
        "icmpv6" => Some(4),
        "any" => Some(5),
        _ => None,
    }
}

fn adapt_port_forwards(root: &mut Table) {
    let Some(forwards) = root.get_mut("port_forward").and_then(Value::as_array_mut) else {
        return;
    };
    for item in forwards {
        if let Some(table) = item.as_table_mut() {
            table.remove("comment");
        }
    }
}

fn adapt_source(root: &mut Table) {
    let Some(source_val) = root
        .get_mut("source")
        .and_then(Value::as_table_mut)
        .and_then(|t| t.get_mut("source"))
    else {
        return;
    };
    if let Value::String(raw) = source_val {
        match raw.trim().to_ascii_lowercase().as_str() {
            "web" | "webhook" => *raw = "webhook".to_string(),
            "user" => *raw = "user".to_string(),
            _ => {}
        }
    }
}

fn strip_v271_top_level_fields(root: &mut Table, warnings: &mut Vec<String>) {
    if let Some(removed) = root.remove("tcp_stun_servers") {
        if removed.as_array().is_some_and(|a| !a.is_empty()) {
            warnings.push(
                "tcp_stun_servers is unsupported in EasyTier 2.6.4 and was ignored".to_string(),
            );
        }
    }
    if let Some(removed) = root.remove("managed_credentials") {
        if removed.as_array().is_some_and(|a| !a.is_empty()) {
            warnings.push(
                "managed_credentials is unsupported in EasyTier 2.6.4 and was ignored".to_string(),
            );
        }
    }
}

fn adapt_flags(
    root: &mut Table,
    fixups: &mut PostParseFixups,
    warnings: &mut Vec<String>,
) -> Result<(), String> {
    let Some(flags_val) = root.get_mut("flags") else {
        return Ok(());
    };
    let Some(flags) = flags_val.as_table_mut() else {
        return Err("flags must be a table".to_string());
    };

    // data_compress_algo: 2.6.4 proto enum only accepts 1 (None) or 2 (Zstd); 0/unknown panics in peer_manager.
    if let Some(algo) = flags.get_mut("data_compress_algo") {
        match algo {
            Value::String(s) => {
                let code = match s.trim().to_ascii_lowercase().as_str() {
                    "none" => 1,
                    "zstd" => 2,
                    "lzo" => {
                        warnings.push(
                            "Lzo compression is unsupported in EasyTier 2.6.4; falling back to None"
                                .to_string(),
                        );
                        1
                    }
                    _ => return Err(format!("unknown flags.data_compress_algo: {s}")),
                };
                *algo = Value::Integer(code);
            }
            Value::Integer(n) => match *n {
                1 | 2 => {}
                3 => {
                    warnings.push(
                        "Lzo compression is unsupported in EasyTier 2.6.4; falling back to None"
                            .to_string(),
                    );
                    *algo = Value::Integer(1);
                }
                other => return Err(format!("unsupported flags.data_compress_algo value: {other}")),
            },
            other => {
                return Err(format!(
                    "invalid flags.data_compress_algo type ({}): expected string or integer",
                    other.type_str()
                ));
            }
        }
    }

    if let Some(enc) = flags.get_mut("encryption_algorithm") {
        let Some(raw) = enc.as_str() else {
            return Err(format!(
                "invalid flags.encryption_algorithm type ({}): expected string",
                enc.type_str()
            ));
        };
        let trimmed = raw.trim();
        let normalized = match trimmed.to_ascii_lowercase().as_str() {
            "" | "aes-gcm" | "openssl-aes-gcm" => "aes-gcm",
            "aes-256-gcm" | "openssl-aes-256-gcm" => "aes-256-gcm",
            "chacha20" | "chacha20-poly1305" | "openssl-chacha20" => "chacha20",
            "xor" => "xor",
            _ => trimmed,
        };
        *enc = Value::String(normalized.to_string());
    }

    fixups.foreign_relay_bps_limit = parse_u64_flag(flags, "foreign_relay_bps_limit")?;
    fixups.instance_recv_bps_limit = parse_u64_flag(flags, "instance_recv_bps_limit")?;

    for key in U32_FLAGS {
        if let Some(val) = flags.get_mut(*key) {
            let parsed = parse_u32_value(val, key)?;
            *val = Value::Integer(i64::from(parsed));
        }
    }

    if flags.remove("socket_mark").is_some() {
        warnings.push("flags.socket_mark is unsupported in EasyTier 2.6.4 and was ignored".to_string());
    }

    for key in REMOVED_BOOL_FLAGS {
        if let Some(val) = flags.remove(*key) {
            if val.as_bool() == Some(true) {
                warnings.push(format!(
                    "flags.{key} is unsupported in EasyTier 2.6.4 and was ignored"
                ));
            }
        }
    }

    for key in BOOL_FLAGS {
        if let Some(val) = flags.get(*key) {
            if !val.is_bool() {
                return Err(format!(
                    "invalid flags.{key} type ({}): expected boolean",
                    val.type_str()
                ));
            }
        }
    }

    for key in STRING_FLAGS {
        if let Some(val) = flags.get(*key) {
            if !val.is_str() {
                return Err(format!(
                    "invalid flags.{key} type ({}): expected string",
                    val.type_str()
                ));
            }
        }
    }

    Ok(())
}

fn parse_u64_flag(flags: &mut Table, key: &str) -> Result<Option<u64>, String> {
    let Some(val) = flags.get_mut(key) else {
        return Ok(None);
    };
    let parsed = match val {
        Value::Integer(n) if *n >= 0 => *n as u64,
        Value::String(s) => s
            .trim()
            .parse::<u64>()
            .map_err(|_| format!("invalid flags.{key}: {s}"))?,
        other => {
            return Err(format!(
                "invalid flags.{key} value ({}): expected non-negative integer or numeric string",
                other.type_str()
            ));
        }
    };

    if parsed <= i64::MAX as u64 {
        *val = Value::Integer(parsed as i64);
        Ok(None)
    } else {
        // TOML integers are signed 64-bit; apply > i64::MAX limits post-parse on Flags.
        flags.remove(key);
        Ok(Some(parsed))
    }
}

fn parse_u32_value(val: &Value, key: &str) -> Result<u32, String> {
    match val {
        Value::Integer(n) => {
            u32::try_from(*n).map_err(|_| format!("invalid flags.{key} out of range: {n}"))
        }
        Value::String(s) => s
            .trim()
            .parse::<u32>()
            .map_err(|_| format!("invalid flags.{key}: {s}")),
        other => Err(format!(
            "invalid flags.{key} type ({}): expected u32 or numeric string",
            other.type_str()
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::TunnelOptions;
    use easytier::common::config::ConfigSource;

    #[test]
    fn v271_toml_contract_loads_into_v264_compat_config() {
        let toml = r#"
instance_name = "node-a"
instance_id = "018f85a8-a9d0-7d4c-b73d-4ab62c048a20"
dhcp = "192.168.100.0/24"
dhcpv6 = "fd12::/64"
tcp_stun_servers = ["tcp-stun.example.com:3478"]

[network_identity]
network_name = "corp"

[secure_mode]
enabled = true
local_private_key = "YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE="

[dns]
domain = "corp.internal."

[[dns.zone]]
origin = "example.test."
ttl = 120

[[dns.zone.records]]
name = "www"
type = "A"
ttl = 60
value = "192.0.2.1"

[vpn_portal_config]
wireguard_listen = "0.0.0.0:51820"
wireguard_private_key = "YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE="

[[vpn_portal_config.clients]]
name = "alice"
virtual_ip = "10.144.144.10/24"
groups = ["staff"]

[[managed_credentials]]
credential_id = "cred-1"
credential_secret = "secret"
groups = ["ops"]
allow_relay = true
allowed_proxy_cidrs = ["10.0.0.0/24"]
expiry_unix = 2000000000

[acl.acl_v1]

[[acl.acl_v1.chains]]
name = "inbound"
chain_type = "Inbound"
enabled = true
default_action = "Drop"

[[acl.acl_v1.chains.rules]]
name = "allow-tcp"
protocol = "TCP"
action = "Allow"
enabled = true

[flags]
accept_dns = true
data_compress_algo = "Lzo"
encryption_algorithm = "chacha20-poly1305"
prefer_peer_relay = true
enable_udp_fec = true
enable_udp_fec_kcp = true
enable_udp_fec_quic = true
socket_mark = 66
instance_recv_bps_limit = "18446744073709551613"

[source]
source = "web"
"#;

        let adapted = adapt_v271_toml_for_v264(toml).unwrap();
        assert!(!adapted.warnings.is_empty());
        assert_eq!(
            adapted.fixups.instance_recv_bps_limit,
            Some(18_446_744_073_709_551_613)
        );
        assert!(adapted.fixups.is_credential_mode);

        let config = load_v264_compat_config(toml).unwrap();
        assert_eq!(config.get_inst_name(), "node-a");
        assert!(config.get_dhcp());

        let identity = config.get_network_identity();
        assert_eq!(identity.network_name, "corp");
        assert_eq!(identity.network_secret, None);

        let secure_mode = config.get_secure_mode().unwrap();
        assert!(secure_mode.enabled);
        assert_eq!(
            secure_mode.local_private_key.as_deref(),
            Some("YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=")
        );
        assert!(secure_mode.local_public_key.is_some());

        assert!(adapted
            .warnings
            .iter()
            .any(|w| w.contains("VPN portal was disabled")));
        assert!(config.get_vpn_portal_config().is_none());

        let acl = config.get_acl().unwrap().acl_v1.unwrap();
        assert_eq!(acl.chains[0].chain_type, 1);
        assert_eq!(acl.chains[0].default_action, 2);
        assert_eq!(acl.chains[0].rules[0].protocol, 1);
        assert_eq!(acl.chains[0].rules[0].action, 1);

        let flags = config.get_flags();
        assert!(flags.accept_dns);
        assert_eq!(flags.tld_dns_zone, "corp.internal.");
        assert_eq!(flags.data_compress_algo, 1);
        assert_eq!(flags.encryption_algorithm, "chacha20");
        assert_eq!(flags.instance_recv_bps_limit, 18_446_744_073_709_551_613);

        assert_eq!(config.get_network_config_source(), ConfigSource::Webhook);

        let options = TunnelOptions::from_config(&config);
        assert!(options.magic_dns);
        assert_eq!(options.magic_dns_domains, vec!["corp.internal".to_string()]);
    }

    #[test]
    fn dhcp_handles_booleans_valid_cidrs_and_rejects_invalid() {
        for (raw, expected_dhcp, expected_warnings) in [
            ("dhcp = true", true, 0),
            ("dhcp = false", false, 0),
            ("dhcp = \"true\"", true, 0),
            ("dhcp = \"FALSE\"", false, 0),
            ("dhcp = \"192.168.100.0/24\"", true, 1),
        ] {
            let adapted = adapt_v271_toml_for_v264(raw).unwrap();
            assert_eq!(adapted.warnings.len(), expected_warnings, "{raw}");
            let cfg = load_v264_compat_config(raw).unwrap();
            assert_eq!(cfg.get_dhcp(), expected_dhcp, "{raw}");
        }

        for invalid in ["dhcp = \"not-a-cidr\"", "dhcp = \"10.0.0.1/31\"", "dhcp = 1"] {
            assert!(adapt_v271_toml_for_v264(invalid).is_err(), "{invalid}");
        }
    }

    #[test]
    fn dns_domain_takes_precedence_over_deprecated_tld_dns_zone() {
        let adapted = adapt_v271_toml_for_v264("[dns]\ndomain = \"corp.internal\"\n").unwrap();
        assert!(adapted.warnings.is_empty());
        let cfg = TomlConfigLoader::new_from_str(&adapted.toml).unwrap();
        assert_eq!(cfg.get_flags().tld_dns_zone, "corp.internal.");

        let with_existing = adapt_v271_toml_for_v264(
            "[dns]\ndomain = \"new.internal\"\n[flags]\ntld_dns_zone = \"legacy.internal.\"\n",
        )
        .unwrap();
        let cfg = TomlConfigLoader::new_from_str(&with_existing.toml).unwrap();
        assert_eq!(cfg.get_flags().tld_dns_zone, "new.internal.");

        let legacy_only = adapt_v271_toml_for_v264(
            "[flags]\ntld_dns_zone = \"legacy.internal.\"\n",
        )
        .unwrap();
        let cfg = TomlConfigLoader::new_from_str(&legacy_only.toml).unwrap();
        assert_eq!(cfg.get_flags().tld_dns_zone, "legacy.internal.");

        let zones_only = adapt_v271_toml_for_v264(
            "[[dns.zone]]\norigin = \"example.test.\"\n",
        )
        .unwrap();
        assert_eq!(zones_only.warnings.len(), 1);
    }

    #[test]
    fn vpn_portal_disables_v271_portals_and_preserves_pure_legacy() {
        let disabled = adapt_v271_toml_for_v264(
            "[vpn_portal_config]\nenabled = false\nwireguard_listen = \"0.0.0.0:22022\"\n",
        )
        .unwrap();
        assert!(disabled.warnings.is_empty());
        assert!(TomlConfigLoader::new_from_str(&disabled.toml)
            .unwrap()
            .get_vpn_portal_config()
            .is_none());

        for v271_portal in [
            "[vpn_portal_config]\nwireguard_listen = \"0.0.0.0:22022\"\nwireguard_private_key = \"YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=\"\n[[vpn_portal_config.clients]]\nname = \"bob\"\nvirtual_ip = \"172.16.5.9/16\"\n",
            "[vpn_portal_config]\nclient_cidr = \"172.16.0.0/16\"\nwireguard_listen = \"0.0.0.0:22022\"\nwireguard_private_key = \"YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=\"\n[[vpn_portal_config.clients]]\nname = \"bob\"\nvirtual_ip = \"172.16.5.9/16\"\n",
            "[vpn_portal_config]\nwireguard_listen = \"0.0.0.0:22022\"\n[[vpn_portal_config.clients]]\nname = \"bob\"\nvirtual_ip = \"172.16.5.9/16\"\n",
            "[vpn_portal_config]\nwireguard_listen = \"0.0.0.0:22022\"\n",
        ] {
            let adapted = adapt_v271_toml_for_v264(v271_portal).unwrap();
            assert_eq!(adapted.warnings.len(), 1, "{v271_portal}");
            assert!(
                TomlConfigLoader::new_from_str(&adapted.toml)
                    .unwrap()
                    .get_vpn_portal_config()
                    .is_none(),
                "{v271_portal}"
            );
        }

        let legacy_adapted = adapt_v271_toml_for_v264(
            "[vpn_portal_config]\nclient_cidr = \"10.14.14.0/24\"\nwireguard_listen = \"0.0.0.0:22022\"\n",
        )
        .unwrap();
        assert!(legacy_adapted.warnings.is_empty());
        let legacy = TomlConfigLoader::new_from_str(&legacy_adapted.toml).unwrap();
        assert_eq!(
            legacy
                .get_vpn_portal_config()
                .unwrap()
                .client_cidr
                .to_string(),
            "10.14.14.0/24"
        );
    }

    #[test]
    fn acl_converts_string_enums_preserves_ints_and_rejects_unknown() {
        let cfg = load_v264_compat_config(
            r#"
[[acl.acl_v1.chains]]
name = "c1"
chain_type = "outbound"
default_action = "Allow"
enabled = true

[[acl.acl_v1.chains.rules]]
name = "r1"
protocol = "icmpv6"
action = "DROP"
enabled = true

[[acl.acl_v1.chains]]
name = "c2"
chain_type = 3
default_action = 2
enabled = true

[[acl.acl_v1.chains.rules]]
name = "r2"
protocol = 5
action = 1
enabled = true
"#,
        )
        .unwrap();
        let chains = cfg.get_acl().unwrap().acl_v1.unwrap().chains;
        assert_eq!(chains[0].chain_type, 2);
        assert_eq!(chains[0].default_action, 1);
        assert_eq!(chains[0].rules[0].protocol, 4);
        assert_eq!(chains[0].rules[0].action, 2);
        assert_eq!(chains[1].chain_type, 3);
        assert_eq!(chains[1].default_action, 2);
        assert_eq!(chains[1].rules[0].protocol, 5);
        assert_eq!(chains[1].rules[0].action, 1);

        assert!(adapt_v271_toml_for_v264(
            "[[acl.acl_v1.chains]]\nname = \"bad\"\nchain_type = \"Bogus\"\ndefault_action = \"Allow\"\nenabled = true\n"
        ).is_err());
    }

    #[test]
    fn flags_validate_compression_encryption_limits_and_types() {
        for (raw, expected) in [
            ("data_compress_algo = \"None\"", 1),
            ("data_compress_algo = \"Zstd\"", 2),
            ("data_compress_algo = \"Lzo\"", 1),
            ("data_compress_algo = 1", 1),
            ("data_compress_algo = 2", 2),
            ("data_compress_algo = 3", 1),
        ] {
            let cfg = load_v264_compat_config(&format!("[flags]\n{raw}\n")).unwrap();
            assert_eq!(cfg.get_flags().data_compress_algo, expected, "{raw}");
        }

        for invalid in [
            "[flags]\ndata_compress_algo = 0\n",
            "[flags]\ndata_compress_algo = \"brotli\"\n",
            "[flags]\nmtu = \"not-a-number\"\n",
            "[flags]\nno_tun = \"yes\"\n",
            "[flags]\ndev_name = 123\n",
            "[flags]\nencryption_algorithm = 42\n",
            "[flags]\ninstance_recv_bps_limit = -1\n",
        ] {
            assert!(adapt_v271_toml_for_v264(invalid).is_err(), "{invalid}");
        }

        for (alias, expected) in [
            ("openssl-aes-gcm", "aes-gcm"),
            ("openssl-aes-256-gcm", "aes-256-gcm"),
            ("chacha20-poly1305", "chacha20"),
            ("openssl-chacha20", "chacha20"),
            ("xor", "xor"),
        ] {
            let cfg = load_v264_compat_config(&format!(
                "[flags]\nencryption_algorithm = \"{alias}\"\n"
            ))
            .unwrap();
            assert_eq!(cfg.get_flags().encryption_algorithm, expected, "{alias}");
        }

        let limits = load_v264_compat_config(
            "[flags]\nmtu = \"1400\"\nforeign_relay_bps_limit = \"18446744073709551614\"\ninstance_recv_bps_limit = 500000\n",
        )
        .unwrap();
        let flags = limits.get_flags();
        assert_eq!(flags.mtu, 1400);
        assert_eq!(flags.foreign_relay_bps_limit, u64::MAX - 1);
        assert_eq!(flags.instance_recv_bps_limit, 500_000);
    }

    #[test]
    fn source_and_secure_mode_variants_adapt_cleanly() {
        for (raw, expected) in [
            ("web", ConfigSource::Webhook),
            ("webhook", ConfigSource::Webhook),
            ("user", ConfigSource::User),
        ] {
            let cfg =
                load_v264_compat_config(&format!("[source]\nsource = \"{raw}\"\n")).unwrap();
            assert_eq!(cfg.get_network_config_source(), expected, "{raw}");
        }

        // Non-empty network_secret + secure_mode.enabled = true stays password mode (not credential mode).
        let password_mode = load_v264_compat_config(
            r#"
[network_identity]
network_name = "corp"
network_secret = "s3cr3t"

[secure_mode]
enabled = true
local_private_key = "YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE="
"#,
        )
        .unwrap();
        assert_eq!(
            password_mode.get_network_identity().network_secret.as_deref(),
            Some("s3cr3t")
        );
        assert!(password_mode.get_secure_mode().unwrap().local_public_key.is_some());

        // Disabled secure_mode leaves local_public_key untouched and does not trigger credential mode.
        let disabled_secure = load_v264_compat_config(
            r#"
[network_identity]
network_name = "corp"

[secure_mode]
enabled = false
"#,
        )
        .unwrap();
        assert_eq!(
            disabled_secure.get_network_identity().network_secret.as_deref(),
            Some("")
        );
        assert!(!disabled_secure.get_secure_mode().unwrap().enabled);
    }

    #[test]
    fn secure_mode_validates_keypair_and_redacts_private_key_errors() {
        let priv_key = "YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=";
        let derived_pub = load_v264_compat_config(&format!(
            "[secure_mode]\nenabled = true\nlocal_private_key = \"{priv_key}\"\n"
        ))
        .unwrap()
        .get_secure_mode()
        .unwrap()
        .local_public_key
        .unwrap();

        let matched = load_v264_compat_config(&format!(
            "[secure_mode]\nenabled = true\nlocal_private_key = \"{priv_key}\"\nlocal_public_key = \"{derived_pub}\"\n"
        ))
        .unwrap();
        assert_eq!(
            matched.get_secure_mode().unwrap().local_public_key.as_deref(),
            Some(derived_pub.as_str())
        );

        // Two valid 32-byte base64 keys that do not form a keypair must fail.
        let unrelated_pub = "YmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmI=";
        let mismatch_err = load_v264_compat_config(&format!(
            "[secure_mode]\nenabled = true\nlocal_private_key = \"{priv_key}\"\nlocal_public_key = \"{unrelated_pub}\"\n"
        ))
        .unwrap_err();
        assert!(!mismatch_err.contains(priv_key));

        let pub_without_priv = load_v264_compat_config(&format!(
            "[secure_mode]\nenabled = true\nlocal_public_key = \"{derived_pub}\"\n"
        ))
        .unwrap_err();
        assert!(pub_without_priv.contains("local_public_key"));

        let secret_garbage = "TOP_SECRET_INVALID_KEY_12345!";
        let invalid_priv_err = load_v264_compat_config(&format!(
            "[secure_mode]\nenabled = true\nlocal_private_key = \"{secret_garbage}\"\n"
        ))
        .unwrap_err();
        assert!(!invalid_priv_err.contains(secret_garbage));
    }

    #[test]
    fn port_forward_strips_v272_comment_and_preserves_rule() {
        let raw = r#"
[[port_forward]]
bind_addr = "0.0.0.0:11011"
dst_addr = "192.168.94.33:11011"
proto = "tcp"
comment = "SSH jump host"

[[port_forward]]
bind_addr = "127.0.0.1:5353"
dst_addr = "10.126.126.1:53"
proto = "udp"
"#;

        let adapted = adapt_v271_toml_for_v264(raw).unwrap();
        assert!(adapted.warnings.is_empty());
        assert!(!adapted.toml.contains("comment"));

        let cfg = load_v264_compat_config(raw).unwrap();
        let forwards = cfg.get_port_forwards();
        assert_eq!(forwards.len(), 2);
        assert_eq!(forwards[0].bind_addr.to_string(), "0.0.0.0:11011");
        assert_eq!(forwards[0].dst_addr.to_string(), "192.168.94.33:11011");
        assert_eq!(forwards[0].proto, "tcp");
        assert_eq!(forwards[1].bind_addr.to_string(), "127.0.0.1:5353");
        assert_eq!(forwards[1].dst_addr.to_string(), "10.126.126.1:53");
        assert_eq!(forwards[1].proto, "udp");
    }
}
