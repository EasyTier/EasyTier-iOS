import Foundation
import CryptoKit
import SwiftUI

enum SecureModeKeyError: LocalizedError, Equatable {
    case invalidPrivateKey
    case invalidPublicKey
    case publicKeyWithoutPrivateKey
    case publicKeyMismatch
    case missingCredentialSecret

    var errorDescription: String? {
        switch self {
        case .invalidPrivateKey:
            String(localized: "secure_mode_error.invalid_private_key")
        case .invalidPublicKey:
            String(localized: "secure_mode_error.invalid_public_key")
        case .publicKeyWithoutPrivateKey:
            String(localized: "secure_mode_error.public_key_without_private_key")
        case .publicKeyMismatch:
            String(localized: "secure_mode_error.public_key_mismatch")
        case .missingCredentialSecret:
            String(localized: "secure_mode_error.missing_credential_secret")
        }
    }
}

enum VPNPortalKeyError: LocalizedError, Equatable {
    case invalidPrivateKey

    var errorDescription: String? {
        switch self {
        case .invalidPrivateKey:
            String(localized: "vpn_portal_error.invalid_private_key")
        }
    }
}

enum PeerPublicKeyError: LocalizedError, Equatable {
    case invalid(peerURI: String)

    var errorDescription: String? {
        switch self {
        case .invalid(let peerURI):
            let peer = peerURI.isEmpty ? String(localized: "initial_node") : peerURI
            return String(
                format: String(localized: "peer_public_key_error.invalid"),
                peer
            )
        }
    }
}

enum DerpConfigError: LocalizedError, Equatable {
    case requiresSecureMode
    case unsupportedWithCredential
    case unsupportedListener

    var errorDescription: String? {
        switch self {
        case .requiresSecureMode:
            String(localized: "derp_error.requires_secure_mode")
        case .unsupportedWithCredential:
            String(localized: "derp_error.unsupported_with_credential")
        case .unsupportedListener:
            String(localized: "derp_error.unsupported_listener")
        }
    }
}

enum ProfileValidationIssue: LocalizedError, Equatable {
    case peerPublicKey(PeerPublicKeyError)
    case derp(DerpConfigError)
    case secureMode(SecureModeKeyError)
    case vpnPortalKey(VPNPortalKeyError)
    case vpnPortalClient(NetworkProfile.VPNPortalClientValidationError)

    var errorDescription: String? {
        switch self {
        case .peerPublicKey(let error):
            error.errorDescription
        case .derp(let error):
            error.errorDescription
        case .secureMode(let error):
            error.errorDescription
        case .vpnPortalKey(let error):
            error.errorDescription
        case .vpnPortalClient(let error):
            error.errorDescription
        }
    }
}

struct BoolFlag: Identifiable {
    let id = UUID()
    let keyPath: WritableKeyPath<NetworkProfile, Bool>
    let label: LocalizedStringKey
    let help: LocalizedStringKey?
}

nonisolated struct NetworkProfile: Identifiable, Equatable {
    struct PeerSetting: Identifiable, Equatable {
        var id = UUID()
        var uri: String = ""
        var peerPublicKey: String?
    }

    struct PortForwardSetting: Codable, Hashable, Identifiable {
        var id = UUID()
        var bindAddr: String = ""
        var bindPort: Int = 0
        var destAddr: String = ""
        var destPort: Int = 0
        var proto: String = "tcp"
        var comment: String = ""
    }

    struct CIDR: Codable, Hashable, Identifiable {
        var id = UUID()
        var ip: String = ""
        var length: String = ""

        var cidrString: String {
            if ip.isEmpty && length.isEmpty {
                ""
            } else {
                "\(ip)/\(length)"
            }
        }
    }

    struct ProxyCIDR: Codable, Hashable, Identifiable {
        var id = UUID()
        var cidr: String = ""
        var enableMapping: Bool = false
        var mappedCIDR: String = ""
        var length: String = ""
        var allow: [String]? = nil

        var cidrString: String {
            if cidr.isEmpty || length.isEmpty {
                ""
            } else {
                "\(cidr)/\(length)"
            }
        }

        var mappedCIDRString: String {
            if mappedCIDR.isEmpty && length.isEmpty {
                ""
            } else {
                "\(mappedCIDR)/\(length)"
            }
        }
    }

    enum VPNPortalClientValidationError: LocalizedError, Equatable {
        case emptyName
        case invalidName
        case duplicateName
        case invalidVirtualIP
        case unusableVirtualIP
        case duplicateVirtualIP
        case conflictsWithHostIP

        var errorDescription: String? {
            switch self {
            case .emptyName, .invalidName:
                String(localized: "vpn_portal_invalid_client_name")
            case .duplicateName:
                String(localized: "vpn_portal_duplicate_client")
            case .invalidVirtualIP:
                String(localized: "vpn_portal_invalid_virtual_ip")
            case .unusableVirtualIP:
                String(localized: "vpn_portal_unusable_virtual_ip")
            case .duplicateVirtualIP:
                String(localized: "vpn_portal_duplicate_virtual_ip")
            case .conflictsWithHostIP:
                String(localized: "vpn_portal_host_ip_conflict")
            }
        }
    }

    struct VPNPortalClient: Codable, Hashable, Identifiable {
        var id = UUID()
        var name: String = ""
        var virtualIP: CIDR = CIDR(ip: "", length: "24")
        var groups: [String] = []

        static func isValidClientName(_ raw: String) -> Bool {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let bytes = Array(name.utf8)
            guard !bytes.isEmpty, bytes.count <= 63 else { return false }
            let isAlnum: (UInt8) -> Bool = { byte in
                (byte >= 0x30 && byte <= 0x39)
                    || (byte >= 0x41 && byte <= 0x5A)
                    || (byte >= 0x61 && byte <= 0x7A)
            }
            guard let first = bytes.first, let last = bytes.last,
                  isAlnum(first), isAlnum(last) else {
                return false
            }
            return bytes.allSatisfy { isAlnum($0) || $0 == 0x2D }
        }

        static func parseIPv4Address(_ raw: String) -> UInt32? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4 else { return nil }
            var address: UInt32 = 0
            for part in parts {
                guard !part.isEmpty, part.count <= 3,
                      part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
                    return nil
                }
                if part.count > 1 && part.first == "0" {
                    return nil
                }
                guard let octet = UInt8(part) else { return nil }
                address = (address << 8) | UInt32(octet)
            }
            return address
        }

        static func parseIPv4PrefixLength(_ raw: String) -> UInt8? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 2,
                  trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
                return nil
            }
            if trimmed.count > 1 && trimmed.first == "0" {
                return nil
            }
            guard let prefix = UInt8(trimmed), prefix <= 32 else { return nil }
            return prefix
        }

        static func parseIPv4CIDR(ip: String, length: String) -> (address: UInt32, prefixLength: UInt8)? {
            guard let address = parseIPv4Address(ip),
                  let prefixLength = parseIPv4PrefixLength(length) else {
                return nil
            }
            return (address, prefixLength)
        }

        static func isUsableHostIPv4(address: UInt32, prefixLength: UInt8) -> Bool {
            if prefixLength >= 31 {
                return false
            }
            if prefixLength == 0 {
                return address != 0 && address != UInt32.max
            }
            let mask = UInt32.max << (32 - UInt32(prefixLength))
            let first = address & mask
            let last = first | ~mask
            return address != first && address != last
        }

        func validate(
            existingNames: Set<String>,
            existingIPv4Addresses: Set<UInt32>,
            hostStaticIPv4: UInt32? = nil
        ) -> VPNPortalClientValidationError? {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                return .emptyName
            }
            guard Self.isValidClientName(trimmedName) else {
                return .invalidName
            }
            guard !existingNames.contains(trimmedName) else {
                return .duplicateName
            }
            guard let parsed = Self.parseIPv4CIDR(ip: virtualIP.ip, length: virtualIP.length) else {
                return .invalidVirtualIP
            }
            guard Self.isUsableHostIPv4(address: parsed.address, prefixLength: parsed.prefixLength) else {
                return .unusableVirtualIP
            }
            guard !existingIPv4Addresses.contains(parsed.address) else {
                return .duplicateVirtualIP
            }
            if hostStaticIPv4 == parsed.address {
                return .conflictsWithHostIP
            }
            return nil
        }
    }

    var id: UUID
    var networkName: String = "easytier"
    var dhcp: Bool = true
    var dhcpIPv4CIDR: String = ""
    var virtualIPv4: CIDR = CIDR(ip: "10.126.126.1", length: "24")
    var dhcpv6: Bool = false
    var dhcpIPv6CIDR: String = ""
    var hostname: String = ""
    var networkSecret: String = ""

    var useCredential: Bool = false
    var credentialSecret: String = ""

    var enableSecureMode: Bool = false
    var secureModeLocalPrivateKey: String = ""
    var secureModeLocalPublicKey: String = ""

    var peerConfigs: [PeerSetting] = []

    var proxyCIDRs: [ProxyCIDR] = []

    var enableVPNPortal: Bool = false
    var vpnPortalWireguardListen: String = "0.0.0.0:22022"
    var vpnPortalWireguardPrivateKey: String = ""
    var vpnPortalClients: [VPNPortalClient] = []

    var listenerURLs: [TextItem] = []
    var latencyFirst: Bool = false

    var useSmoltcp: Bool = false
    var disableIPv6: Bool = false
    var ipv6PublicAddrAuto: Bool = false
    var enableKCPProxy: Bool = false
    var disableKCPInput: Bool = false
    var enableQUICProxy: Bool = false
    var disableQUICInput: Bool = false
    var disableP2P: Bool = false
    var p2pOnly: Bool = false
    var lazyP2P: Bool = false
    var bindDevice: Bool = true
    var noTUN: Bool = false
    var enableExitNode: Bool = false
    var relayAllPeerRPC: Bool = false
    var needP2P: Bool = false
    var multiThread: Bool = true
    var proxyForwardBySystem: Bool = false
    var disableEncryption: Bool = false
    var disableTCPHolePunching: Bool = false
    var disableUDPHolePunching: Bool = false
    var disableUPNP: Bool = false
    var disableSymHolePunching: Bool = false
    var disableRelayData: Bool = false
    var preferPeerRelay: Bool = false
    var enableUDPFEC: Bool = false
    var enableUDPFECKCP: Bool = false
    var enableUDPFECQUIC: Bool = false
    var dataCompressAlgo: NetworkConfig.CompressionAlgorithm = .none
    var encryptionAlgorithm: String = NetworkConfig.EncryptionAlgorithmOption.aesGcm.rawValue

    var enableRelayNetworkWhitelist: Bool = false
    var relayNetworkWhitelist: [TextItem] = []

    var enableManualRoutes: Bool = false
    var routes: [CIDR] = []

    var portForwards: [PortForwardSetting] = []

    var acl: ACLConfig? = nil

    var exitNodes: [TextItem] = []

    var enableSocks5: Bool = false
    var socks5Port: Int = 1080

    var mtu: Int? = nil
    var mappedListeners: [TextItem] = []

    var enableMagicDNS: Bool = false
    var magicDNSTLD: String = "et.net."
    var dnsZones: [NetworkConfig.DNSConfig.Zone] = []

    var enablePrivateMode: Bool = false
    var enableOverrideDNS: Bool = false
    var overrideDNS: [TextItem] = []

    var instanceRecvBpsLimit: UInt64? = nil

    var baseConfig: AlwaysEqual<NetworkConfig?> = .init(nil)

    init(id: UUID = UUID()) {
        self.id = id
    }

    init(from config: NetworkConfig) {
        let id = config.instanceId.flatMap(UUID.init(uuidString:)) ?? UUID()
        var profile = NetworkProfile(id: id)
        profile.baseConfig = .init(config)

        if let hostname = config.hostname, !hostname.isEmpty {
            profile.hostname = hostname
        }
        profile.networkName = config.networkIdentity?.networkName ?? config.instanceName ?? profile.networkName

        let rawSecret = config.networkIdentity?.networkSecret ?? ""
        if config.secureMode?.enabled == true && rawSecret.isEmpty {
            profile.useCredential = true
            profile.enableSecureMode = true
            profile.credentialSecret = config.secureMode?.localPrivateKey ?? ""
            profile.secureModeLocalPublicKey = config.secureMode?.localPublicKey ?? ""
            try? profile.prepareSecureModeKeys(requireCredentialSecret: false)
        } else {
            profile.useCredential = false
            profile.networkSecret = rawSecret
            if let secureMode = config.secureMode {
                profile.enableSecureMode = secureMode.enabled
                profile.secureModeLocalPrivateKey = secureMode.localPrivateKey ?? ""
                profile.secureModeLocalPublicKey = secureMode.localPublicKey ?? ""
                try? profile.prepareSecureModeKeys(requireCredentialSecret: false)
            }
        }

        if let dhcp = config.dhcp {
            profile.dhcp = dhcp.isEnabled
            profile.dhcpIPv4CIDR = dhcp.cidrValue ?? ""
        }
        if let ipv4 = config.ipv4 {
            let parsed = NetworkConfig.splitCIDR(ipv4, defaultLength: profile.virtualIPv4.length)
            profile.virtualIPv4 = .init(ip: parsed.ip, length: parsed.length)
            profile.dhcp = false
        }
        if let dhcpv6 = config.dhcpv6 {
            profile.dhcpv6 = dhcpv6.isEnabled
            profile.dhcpIPv6CIDR = dhcpv6.cidrValue ?? ""
        }

        if let peer = config.peer, !peer.isEmpty {
            profile.peerConfigs = peer.map {
                .init(uri: $0.uri, peerPublicKey: $0.peerPublicKey)
            }
        } else {
            profile.peerConfigs = []
        }

        if let listeners = config.listeners {
            profile.listenerURLs = listeners.map { .init($0) }
        } else {
            profile.listenerURLs = []
        }

        if let proxyNetwork = config.proxyNetwork, !proxyNetwork.isEmpty {
            profile.proxyCIDRs = proxyNetwork.map { item in
                let parsed = NetworkConfig.splitCIDR(item.cidr, defaultLength: "32")
                var entry = NetworkProfile.ProxyCIDR(
                    cidr: parsed.ip,
                    enableMapping: false,
                    mappedCIDR: "",
                    length: parsed.length,
                    allow: item.allow
                )
                if let mappedCIDR = item.mappedCIDR, !mappedCIDR.isEmpty {
                    let mapped = NetworkConfig.splitCIDR(mappedCIDR, defaultLength: parsed.length)
                    entry.enableMapping = true
                    entry.mappedCIDR = mapped.ip
                    entry.length = mapped.length
                }
                return entry
            }
        }

        if let portForward = config.portForward, !portForward.isEmpty {
            profile.portForwards = portForward.compactMap { item in
                let bind = NetworkConfig.splitHostPort(item.bindAddr)
                let dest = NetworkConfig.splitHostPort(item.dstAddr)
                guard let bindPort = bind.port, let destPort = dest.port else {
                    return nil
                }
                return NetworkProfile.PortForwardSetting(
                    bindAddr: bind.host,
                    bindPort: bindPort,
                    destAddr: dest.host,
                    destPort: destPort,
                    proto: item.proto,
                    comment: item.comment ?? ""
                )
            }
        }

        profile.acl = config.acl

        if let vpnPortalConfig = config.vpnPortalConfig {
            profile.enableVPNPortal = vpnPortalConfig.enabled ?? true
            profile.vpnPortalWireguardListen = vpnPortalConfig.wireguardListen
            profile.vpnPortalWireguardPrivateKey = vpnPortalConfig.wireguardPrivateKey ?? ""
            profile.vpnPortalClients = (vpnPortalConfig.clients ?? []).map { client in
                let parsed = NetworkConfig.splitCIDR(client.virtualIP, defaultLength: "24")
                return VPNPortalClient(
                    name: client.name,
                    virtualIP: CIDR(ip: parsed.ip, length: parsed.length),
                    groups: client.groups ?? []
                )
            }
        }

        if let domain = config.dns?.domain, !domain.isEmpty {
            profile.magicDNSTLD = domain
        } else if let tldDNSZone = config.flags?.tldDNSZone, !tldDNSZone.isEmpty {
            profile.magicDNSTLD = tldDNSZone
        }
        if let zones = config.dns?.zone {
            profile.dnsZones = zones
        }

        if let routes = config.routes {
            profile.enableManualRoutes = true
            profile.routes = routes.map { item in
                let parsed = NetworkConfig.splitCIDR(item, defaultLength: "32")
                return .init(ip: parsed.ip, length: parsed.length)
            }
        }

        if let overrideDNS = config.overrideDNS {
            profile.enableOverrideDNS = true
            profile.overrideDNS = overrideDNS.map { .init($0) }
        }

        if let exitNodes = config.exitNodes {
            profile.exitNodes = exitNodes.map { .init($0) }
        }

        if let socks5Proxy = config.socks5Proxy, let port = NetworkConfig.parseSocks5Port(socks5Proxy) {
            profile.enableSocks5 = true
            profile.socks5Port = port
        }

        if let mappedListeners = config.mappedListeners {
            profile.mappedListeners = mappedListeners.map { .init($0) }
        }

        if let ipv6PublicAddrAuto = config.ipv6PublicAddrAuto {
            profile.ipv6PublicAddrAuto = ipv6PublicAddrAuto
        }

        if let flags = config.flags {
            if let mtu = flags.mtu {
                profile.mtu = mtu
            }
            if let latencyFirst = flags.latencyFirst {
                profile.latencyFirst = latencyFirst
            }
            if let enableExitNode = flags.enableExitNode {
                profile.enableExitNode = enableExitNode
            }
            if let noTUN = flags.noTUN {
                profile.noTUN = noTUN
            }
            if let useSmoltcp = flags.useSmoltcp {
                profile.useSmoltcp = useSmoltcp
            }
            if let disableP2P = flags.disableP2P {
                profile.disableP2P = disableP2P
            }
            if let relayAllPeerRPC = flags.relayAllPeerRPC {
                profile.relayAllPeerRPC = relayAllPeerRPC
            }
            if let disableTCPHolePunching = flags.disableTCPHolePunching {
                profile.disableTCPHolePunching = disableTCPHolePunching
            }
            if let disableUDPHolePunching = flags.disableUDPHolePunching {
                profile.disableUDPHolePunching = disableUDPHolePunching
            }
            if let multiThread = flags.multiThread {
                profile.multiThread = multiThread
            }
            if let bindDevice = flags.bindDevice {
                profile.bindDevice = bindDevice
            }
            if let enableKCPProxy = flags.enableKCPProxy {
                profile.enableKCPProxy = enableKCPProxy
            }
            if let disableKCPInput = flags.disableKCPInput {
                profile.disableKCPInput = disableKCPInput
            }
            if let proxyForwardBySystem = flags.proxyForwardBySystem {
                profile.proxyForwardBySystem = proxyForwardBySystem
            }
            if let enableQUICProxy = flags.enableQUICProxy {
                profile.enableQUICProxy = enableQUICProxy
            }
            if let disableQUICInput = flags.disableQUICInput {
                profile.disableQUICInput = disableQUICInput
            }
            if let disableUPNP = flags.disableUPNP {
                profile.disableUPNP = disableUPNP
            }
            if let disableSymHolePunching = flags.disableSymHolePunching {
                profile.disableSymHolePunching = disableSymHolePunching
            }
            if let p2pOnly = flags.p2pOnly {
                profile.p2pOnly = p2pOnly
            }
            if let lazyP2P = flags.lazyP2P {
                profile.lazyP2P = lazyP2P
            }
            if let needP2P = flags.needP2P {
                profile.needP2P = needP2P
            }
            if let disableRelayData = flags.disableRelayData {
                profile.disableRelayData = disableRelayData
            }
            if let preferPeerRelay = flags.preferPeerRelay {
                profile.preferPeerRelay = preferPeerRelay
            }
            if let enableUDPFEC = flags.enableUDPFEC {
                profile.enableUDPFEC = enableUDPFEC
            }
            if let enableUDPFECKCP = flags.enableUDPFECKCP {
                profile.enableUDPFECKCP = enableUDPFECKCP
            }
            if let enableUDPFECQUIC = flags.enableUDPFECQUIC {
                profile.enableUDPFECQUIC = enableUDPFECQUIC
            }
            if let enableIPv6 = flags.enableIPv6 {
                profile.disableIPv6 = !enableIPv6
            }
            if let enableEncryption = flags.enableEncryption {
                profile.disableEncryption = !enableEncryption
            }
            if let encryptionAlgorithm = flags.encryptionAlgorithm {
                profile.encryptionAlgorithm = NetworkConfig.EncryptionAlgorithmOption.normalize(encryptionAlgorithm)
            }
            if let relayNetworkWhitelist = flags.relayNetworkWhitelist {
                let items = relayNetworkWhitelist
                    .split { $0 == " " || $0 == "\n" || $0 == "\t" }
                    .map { String($0) }
                profile.enableRelayNetworkWhitelist = !items.isEmpty
                profile.relayNetworkWhitelist = items.map { .init($0) }
            }
            if let acceptDNS = flags.acceptDNS {
                profile.enableMagicDNS = acceptDNS
            }
            if let privateMode = flags.privateMode {
                profile.enablePrivateMode = privateMode
            }
            if let dataCompressAlgo = flags.dataCompressAlgo {
                profile.dataCompressAlgo = dataCompressAlgo
            }
            if let instanceRecvBpsLimit = flags.instanceRecvBpsLimit,
               instanceRecvBpsLimit > 0,
               instanceRecvBpsLimit < UInt64.max {
                profile.instanceRecvBpsLimit = instanceRecvBpsLimit
            }
        }
        self = profile
    }

    func toConfig() -> NetworkConfig {
        var config = self.baseConfig.value ?? .init(id: id, name: networkName)
        config.apply(from: self)
        return config
    }

    static func generateCurve25519PrivateKey() -> String {
        Curve25519.KeyAgreement.PrivateKey().rawRepresentation.base64EncodedString()
    }

    var isCredentialIncomplete: Bool {
        useCredential && credentialSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var effectiveMagicDNSDomains: [String] {
        var seen = Set<String>()
        var domains: [String] = []

        func appendNormalized(_ raw: String) {
            var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while normalized.hasSuffix(".") {
                normalized.removeLast()
            }
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return }
            domains.append(normalized)
        }

        let trimmedPrimary = magicDNSTLD.trimmingCharacters(in: .whitespacesAndNewlines)
        appendNormalized(trimmedPrimary.isEmpty ? "et.net" : trimmedPrimary)
        for zone in dnsZones {
            appendNormalized(zone.origin)
        }
        return domains
    }

    static func normalizedPeerPublicKey(_ value: String?, peerURI: String) throws -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let decoded = Data(base64Encoded: trimmed), decoded.count == 32 else {
            throw PeerPublicKeyError.invalid(peerURI: peerURI)
        }
        return decoded.base64EncodedString()
    }

    mutating func ensureVPNPortalPrivateKey() {
        if vpnPortalWireguardPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            vpnPortalWireguardPrivateKey = Self.generateCurve25519PrivateKey()
        }
    }

    /// Best-effort normalization for draft editing and persistence.
    /// Never throws on incomplete or malformed user input.
    mutating func normalizeForDraft() {
        for index in peerConfigs.indices {
            if let normalized = try? Self.normalizedPeerPublicKey(
                peerConfigs[index].peerPublicKey,
                peerURI: peerConfigs[index].uri
            ) {
                peerConfigs[index].peerPublicKey = normalized
            }
        }
        try? prepareSecureModeKeys(requireCredentialSecret: false)
        try? prepareVPNPortalKeys()
    }

    mutating func prepareForUse() throws {
        for index in peerConfigs.indices {
            peerConfigs[index].peerPublicKey = try Self.normalizedPeerPublicKey(
                peerConfigs[index].peerPublicKey,
                peerURI: peerConfigs[index].uri
            )
        }
        try prepareSecureModeKeys(requireCredentialSecret: false)
        try prepareVPNPortalKeys()
    }

    static func isDerpURL(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix("derp://")
    }

    var hasDerpPeer: Bool {
        peerConfigs.contains { Self.isDerpURL($0.uri) }
    }

    var hasDerpListener: Bool {
        listenerURLs.contains { Self.isDerpURL($0.text) }
    }

    func validateDerpConfig() throws {
        if hasDerpListener {
            throw DerpConfigError.unsupportedListener
        }
        guard hasDerpPeer else { return }
        if useCredential {
            throw DerpConfigError.unsupportedWithCredential
        }
        if !enableSecureMode {
            throw DerpConfigError.requiresSecureMode
        }
    }

    var hasDerpValidationError: Bool {
        do {
            try validateDerpConfig()
            return false
        } catch {
            return true
        }
    }

    var connectionValidationIssues: [ProfileValidationIssue] {
        var issues: [ProfileValidationIssue] = []

        for peer in peerConfigs {
            do {
                _ = try Self.normalizedPeerPublicKey(peer.peerPublicKey, peerURI: peer.uri)
            } catch let error as PeerPublicKeyError {
                issues.append(.peerPublicKey(error))
            } catch {}
        }

        do {
            try validateDerpConfig()
        } catch let error as DerpConfigError {
            issues.append(.derp(error))
        } catch {}

        var secureCopy = self
        do {
            try secureCopy.prepareSecureModeKeys(requireCredentialSecret: true)
        } catch let error as SecureModeKeyError {
            issues.append(.secureMode(error))
        } catch {}

        if enableVPNPortal {
            var portalCopy = self
            do {
                try portalCopy.prepareVPNPortalKeys()
            } catch let error as VPNPortalKeyError {
                issues.append(.vpnPortalKey(error))
            } catch {}

            let hostStaticIPv4: UInt32? = dhcp ? nil : VPNPortalClient.parseIPv4Address(virtualIPv4.ip)
            var seenNames = Set<String>()
            var seenIPs = Set<UInt32>()
            for client in vpnPortalClients {
                if let error = client.validate(
                    existingNames: seenNames,
                    existingIPv4Addresses: seenIPs,
                    hostStaticIPv4: hostStaticIPv4
                ) {
                    issues.append(.vpnPortalClient(error))
                }
                let trimmedName = client.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedName.isEmpty {
                    seenNames.insert(trimmedName)
                }
                if let parsed = VPNPortalClient.parseIPv4CIDR(ip: client.virtualIP.ip, length: client.virtualIP.length) {
                    seenIPs.insert(parsed.address)
                }
            }
        }

        return issues
    }

    var canConnect: Bool {
        connectionValidationIssues.isEmpty
    }

    var isConnectionConfigurationIncomplete: Bool {
        !canConnect
    }

    mutating func validateForConnection() throws {
        try prepareForUse()
        try validateDerpConfig()
        try prepareSecureModeKeys(requireCredentialSecret: true)
        if enableVPNPortal {
            let hostStaticIPv4: UInt32? = dhcp ? nil : VPNPortalClient.parseIPv4Address(virtualIPv4.ip)
            var seenNames = Set<String>()
            var seenIPs = Set<UInt32>()
            for client in vpnPortalClients {
                if let error = client.validate(
                    existingNames: seenNames,
                    existingIPv4Addresses: seenIPs,
                    hostStaticIPv4: hostStaticIPv4
                ) {
                    throw error
                }
                let trimmedName = client.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedName.isEmpty {
                    seenNames.insert(trimmedName)
                }
                if let parsed = VPNPortalClient.parseIPv4CIDR(ip: client.virtualIP.ip, length: client.virtualIP.length) {
                    seenIPs.insert(parsed.address)
                }
            }
        }
    }

    mutating func updateSecureModePrivateKey(_ value: String) {
        secureModeLocalPrivateKey = value
        secureModeLocalPublicKey = ""

        guard enableSecureMode, !useCredential, !value.isEmpty else { return }
        try? prepareSecureModeKeys(requireCredentialSecret: false)
    }

    mutating func updateCredentialSecret(_ value: String) {
        credentialSecret = value
        secureModeLocalPublicKey = ""

        guard useCredential, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try? prepareSecureModeKeys(requireCredentialSecret: false)
    }

    mutating func enterCredentialMode() {
        useCredential = true
        enableSecureMode = true
        try? prepareSecureModeKeys(requireCredentialSecret: false)
    }

    mutating func exitCredentialMode() {
        useCredential = false
        credentialSecret = ""
        secureModeLocalPublicKey = ""
        if secureModeLocalPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            enableSecureMode = false
        } else {
            try? prepareSecureModeKeys(requireCredentialSecret: false)
        }
    }

    mutating func prepareSecureModeKeys(requireCredentialSecret: Bool = false) throws {
        if useCredential {
            let trimmed = credentialSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                secureModeLocalPublicKey = ""
                if requireCredentialSecret {
                    throw SecureModeKeyError.missingCredentialSecret
                }
                return
            }
            guard let rawPrivateKey = Data(base64Encoded: trimmed) else {
                throw SecureModeKeyError.invalidPrivateKey
            }
            let privateKey: Curve25519.KeyAgreement.PrivateKey
            do {
                privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey)
            } catch {
                throw SecureModeKeyError.invalidPrivateKey
            }
            credentialSecret = privateKey.rawRepresentation.base64EncodedString()
            secureModeLocalPublicKey = privateKey.publicKey.rawRepresentation.base64EncodedString()
            return
        }

        guard enableSecureMode else { return }

        let privateKey: Curve25519.KeyAgreement.PrivateKey
        if secureModeLocalPrivateKey.isEmpty {
            guard secureModeLocalPublicKey.isEmpty else {
                throw SecureModeKeyError.publicKeyWithoutPrivateKey
            }
            privateKey = Curve25519.KeyAgreement.PrivateKey()
            secureModeLocalPrivateKey = privateKey.rawRepresentation.base64EncodedString()
        } else {
            let encodedPrivateKey = secureModeLocalPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawPrivateKey = Data(base64Encoded: encodedPrivateKey) else {
                throw SecureModeKeyError.invalidPrivateKey
            }
            do {
                privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey)
            } catch {
                throw SecureModeKeyError.invalidPrivateKey
            }
            secureModeLocalPrivateKey = privateKey.rawRepresentation.base64EncodedString()
        }

        let derivedPublicKey = privateKey.publicKey.rawRepresentation
        if secureModeLocalPublicKey.isEmpty {
            secureModeLocalPublicKey = derivedPublicKey.base64EncodedString()
            return
        }

        let encodedPublicKey = secureModeLocalPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawPublicKey = Data(base64Encoded: encodedPublicKey) else {
            throw SecureModeKeyError.invalidPublicKey
        }
        do {
            _ = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: rawPublicKey)
        } catch {
            throw SecureModeKeyError.invalidPublicKey
        }
        guard rawPublicKey == derivedPublicKey else {
            throw SecureModeKeyError.publicKeyMismatch
        }
        secureModeLocalPublicKey = derivedPublicKey.base64EncodedString()
    }

    mutating func prepareVPNPortalKeys() throws {
        guard enableVPNPortal else { return }
        let trimmed = vpnPortalWireguardPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            vpnPortalWireguardPrivateKey = Self.generateCurve25519PrivateKey()
            return
        }
        guard let rawPrivateKey = Data(base64Encoded: trimmed) else {
            throw VPNPortalKeyError.invalidPrivateKey
        }
        do {
            let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey)
            vpnPortalWireguardPrivateKey = key.rawRepresentation.base64EncodedString()
        } catch {
            throw VPNPortalKeyError.invalidPrivateKey
        }
    }

    @MainActor static let boolFlags: [BoolFlag] = [
        .init(
            keyPath: \.latencyFirst,
            label: "use_latency_first",
            help: "latency_first_help"
        ),
        .init(
            keyPath: \.useSmoltcp,
            label: "use_smoltcp",
            help: "use_smoltcp_help"
        ),
        .init(
            keyPath: \.disableIPv6,
            label: "disable_ipv6",
            help: "disable_ipv6_help"
        ),
        .init(
            keyPath: \.ipv6PublicAddrAuto,
            label: "ipv6_public_addr_auto",
            help: "ipv6_public_addr_auto_help"
        ),
        .init(
            keyPath: \.enableKCPProxy,
            label: "enable_kcp_proxy",
            help: "enable_kcp_proxy_help"
        ),
        .init(
            keyPath: \.disableKCPInput,
            label: "disable_kcp_input",
            help: "disable_kcp_input_help"
        ),
        .init(
            keyPath: \.enableQUICProxy,
            label: "enable_quic_proxy",
            help: "enable_quic_proxy_help"
        ),
        .init(
            keyPath: \.disableQUICInput,
            label: "disable_quic_input",
            help: "disable_quic_input_help"
        ),
        .init(
            keyPath: \.disableP2P,
            label: "disable_p2p",
            help: "disable_p2p_help"
        ),
        .init(
            keyPath: \.p2pOnly,
            label: "p2p_only",
            help: "p2p_only_help"
        ),
        .init(
            keyPath: \.lazyP2P,
            label: "lazy_p2p",
            help: "lazy_p2p_help"
        ),
        .init(
            keyPath: \.bindDevice,
            label: "bind_device",
            help: "bind_device_help"
        ),
        .init(
            keyPath: \.noTUN,
            label: "no_tun",
            help: "no_tun_help"
        ),
        .init(
            keyPath: \.enableExitNode,
            label: "enable_exit_node",
            help: "enable_exit_node_help"
        ),
        .init(
            keyPath: \.relayAllPeerRPC,
            label: "relay_all_peer_rpc",
            help: "relay_all_peer_rpc_help"
        ),
        .init(
            keyPath: \.needP2P,
            label: "need_p2p",
            help: "need_p2p_help"
        ),
        .init(
            keyPath: \.multiThread,
            label: "multi_thread",
            help: "multi_thread_help"
        ),
        .init(
            keyPath: \.proxyForwardBySystem,
            label: "proxy_forward_by_system",
            help: "proxy_forward_by_system_help"
        ),
        .init(
            keyPath: \.disableEncryption,
            label: "disable_encryption",
            help: "disable_encryption_help"
        ),
        .init(
            keyPath: \.disableTCPHolePunching,
            label: "disable_tcp_hole_punching",
            help: "disable_tcp_hole_punching_help"
        ),
        .init(
            keyPath: \.disableUDPHolePunching,
            label: "disable_udp_hole_punching",
            help: "disable_udp_hole_punching_help"
        ),
        .init(
            keyPath: \.disableUPNP,
            label: "disable_upnp",
            help: "disable_upnp_help"
        ),
        .init(
            keyPath: \.disableSymHolePunching,
            label: "disable_sym_hole_punching",
            help: "disable_sym_hole_punching_help"
        ),
        .init(
            keyPath: \.enablePrivateMode,
            label: "enable_private_mode",
            help: "enable_private_mode_help"
        ),
        .init(
            keyPath: \.disableRelayData,
            label: "disable_relay_data",
            help: "disable_relay_data_help"
        ),
        .init(
            keyPath: \.preferPeerRelay,
            label: "prefer_peer_relay",
            help: "prefer_peer_relay_help"
        ),
        .init(
            keyPath: \.enableUDPFEC,
            label: "enable_udp_fec",
            help: "enable_udp_fec_help"
        ),
        .init(
            keyPath: \.enableUDPFECKCP,
            label: "enable_udp_fec_kcp",
            help: "enable_udp_fec_kcp_help"
        ),
        .init(
            keyPath: \.enableUDPFECQUIC,
            label: "enable_udp_fec_quic",
            help: "enable_udp_fec_quic_help"
        ),
    ]
}

nonisolated struct AlwaysEqual<T>: Equatable {
    var value: T

    static func == (lhs: AlwaysEqual<T>, rhs: AlwaysEqual<T>) -> Bool {
        true
    }

    init(_ value: T) {
        self.value = value
    }
}
