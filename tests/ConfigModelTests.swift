import CryptoKit
import Foundation

private func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

private func encodeJSONObject<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try JSONSerialization.jsonObject(with: data) as! [String: Any]
}

@main
private enum ConfigModelTests {
    static func main() throws {
        try testDHCPAndDHCPv6RoundTrip()
        try testVPNPortalV271RoundTripAndDisablePreservation()
        try testCredentialModeDetectionAndValidation()
        try testDNSZonesAndLegacyFallback()
        try testCompressionEncryptionAndFlags()
        try testACLEnumStringAndLegacyIntDecoding()
        try testConfigSourceAndPreservedFields()
        testVPNPortalClientValidation()
        try testLegacyConfigMigrationDetectionAndIdempotency()
        try testPortForwardCommentRoundTrip()
        try testDerpMapParsingValidationAndMerge()
        try testDerpConfigValidation()
        print("PASS: DHCP/DHCPv6, VPN portal v2.7.1, credential mode, DNS zones, compression/encryption/flags, ACL enums, ConfigSource, ConfigMigration, PortForward comments, DERP map & config validation")
    }

    private static func testDHCPAndDHCPv6RoundTrip() throws {
        let boolJSON = #"{"dhcp":true,"dhcpv6":false}"#
        let boolCfg = try decodeJSON(NetworkConfig.self, from: boolJSON)
        precondition(boolCfg.dhcp == .enabled(true))
        precondition(boolCfg.dhcpv6 == .enabled(false))
        let boolProfile = NetworkProfile(from: boolCfg)
        precondition(boolProfile.dhcp && boolProfile.dhcpIPv4CIDR.isEmpty)
        precondition(!boolProfile.dhcpv6 && boolProfile.dhcpIPv6CIDR.isEmpty)

        var cidrProfile = NetworkProfile()
        cidrProfile.dhcp = true
        cidrProfile.dhcpIPv4CIDR = "192.168.100.0/24"
        cidrProfile.dhcpv6 = true
        cidrProfile.dhcpIPv6CIDR = "fd12::/64"

        let encoded = try encodeJSONObject(cidrProfile.toConfig())
        precondition(encoded["dhcp"] as? String == "192.168.100.0/24")
        precondition(encoded["dhcpv6"] as? String == "fd12::/64")
        precondition(encoded["ipv4"] == nil)

        let roundTripped = NetworkProfile(from: try decodeJSON(
            NetworkConfig.self,
            from: String(decoding: try JSONSerialization.data(withJSONObject: encoded), as: UTF8.self)
        ))
        precondition(roundTripped.dhcp && roundTripped.dhcpIPv4CIDR == "192.168.100.0/24")
        precondition(roundTripped.dhcpv6 && roundTripped.dhcpIPv6CIDR == "fd12::/64")
    }

    private static func testVPNPortalV271RoundTripAndDisablePreservation() throws {
        var profile = NetworkProfile()
        profile.enableVPNPortal = true
        profile.ensureVPNPortalPrivateKey()
        precondition(!profile.vpnPortalWireguardPrivateKey.isEmpty)
        profile.vpnPortalWireguardListen = "0.0.0.0:51820"
        profile.vpnPortalClients = [
            .init(name: "alice", virtualIP: .init(ip: "10.144.144.10", length: "24"), groups: ["staff"])
        ]
        try profile.prepareForUse()

        let enabledObj = try encodeJSONObject(profile.toConfig())
        let enabledPortal = enabledObj["vpn_portal_config"] as! [String: Any]
        precondition(enabledPortal["client_cidr"] == nil)
        precondition(enabledPortal["enabled"] == nil)
        precondition(enabledPortal["wireguard_listen"] as? String == "0.0.0.0:51820")
        precondition(enabledPortal["wireguard_private_key"] as? String == profile.vpnPortalWireguardPrivateKey)
        let clients = enabledPortal["clients"] as! [[String: Any]]
        precondition(clients.count == 1)
        precondition(clients[0]["name"] as? String == "alice")
        precondition(clients[0]["virtual_ip"] as? String == "10.144.144.10/24")
        precondition(clients[0]["groups"] as? [String] == ["staff"])

        // Disabling preserves key and clients with enabled = false.
        profile.enableVPNPortal = false
        let disabledData = try JSONEncoder().encode(profile.toConfig())
        let disabledObj = try JSONSerialization.jsonObject(with: disabledData) as! [String: Any]
        let disabledPortal = disabledObj["vpn_portal_config"] as! [String: Any]
        precondition(disabledPortal["enabled"] as? Bool == false)
        precondition(disabledPortal["wireguard_private_key"] as? String == profile.vpnPortalWireguardPrivateKey)
        precondition((disabledPortal["clients"] as? [[String: Any]])?.count == 1)

        let restored = NetworkProfile(from: try JSONDecoder().decode(NetworkConfig.self, from: disabledData))
        precondition(!restored.enableVPNPortal)
        precondition(restored.vpnPortalWireguardPrivateKey == profile.vpnPortalWireguardPrivateKey)
        precondition(restored.vpnPortalClients.count == 1)
        precondition(restored.vpnPortalClients[0].name == "alice")

        // Reject invalid WireGuard private key when non-empty.
        var badPortal = NetworkProfile()
        badPortal.enableVPNPortal = true
        badPortal.vpnPortalWireguardPrivateKey = "not-a-valid-key"
        var threwInvalidWGKey = false
        do {
            try badPortal.prepareForUse()
        } catch VPNPortalKeyError.invalidPrivateKey {
            threwInvalidWGKey = true
        }
        precondition(threwInvalidWGKey)
    }

    private static func testCredentialModeDetectionAndValidation() throws {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let privateBase64 = key.rawRepresentation.base64EncodedString()
        let publicBase64 = key.publicKey.rawRepresentation.base64EncodedString()

        // Draft credential mode allows autosave prepareForUse() without throwing.
        var draft = NetworkProfile()
        draft.useCredential = true
        draft.enableSecureMode = true
        precondition(draft.isCredentialIncomplete)
        try draft.prepareForUse()

        // Connection validation requires a non-empty credential secret.
        var missingCredential = false
        do {
            try draft.validateForConnection()
        } catch SecureModeKeyError.missingCredentialSecret {
            missingCredential = true
        }
        precondition(missingCredential)

        // Setting credential secret derives public key and omits network_secret.
        draft.updateCredentialSecret(privateBase64)
        precondition(!draft.isCredentialIncomplete)
        precondition(draft.secureModeLocalPublicKey == publicBase64)
        try draft.validateForConnection()

        let cfgObj = try encodeJSONObject(draft.toConfig())
        let identity = cfgObj["network_identity"] as! [String: Any]
        precondition(identity["network_secret"] == nil)
        let secureMode = cfgObj["secure_mode"] as! [String: Any]
        precondition(secureMode["enabled"] as? Bool == true)
        precondition(secureMode["local_private_key"] as? String == privateBase64)
        precondition(secureMode["local_public_key"] as? String == publicBase64)

        // Decoding credential-mode config (with omitted or empty network_secret).
        for secretFragment in ["", ", \"network_secret\": \"\""] {
            let json = """
            {
              "network_identity": {"network_name": "corp"\(secretFragment)},
              "secure_mode": {"enabled": true, "local_private_key": "\(privateBase64)"}
            }
            """
            let parsed = NetworkProfile(from: try decodeJSON(NetworkConfig.self, from: json))
            precondition(parsed.useCredential)
            precondition(parsed.enableSecureMode)
            precondition(parsed.credentialSecret == privateBase64)
            precondition(parsed.secureModeLocalPublicKey == publicBase64)
        }

        // Entering credential mode with a different credential and exiting restores matching public key.
        let otherKey = Curve25519.KeyAgreement.PrivateKey()
        let otherPrivateBase64 = otherKey.rawRepresentation.base64EncodedString()
        let otherPublicBase64 = otherKey.publicKey.rawRepresentation.base64EncodedString()

        var roundTripMode = NetworkProfile()
        roundTripMode.enableSecureMode = true
        roundTripMode.secureModeLocalPrivateKey = privateBase64
        roundTripMode.secureModeLocalPublicKey = publicBase64
        roundTripMode.enterCredentialMode()
        precondition(roundTripMode.useCredential && roundTripMode.enableSecureMode)
        roundTripMode.updateCredentialSecret(otherPrivateBase64)
        precondition(roundTripMode.secureModeLocalPublicKey == otherPublicBase64)

        roundTripMode.exitCredentialMode()
        precondition(!roundTripMode.useCredential)
        precondition(roundTripMode.credentialSecret.isEmpty)
        precondition(roundTripMode.enableSecureMode)
        precondition(roundTripMode.secureModeLocalPrivateKey == privateBase64)
        precondition(roundTripMode.secureModeLocalPublicKey == publicBase64)
        try roundTripMode.prepareForUse()
        try roundTripMode.validateForConnection()

        let regeneratedPrivate = NetworkProfile.generateCurve25519PrivateKey()
        roundTripMode.updateSecureModePrivateKey(regeneratedPrivate)
        precondition(roundTripMode.secureModeLocalPrivateKey == regeneratedPrivate)
        precondition(roundTripMode.secureModeLocalPrivateKey != privateBase64)
        let regeneratedKey = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(base64Encoded: regeneratedPrivate)!
        )
        let expectedRegeneratedPublic = regeneratedKey.publicKey.rawRepresentation.base64EncodedString()
        precondition(roundTripMode.secureModeLocalPublicKey == expectedRegeneratedPublic)
        precondition(roundTripMode.secureModeLocalPublicKey != publicBase64)
        try roundTripMode.validateForConnection()

        // Exiting credential mode with no retained private key disables secure mode and clears public key.
        var freshCredential = NetworkProfile()
        freshCredential.enterCredentialMode()
        freshCredential.updateCredentialSecret(otherPrivateBase64)
        freshCredential.exitCredentialMode()
        precondition(!freshCredential.useCredential)
        precondition(!freshCredential.enableSecureMode)
        precondition(freshCredential.credentialSecret.isEmpty)
        precondition(freshCredential.secureModeLocalPrivateKey.isEmpty)
        precondition(freshCredential.secureModeLocalPublicKey.isEmpty)
    }

    private static func testDNSZonesAndLegacyFallback() throws {
        // Legacy flags.tld_dns_zone is read as fallback, then migrated to [dns].domain.
        let legacyJSON = """
        {
          "flags": {"accept_dns": true, "tld_dns_zone": "corp.internal."}
        }
        """
        var profile = NetworkProfile(from: try decodeJSON(NetworkConfig.self, from: legacyJSON))
        precondition(profile.enableMagicDNS)
        precondition(profile.magicDNSTLD == "corp.internal.")

        profile.dnsZones = [
            .init(
                origin: "example.test.",
                ttl: 120,
                records: [
                    .init(name: "www", type: .a, ttl: 60, value: "192.0.2.1"),
                    .init(name: "@", type: .txt, ttl: nil, value: "\"hello\""),
                    .init(name: "empty-nil", type: .a, ttl: nil, value: nil),
                    .init(name: "empty-ws", type: .a, ttl: nil, value: "   "),
                ]
            )
        ]
        precondition(profile.effectiveMagicDNSDomains == ["corp.internal", "example.test"])

        let encoded = try encodeJSONObject(profile.toConfig())
        let flags = encoded["flags"] as! [String: Any]
        precondition(flags["tld_dns_zone"] == nil)
        let dns = encoded["dns"] as! [String: Any]
        precondition(dns["domain"] as? String == "corp.internal.")
        let zones = dns["zone"] as! [[String: Any]]
        precondition(zones.count == 1)
        precondition(zones[0]["origin"] as? String == "example.test.")
        let records = zones[0]["records"] as! [[String: Any]]
        precondition(records.count == 2)
        precondition(records[0]["type"] as? String == "A")
        precondition(records[1]["type"] as? String == "TXT")

        // Numeric proto enum decoding for DNSRecordType.
        let numericRecordJSON = #"{"name":"mail","type":15,"value":"10 mail.example.test."}"#
        let decodedRecord = try decodeJSON(NetworkConfig.DNSConfig.Record.self, from: numericRecordJSON)
        precondition(decodedRecord.type == .mx)
    }

    private static func testCompressionEncryptionAndFlags() throws {
        // Legacy int + v2.7.1 string compression & uint64 string decoding + encryption aliases.
        let json = """
        {
          "flags": {
            "data_compress_algo": 3,
            "encryption_algorithm": "chacha20-poly1305",
            "instance_recv_bps_limit": "18446744073709551613",
            "disable_tcp_hole_punching": true,
            "disable_relay_data": true,
            "prefer_peer_relay": true,
            "enable_udp_fec": true,
            "enable_udp_fec_kcp": true,
            "enable_udp_fec_quic": true,
            "socket_mark": "66",
            "enable_udp_broadcast_relay": true
          }
        }
        """
        let cfg = try decodeJSON(NetworkConfig.self, from: json)
        precondition(cfg.flags?.dataCompressAlgo == .lzo)
        precondition(cfg.flags?.instanceRecvBpsLimit == UInt64.max - 2)
        precondition(cfg.flags?.socketMark == 66)

        let profile = NetworkProfile(from: cfg)
        precondition(profile.dataCompressAlgo == .lzo)
        precondition(profile.encryptionAlgorithm == "chacha20")
        precondition(profile.instanceRecvBpsLimit == UInt64.max - 2)
        precondition(profile.disableTCPHolePunching)
        precondition(profile.disableRelayData)
        precondition(profile.preferPeerRelay)
        precondition(profile.enableUDPFEC)
        precondition(profile.enableUDPFECKCP)
        precondition(profile.enableUDPFECQUIC)

        let reEncoded = try encodeJSONObject(profile.toConfig())
        let flags = reEncoded["flags"] as! [String: Any]
        precondition(flags["data_compress_algo"] as? String == "Lzo")
        precondition(flags["encryption_algorithm"] as? String == "chacha20")
        precondition(flags["instance_recv_bps_limit"] as? String == "18446744073709551613")
        precondition(flags["socket_mark"] as? Int == 66)
        precondition(flags["enable_udp_broadcast_relay"] as? Bool == true)
        precondition(flags["prefer_peer_relay"] as? Bool == true)
        precondition(flags["enable_udp_fec"] as? Bool == true)

        precondition(NetworkConfig.EncryptionAlgorithmOption.normalize("openssl-aes-gcm") == "aes-gcm")
        precondition(NetworkConfig.EncryptionAlgorithmOption.normalize("openssl-aes-256-gcm") == "aes-256-gcm")
        precondition(NetworkConfig.EncryptionAlgorithmOption.normalize("openssl-chacha20") == "chacha20")
    }

    private static func testACLEnumStringAndLegacyIntDecoding() throws {
        let json = """
        {
          "acl_v1": {
            "chains": [
              {
                "name": "inbound",
                "chain_type": 1,
                "enabled": true,
                "default_action": "Drop",
                "rules": [
                  {
                    "name": "allow-tcp",
                    "protocol": "TCP",
                    "action": 1,
                    "enabled": true
                  }
                ]
              }
            ]
          }
        }
        """
        let acl = try decodeJSON(ACLConfig.self, from: json)
        precondition(acl.aclV1.chains[0].chainType == .inbound)
        precondition(acl.aclV1.chains[0].defaultAction == .drop)
        precondition(acl.aclV1.chains[0].rules[0].protocolType == .tcp)
        precondition(acl.aclV1.chains[0].rules[0].action == .allow)

        let encoded = try encodeJSONObject(acl)
        let aclV1 = encoded["acl_v1"] as! [String: Any]
        let chains = aclV1["chains"] as! [[String: Any]]
        precondition(chains[0]["chain_type"] as? String == "Inbound")
        precondition(chains[0]["default_action"] as? String == "Drop")
        let rules = chains[0]["rules"] as! [[String: Any]]
        precondition(rules[0]["protocol"] as? String == "TCP")
        precondition(rules[0]["action"] as? String == "Allow")
    }

    private static func testConfigSourceAndPreservedFields() throws {
        let webJSON = """
        {
          "tcp_stun_servers": ["tcp-stun.example.com:3478"],
          "managed_credentials": [
            {
              "credential_id": "cred-1",
              "credential_secret": "secret",
              "groups": ["ops"],
              "allow_relay": true,
              "allowed_proxy_cidrs": ["10.0.0.0/24"],
              "expiry_unix": 2000000000,
              "reusable": true
            }
          ],
          "source": {"source": "web"}
        }
        """
        let webProfile = NetworkProfile(from: try decodeJSON(NetworkConfig.self, from: webJSON))
        let webEncoded = try encodeJSONObject(webProfile.toConfig())
        precondition(webEncoded["tcp_stun_servers"] as? [String] == ["tcp-stun.example.com:3478"])
        precondition((webEncoded["managed_credentials"] as? [[String: Any]])?.count == 1)
        precondition((webEncoded["source"] as? [String: Any])?["source"] as? String == "web")

        let userJSON = #"{"source":{"source":"user"}}"#
        let userProfile = NetworkProfile(from: try decodeJSON(NetworkConfig.self, from: userJSON))
        let userEncoded = try encodeJSONObject(userProfile.toConfig())
        precondition(userEncoded["source"] == nil)

        // Legacy 2.6.4 source = "webhook" decodes as .web and re-encodes as "web".
        let webhookJSON = #"{"source":{"source":"webhook"}}"#
        let webhookProfile = NetworkProfile(from: try decodeJSON(NetworkConfig.self, from: webhookJSON))
        let webhookEncoded = try encodeJSONObject(webhookProfile.toConfig())
        precondition((webhookEncoded["source"] as? [String: Any])?["source"] as? String == "web")
    }

    private static func testVPNPortalClientValidation() {
        let existingNames: Set<String> = ["alice"]
        let aliceIP = NetworkProfile.VPNPortalClient.parseIPv4Address("10.14.14.2")!
        let hostIP = NetworkProfile.VPNPortalClient.parseIPv4Address("10.126.126.1")!
        let existingIPs: Set<UInt32> = [aliceIP]

        func client(_ name: String, _ ip: String, _ length: String = "24") -> NetworkProfile.VPNPortalClient {
            .init(name: name, virtualIP: .init(ip: ip, length: length))
        }

        precondition(client("   ", "10.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .emptyName)
        precondition(client("Alice Phone", "10.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidName)
        precondition(client("-dev", "10.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidName)
        precondition(client("dev-", "10.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidName)
        precondition(client(String(repeating: "a", count: 64), "10.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidName)
        precondition(client("alice", "10.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .duplicateName)

        precondition(client("bob", "999.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidVirtualIP)
        precondition(client("bob", "01.14.14.3").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidVirtualIP)
        precondition(client("bob", "10.14.14").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidVirtualIP)
        precondition(client("bob", "10.14.14.3", "33").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidVirtualIP)
        precondition(client("bob", "10.14.14.3", "").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .invalidVirtualIP)

        precondition(client("bob", "10.14.14.0", "24").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .unusableVirtualIP)
        precondition(client("bob", "10.14.14.255", "24").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .unusableVirtualIP)
        precondition(client("bob", "10.14.14.1", "31").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .unusableVirtualIP)
        precondition(client("bob", "10.14.14.1", "32").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .unusableVirtualIP)

        precondition(client("bob", "10.14.14.2", "16").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == .duplicateVirtualIP)
        precondition(client("bob", "10.126.126.1", "24").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs, hostStaticIPv4: hostIP) == .conflictsWithHostIP)

        precondition(client("bob-1", "10.14.14.3", "24").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs, hostStaticIPv4: hostIP) == nil)
        precondition(client(String(repeating: "a", count: 63), "10.14.14.3", "24").validate(existingNames: existingNames, existingIPv4Addresses: existingIPs) == nil)
    }

    private static func testLegacyConfigMigrationDetectionAndIdempotency() throws {
        let legacyJSON = """
        {
          "instance_name": "legacy-corp",
          "vpn_portal_config": {
            "client_cidr": "10.14.14.0/24",
            "wireguard_listen": "0.0.0.0:22022"
          },
          "acl": {
            "acl_v1": {
              "chains": [
                {
                  "name": "inbound",
                  "chain_type": 1,
                  "enabled": true,
                  "default_action": 2,
                  "rules": [
                    {
                      "name": "allow-tcp",
                      "protocol": 1,
                      "action": 1,
                      "enabled": true
                    }
                  ]
                }
              ]
            }
          },
          "flags": {
            "data_compress_algo": 2,
            "tld_dns_zone": "corp.lan.",
            "encryption_algorithm": "openssl-aes-gcm"
          },
          "source": {
            "source": "webhook"
          }
        }
        """

        let probe = try decodeJSON(LegacyConfigMigrationProbe.self, from: legacyJSON)
        precondition(!probe.report.isEmpty)
        precondition(probe.report.legacyVPNPortalCIDR == "10.14.14.0/24")
        precondition(probe.report.requiresAttention)
        precondition(probe.report.generatedVPNPortalKey)
        precondition(Set(probe.report.changes) == Set([
            .compressionAlgorithm,
            .magicDNSDomain,
            .encryptionAlgorithmAlias,
            .aclEnums,
            .vpnPortalLegacyCIDR,
            .configSourceWebhook,
        ]))

        // Enabled portal with legacy client_cidr + existing server key, but no clients:
        // requires reconfiguration, but did not generate a new key.
        let preservedKeyPortalJSON = """
        {
          "vpn_portal_config": {
            "enabled": true,
            "client_cidr": "10.14.14.0/24",
            "wireguard_listen": "0.0.0.0:22022",
            "wireguard_private_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
          }
        }
        """
        let preservedKeyProbe = try decodeJSON(LegacyConfigMigrationProbe.self, from: preservedKeyPortalJSON)
        precondition(preservedKeyProbe.report.changes == [.vpnPortalLegacyCIDR])
        precondition(preservedKeyProbe.report.requiresAttention)
        precondition(!preservedKeyProbe.report.generatedVPNPortalKey)

        // Disabled portal with legacy client_cidr only: removes obsolete field automatically without attention.
        let disabledPortalJSON = """
        {
          "vpn_portal_config": {
            "enabled": false,
            "client_cidr": "10.14.14.0/24",
            "wireguard_listen": "0.0.0.0:22022"
          }
        }
        """
        let disabledPortalProbe = try decodeJSON(LegacyConfigMigrationProbe.self, from: disabledPortalJSON)
        precondition(disabledPortalProbe.report.changes == [.vpnPortalObsoleteCIDR])
        precondition(!disabledPortalProbe.report.requiresAttention)
        precondition(!disabledPortalProbe.report.generatedVPNPortalKey)

        // Mixed-format portal with key + clients + leftover client_cidr: removes obsolete field automatically.
        let mixedPortalJSON = """
        {
          "vpn_portal_config": {
            "enabled": true,
            "client_cidr": "10.14.14.0/24",
            "wireguard_listen": "0.0.0.0:22022",
            "wireguard_private_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "clients": [
              { "name": "alice", "virtual_ip": "10.14.14.2/24", "groups": [] }
            ]
          }
        }
        """
        let mixedPortalProbe = try decodeJSON(LegacyConfigMigrationProbe.self, from: mixedPortalJSON)
        precondition(mixedPortalProbe.report.changes == [.vpnPortalObsoleteCIDR])
        precondition(!mixedPortalProbe.report.requiresAttention)
        precondition(!mixedPortalProbe.report.generatedVPNPortalKey)

        var migratedProfile = NetworkProfile(from: try decodeJSON(NetworkConfig.self, from: legacyJSON))
        try migratedProfile.prepareForUse()
        let encodedData = try JSONEncoder().encode(migratedProfile.toConfig())
        let encodedJSON = String(decoding: encodedData, as: UTF8.self)
        let secondProbe = try decodeJSON(LegacyConfigMigrationProbe.self, from: encodedJSON)
        precondition(secondProbe.report.isEmpty)

        // Clean 2.7.1 configuration should not report pending migrations.
        let v271JSON = """
        {
          "dns": { "domain": "et.net." },
          "vpn_portal_config": {
            "enabled": true,
            "wireguard_listen": "0.0.0.0:22022",
            "wireguard_private_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "clients": [
              { "name": "alice", "virtual_ip": "10.14.14.2/24", "groups": [] }
            ]
          },
          "acl": {
            "acl_v1": {
              "chains": [
                {
                  "name": "inbound",
                  "chain_type": "Inbound",
                  "enabled": true,
                  "default_action": "Drop",
                  "rules": [
                    { "name": "allow-tcp", "protocol": "TCP", "action": "Allow", "enabled": true }
                  ]
                }
              ]
            }
          },
          "flags": {
            "data_compress_algo": "Zstd",
            "encryption_algorithm": "aes-256-gcm"
          },
          "source": { "source": "web" }
        }
        """
        let v271Probe = try decodeJSON(LegacyConfigMigrationProbe.self, from: v271JSON)
        precondition(v271Probe.report.isEmpty)
    }

    private static func testPortForwardCommentRoundTrip() throws {
        var profile = NetworkProfile()
        profile.portForwards = [
            .init(
                bindAddr: "0.0.0.0",
                bindPort: 11011,
                destAddr: "192.168.94.33",
                destPort: 11011,
                proto: "tcp",
                comment: "  SSH jump host  "
            ),
            .init(
                bindAddr: "127.0.0.1",
                bindPort: 5353,
                destAddr: "10.126.126.1",
                destPort: 53,
                proto: "udp",
                comment: "   "
            ),
            .init(
                bindAddr: "127.0.0.1",
                bindPort: 8080,
                destAddr: "10.126.126.2",
                destPort: 80,
                proto: "tcp",
                comment: ""
            ),
        ]

        let encoded = try encodeJSONObject(profile.toConfig())
        let forwards = encoded["port_forward"] as! [[String: Any]]
        precondition(forwards.count == 3)
        precondition(forwards[0]["comment"] as? String == "SSH jump host")
        precondition(forwards[1]["comment"] == nil)
        precondition(forwards[2]["comment"] == nil)

        let roundTripped = NetworkProfile(from: try decodeJSON(
            NetworkConfig.self,
            from: String(decoding: try JSONSerialization.data(withJSONObject: encoded), as: UTF8.self)
        ))
        precondition(roundTripped.portForwards.count == 3)
        precondition(roundTripped.portForwards[0].comment == "SSH jump host")
        precondition(roundTripped.portForwards[1].comment.isEmpty)
        precondition(roundTripped.portForwards[2].comment.isEmpty)
    }

    private static func testDerpMapParsingValidationAndMerge() throws {
        // Region ordering, STUNOnly skipping, default port 443, explicit port, and in-map dedup.
        let validJSON = """
        {
          "Regions": {
            "2": {
              "RegionID": 2,
              "Nodes": [
                {"RegionID": 2, "HostName": "second.example.com", "DERPPort": 8443},
                {"RegionID": 2, "HostName": "skip.example.com", "STUNOnly": true},
                {"RegionID": 2, "HostName": "SECOND.EXAMPLE.COM", "DERPPort": 8443}
              ]
            },
            "1": {
              "RegionID": 1,
              "Nodes": [
                {"RegionID": 1, "HostName": "first.example.com", "DERPPort": 0},
                {"RegionID": 1, "HostName": "third.example.com"}
              ]
            }
          }
        }
        """
        let parsed = try DerpMapImporter.parse(data: Data(validJSON.utf8))
        precondition(parsed == [
            "derp://first.example.com:443",
            "derp://third.example.com:443",
            "derp://second.example.com:8443",
        ])

        // Merge deduplicates against implicit 443, trailing slash, and case differences.
        var existing: [NetworkProfile.PeerSetting] = [
            .init(uri: "derp://FIRST.EXAMPLE.COM/"),
            .init(uri: "tcp://public.easytier.top:11010"),
        ]
        let summary = DerpMapImporter.mergePeers(imported: parsed, into: &existing)
        precondition(summary.added == 2)
        precondition(summary.skipped == 1)
        precondition(existing.map(\.uri) == [
            "derp://FIRST.EXAMPLE.COM/",
            "tcp://public.easytier.top:11010",
            "derp://third.example.com:443",
            "derp://second.example.com:8443",
        ])

        // Empty regions / STUN-only map throws .noNodes.
        for emptyMap in [
            #"{"Regions":{}}"#,
            #"{"Regions":{"1":{"RegionID":1,"Nodes":[{"RegionID":1,"HostName":"stun.example.com","STUNOnly":true}]}}}"#,
        ] {
            var threwNoNodes = false
            do {
                _ = try DerpMapImporter.parse(data: Data(emptyMap.utf8))
            } catch DerpMapImportError.noNodes {
                threwNoNodes = true
            }
            precondition(threwNoNodes, emptyMap)
        }

        // Invalid maps throw .invalidMap.
        for badMap in [
            "{}",
            #"{"Regions":{"0":{"RegionID":0,"Nodes":[]}}}"#,
            #"{"Regions":{"1":{"RegionID":2,"Nodes":[]}}}"#,
            #"{"Regions":{"1":{"RegionID":1,"Nodes":[{"RegionID":2,"HostName":"a.example.com"}]}}}"#,
            #"{"Regions":{"1":{"RegionID":1,"Nodes":[{"RegionID":1,"HostName":"a.example.com","InsecureForTests":true}]}}}"#,
            #"{"Regions":{"1":{"RegionID":1,"Nodes":[{"RegionID":1,"HostName":"bad/host"}]}}}"#,
            #"{"Regions":{"1":{"RegionID":1,"Nodes":[{"RegionID":1,"HostName":"-bad.example.com"}]}}}"#,
        ] {
            var threwInvalidMap = false
            do {
                _ = try DerpMapImporter.parse(data: Data(badMap.utf8))
            } catch DerpMapImportError.invalidMap {
                threwInvalidMap = true
            }
            precondition(threwInvalidMap, badMap)
        }

        // Oversized payload throws .tooLarge.
        let oversized = Data(repeating: 0x20, count: DerpMapImporter.maxMapBytes + 1)
        var threwTooLarge = false
        do {
            _ = try DerpMapImporter.parse(data: oversized)
        } catch DerpMapImportError.tooLarge {
            threwTooLarge = true
        }
        precondition(threwTooLarge)

        // Source validation: valid HTTP(S) URLs and JSON vs rejected inputs.
        precondition(DerpMapImporter.validateSource("") == nil)
        precondition(DerpMapImporter.validateSource("https://relay.example.com/derpmap.json") == nil)
        precondition(DerpMapImporter.validateSource("http://127.0.0.1:8080/derpmap.json") == nil)
        precondition(DerpMapImporter.validateSource("https://relay.example.com:8443/derpmap.json?v=1") == nil)
        precondition(DerpMapImporter.validateSource(validJSON) == nil)
        precondition(DerpMapImporter.validateSource("{not-json") == .invalidMap)

        for invalidURL in [
            "ftp://relay.example.com/derpmap.json",
            "file:///tmp/derpmap.json",
            "derpmap.json",
            "https://user@example.com/map.json",
            "https://user:pass@example.com/map.json",
            "http://user@example.com/map.json",
            "https://example.com/map.json#frag",
            "http://example.com/map.json#frag",
            "https://example.com:0/map.json",
            "http://example.com:0/map.json",
            "https:///map.json",
            "http:///map.json",
        ] {
            precondition(DerpMapImporter.validateSource(invalidURL) == .invalidSource, invalidURL)
            precondition(DerpMapImporter.validateURL(invalidURL) == nil, invalidURL)
        }
    }

    private static func testDerpConfigValidation() throws {
        // DERP peer with secure mode disabled is allowed in draft prepareForUse() but rejected on connect.
        var disabledSecure = NetworkProfile()
        disabledSecure.peerConfigs = [.init(uri: "derp://relay.example.com:443")]
        disabledSecure.enableSecureMode = false
        precondition(disabledSecure.hasDerpPeer)
        precondition(disabledSecure.hasDerpValidationError)
        precondition(disabledSecure.isConnectionConfigurationIncomplete)
        try disabledSecure.prepareForUse()

        var threwRequiresSecure = false
        do {
            try disabledSecure.validateForConnection()
        } catch DerpConfigError.requiresSecureMode {
            threwRequiresSecure = true
        }
        precondition(threwRequiresSecure)

        // Enabling secure mode allows connecting with DERP peer.
        disabledSecure.enableSecureMode = true
        precondition(!disabledSecure.hasDerpValidationError)
        precondition(!disabledSecure.isConnectionConfigurationIncomplete)
        try disabledSecure.validateForConnection()

        // Credential mode with DERP peer is rejected.
        var credentialDerp = NetworkProfile()
        credentialDerp.peerConfigs = [.init(uri: "DERP://relay.example.com:443")]
        credentialDerp.enterCredentialMode()
        credentialDerp.updateCredentialSecret(NetworkProfile.generateCurve25519PrivateKey())

        var threwUnsupportedCredential = false
        do {
            try credentialDerp.validateForConnection()
        } catch DerpConfigError.unsupportedWithCredential {
            threwUnsupportedCredential = true
        }
        precondition(threwUnsupportedCredential)

        // DERP listener is rejected.
        var derpListener = NetworkProfile()
        derpListener.listenerURLs = [.init("derp://0.0.0.0:443")]
        precondition(derpListener.hasDerpListener)

        var threwUnsupportedListener = false
        do {
            try derpListener.validateForConnection()
        } catch DerpConfigError.unsupportedListener {
            threwUnsupportedListener = true
        }
        precondition(threwUnsupportedListener)

        // Draft normalization never throws on malformed keys, while canConnect / validateForConnection catches them.
        var badKeyDraft = NetworkProfile()
        badKeyDraft.enableSecureMode = true
        badKeyDraft.secureModeLocalPrivateKey = "not-base64!!!"
        badKeyDraft.normalizeForDraft()
        precondition(!badKeyDraft.canConnect)
        precondition(badKeyDraft.connectionValidationIssues.contains(.secureMode(.invalidPrivateKey)))

        // Disabled VPN portal ignores malformed hidden private key.
        var disabledPortal = NetworkProfile()
        disabledPortal.enableVPNPortal = false
        disabledPortal.vpnPortalWireguardPrivateKey = "corrupt-key"
        precondition(disabledPortal.canConnect)
        try disabledPortal.validateForConnection()

        // Enabled VPN portal validates private key and clients.
        var enabledBadPortal = disabledPortal
        enabledBadPortal.enableVPNPortal = true
        precondition(!enabledBadPortal.canConnect)
        precondition(enabledBadPortal.connectionValidationIssues.contains(.vpnPortalKey(.invalidPrivateKey)))
    }
}
