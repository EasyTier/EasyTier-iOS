import Foundation

nonisolated struct NetworkConfig: Codable {
    enum DHCPConfig: Codable, Equatable {
        case enabled(Bool)
        case cidr(String)

        var isEnabled: Bool {
            switch self {
            case .enabled(let value): value
            case .cidr: true
            }
        }

        var cidrValue: String? {
            switch self {
            case .enabled: nil
            case .cidr(let value): value
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Bool.self) {
                self = .enabled(value)
                return
            }
            let value = try container.decode(String.self)
            self = .cidr(value)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .enabled(let value):
                try container.encode(value)
            case .cidr(let value):
                try container.encode(value)
            }
        }
    }

    enum CompressionAlgorithm: String, Codable, CaseIterable, Identifiable, Equatable {
        case none = "None"
        case zstd = "Zstd"
        case lzo = "Lzo"

        var id: String { rawValue }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let raw = try? container.decode(Int.self) {
                switch raw {
                case 1: self = .none
                case 2: self = .zstd
                case 3: self = .lzo
                default:
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "Unknown CompressionAlgorithm value: \(raw)"
                    )
                }
                return
            }
            let name = try container.decode(String.self)
            switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "none": self = .none
            case "zstd": self = .zstd
            case "lzo": self = .lzo
            default:
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown CompressionAlgorithm name: \(name)"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    enum EncryptionAlgorithmOption: String, CaseIterable, Identifiable, Equatable {
        case aesGcm = "aes-gcm"
        case aes256Gcm = "aes-256-gcm"
        case chacha20 = "chacha20"
        case xor = "xor"

        var id: String { rawValue }

        static func normalize(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return Self.aesGcm.rawValue }
            switch trimmed.lowercased() {
            case "aes-gcm", "openssl-aes-gcm":
                return Self.aesGcm.rawValue
            case "aes-256-gcm", "openssl-aes-256-gcm":
                return Self.aes256Gcm.rawValue
            case "chacha20", "chacha20-poly1305", "openssl-chacha20":
                return Self.chacha20.rawValue
            case "xor":
                return Self.xor.rawValue
            default:
                return trimmed
            }
        }
    }

    enum ConfigSource: String, Codable, Equatable {
        case user
        case web

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "user":
                self = .user
            case "web", "webhook":
                self = .web
            default:
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown config source: \(raw)"
                )
            }
        }
    }

    enum DNSRecordType: String, Codable, CaseIterable, Identifiable, Equatable {
        case unspecified = "DNS_RECORD_TYPE_UNSPECIFIED"
        case a = "A"
        case ns = "NS"
        case cname = "CNAME"
        case soa = "SOA"
        case ptr = "PTR"
        case hinfo = "HINFO"
        case mx = "MX"
        case txt = "TXT"
        case aaaa = "AAAA"
        case srv = "SRV"
        case naptr = "NAPTR"
        case cert = "CERT"
        case sshfp = "SSHFP"
        case tlsa = "TLSA"
        case openpgpkey = "OPENPGPKEY"
        case csync = "CSYNC"
        case svcb = "SVCB"
        case https = "HTTPS"
        case caa = "CAA"
        case aname = "ANAME"

        var id: String { rawValue }

        static let configurableCases: [DNSRecordType] = [
            .a, .aaaa, .cname, .txt, .srv, .mx, .ptr, .ns, .soa,
            .caa, .svcb, .https, .aname, .hinfo, .naptr, .cert,
            .sshfp, .tlsa, .csync, .openpgpkey,
        ]

        private static let byProtoNumber: [Int: DNSRecordType] = [
            0: .unspecified,
            1: .a,
            2: .ns,
            5: .cname,
            6: .soa,
            12: .ptr,
            13: .hinfo,
            15: .mx,
            16: .txt,
            28: .aaaa,
            33: .srv,
            35: .naptr,
            37: .cert,
            44: .sshfp,
            52: .tlsa,
            61: .openpgpkey,
            62: .csync,
            64: .svcb,
            65: .https,
            257: .caa,
            65305: .aname,
        ]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int.self) {
                guard let value = Self.byProtoNumber[number] else {
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "Unknown DNSRecordType number: \(number)"
                    )
                }
                self = value
                return
            }
            let raw = try container.decode(String.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            if raw == "UNSPECIFIED" {
                self = .unspecified
                return
            }
            guard let value = Self(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown DNSRecordType name: \(raw)"
                )
            }
            self = value
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    struct DNSConfig: Codable, Equatable {
        struct Zone: Codable, Equatable, Identifiable {
            var id = UUID()
            var origin: String
            var ttl: UInt32?
            var records: [Record]?

            enum CodingKeys: String, CodingKey {
                case origin
                case ttl
                case records
            }

            init(id: UUID = UUID(), origin: String = "", ttl: UInt32? = nil, records: [Record]? = nil) {
                self.id = id
                self.origin = origin
                self.ttl = ttl
                self.records = records
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = UUID()
                origin = try container.decodeIfPresent(String.self, forKey: .origin) ?? ""
                ttl = try container.decodeFlexibleUInt32(forKey: .ttl)
                records = try container.decodeIfPresent([Record].self, forKey: .records)
            }
        }

        struct Record: Codable, Equatable, Identifiable {
            var id = UUID()
            var name: String
            var type: DNSRecordType
            var ttl: UInt32?
            var value: String?

            enum CodingKeys: String, CodingKey {
                case name
                case type
                case ttl
                case value
            }

            init(
                id: UUID = UUID(),
                name: String = "",
                type: DNSRecordType = .a,
                ttl: UInt32? = nil,
                value: String? = nil
            ) {
                self.id = id
                self.name = name
                self.type = type
                self.ttl = ttl
                self.value = value
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = UUID()
                name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
                type = try container.decodeIfPresent(DNSRecordType.self, forKey: .type) ?? .a
                ttl = try container.decodeFlexibleUInt32(forKey: .ttl)
                value = try container.decodeIfPresent(String.self, forKey: .value)
            }
        }

        var domain: String?
        var zone: [Zone]?

        enum CodingKeys: String, CodingKey {
            case domain
            case zone
        }
    }

    struct Flags: Codable, Equatable {
        var defaultProtocol: String?
        var devName: String?
        var enableEncryption: Bool?
        var enableIPv6: Bool?
        var mtu: Int?
        var latencyFirst: Bool?
        var enableExitNode: Bool?
        var noTUN: Bool?
        var useSmoltcp: Bool?
        var relayNetworkWhitelist: String?
        var disableP2P: Bool?
        var relayAllPeerRPC: Bool?
        var disableUDPHolePunching: Bool?
        var multiThread: Bool?
        var dataCompressAlgo: CompressionAlgorithm?
        var bindDevice: Bool?
        var enableKCPProxy: Bool?
        var disableKCPInput: Bool?
        var disableRelayKCP: Bool?
        var proxyForwardBySystem: Bool?
        var acceptDNS: Bool?
        var privateMode: Bool?
        var enableQUICProxy: Bool?
        var disableQUICInput: Bool?
        var disableRelayQUIC: Bool?
        var quicListenPort: Int?
        var foreignRelayBpsLimit: UInt64?
        var multiThreadCount: Int?
        var enableRelayForeignNetworkKCP: Bool?
        var enableRelayForeignNetworkQUIC: Bool?
        var encryptionAlgorithm: String?
        var disableSymHolePunching: Bool?
        var tldDNSZone: String?
        var p2pOnly: Bool?
        var disableTCPHolePunching: Bool?
        var lazyP2P: Bool?
        var needP2P: Bool?
        var instanceRecvBpsLimit: UInt64?
        var disableUPNP: Bool?
        var disableRelayData: Bool?
        var enableUDPBroadcastRelay: Bool?
        var socketMark: UInt32?
        var preferPeerRelay: Bool?
        var enableUDPFEC: Bool?
        var enableUDPFECKCP: Bool?
        var enableUDPFECQUIC: Bool?

        enum CodingKeys: String, CodingKey {
            case defaultProtocol = "default_protocol"
            case devName = "dev_name"
            case enableEncryption = "enable_encryption"
            case enableIPv6 = "enable_ipv6"
            case mtu
            case latencyFirst = "latency_first"
            case enableExitNode = "enable_exit_node"
            case noTUN = "no_tun"
            case useSmoltcp = "use_smoltcp"
            case relayNetworkWhitelist = "relay_network_whitelist"
            case disableP2P = "disable_p2p"
            case relayAllPeerRPC = "relay_all_peer_rpc"
            case disableUDPHolePunching = "disable_udp_hole_punching"
            case multiThread = "multi_thread"
            case dataCompressAlgo = "data_compress_algo"
            case bindDevice = "bind_device"
            case enableKCPProxy = "enable_kcp_proxy"
            case disableKCPInput = "disable_kcp_input"
            case disableRelayKCP = "disable_relay_kcp"
            case proxyForwardBySystem = "proxy_forward_by_system"
            case acceptDNS = "accept_dns"
            case privateMode = "private_mode"
            case enableQUICProxy = "enable_quic_proxy"
            case disableQUICInput = "disable_quic_input"
            case disableRelayQUIC = "disable_relay_quic"
            case quicListenPort = "quic_listen_port"
            case foreignRelayBpsLimit = "foreign_relay_bps_limit"
            case multiThreadCount = "multi_thread_count"
            case enableRelayForeignNetworkKCP = "enable_relay_foreign_network_kcp"
            case enableRelayForeignNetworkQUIC = "enable_relay_foreign_network_quic"
            case encryptionAlgorithm = "encryption_algorithm"
            case disableSymHolePunching = "disable_sym_hole_punching"
            case tldDNSZone = "tld_dns_zone"
            case p2pOnly = "p2p_only"
            case disableTCPHolePunching = "disable_tcp_hole_punching"
            case lazyP2P = "lazy_p2p"
            case needP2P = "need_p2p"
            case instanceRecvBpsLimit = "instance_recv_bps_limit"
            case disableUPNP = "disable_upnp"
            case disableRelayData = "disable_relay_data"
            case enableUDPBroadcastRelay = "enable_udp_broadcast_relay"
            case socketMark = "socket_mark"
            case preferPeerRelay = "prefer_peer_relay"
            case enableUDPFEC = "enable_udp_fec"
            case enableUDPFECKCP = "enable_udp_fec_kcp"
            case enableUDPFECQUIC = "enable_udp_fec_quic"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            defaultProtocol = try container.decodeIfPresent(String.self, forKey: .defaultProtocol)
            devName = try container.decodeIfPresent(String.self, forKey: .devName)
            enableEncryption = try container.decodeIfPresent(Bool.self, forKey: .enableEncryption)
            enableIPv6 = try container.decodeIfPresent(Bool.self, forKey: .enableIPv6)
            mtu = try container.decodeFlexibleInt(forKey: .mtu)
            latencyFirst = try container.decodeIfPresent(Bool.self, forKey: .latencyFirst)
            enableExitNode = try container.decodeIfPresent(Bool.self, forKey: .enableExitNode)
            noTUN = try container.decodeIfPresent(Bool.self, forKey: .noTUN)
            useSmoltcp = try container.decodeIfPresent(Bool.self, forKey: .useSmoltcp)
            relayNetworkWhitelist = try container.decodeIfPresent(String.self, forKey: .relayNetworkWhitelist)
            disableP2P = try container.decodeIfPresent(Bool.self, forKey: .disableP2P)
            relayAllPeerRPC = try container.decodeIfPresent(Bool.self, forKey: .relayAllPeerRPC)
            disableUDPHolePunching = try container.decodeIfPresent(Bool.self, forKey: .disableUDPHolePunching)
            multiThread = try container.decodeIfPresent(Bool.self, forKey: .multiThread)
            dataCompressAlgo = try container.decodeIfPresent(CompressionAlgorithm.self, forKey: .dataCompressAlgo)
            bindDevice = try container.decodeIfPresent(Bool.self, forKey: .bindDevice)
            enableKCPProxy = try container.decodeIfPresent(Bool.self, forKey: .enableKCPProxy)
            disableKCPInput = try container.decodeIfPresent(Bool.self, forKey: .disableKCPInput)
            disableRelayKCP = try container.decodeIfPresent(Bool.self, forKey: .disableRelayKCP)
            proxyForwardBySystem = try container.decodeIfPresent(Bool.self, forKey: .proxyForwardBySystem)
            acceptDNS = try container.decodeIfPresent(Bool.self, forKey: .acceptDNS)
            privateMode = try container.decodeIfPresent(Bool.self, forKey: .privateMode)
            enableQUICProxy = try container.decodeIfPresent(Bool.self, forKey: .enableQUICProxy)
            disableQUICInput = try container.decodeIfPresent(Bool.self, forKey: .disableQUICInput)
            disableRelayQUIC = try container.decodeIfPresent(Bool.self, forKey: .disableRelayQUIC)
            quicListenPort = try container.decodeFlexibleInt(forKey: .quicListenPort)
            foreignRelayBpsLimit = try container.decodeFlexibleUInt64(forKey: .foreignRelayBpsLimit)
            multiThreadCount = try container.decodeFlexibleInt(forKey: .multiThreadCount)
            enableRelayForeignNetworkKCP = try container.decodeIfPresent(Bool.self, forKey: .enableRelayForeignNetworkKCP)
            enableRelayForeignNetworkQUIC = try container.decodeIfPresent(Bool.self, forKey: .enableRelayForeignNetworkQUIC)
            encryptionAlgorithm = try container.decodeIfPresent(String.self, forKey: .encryptionAlgorithm)
            disableSymHolePunching = try container.decodeIfPresent(Bool.self, forKey: .disableSymHolePunching)
            tldDNSZone = try container.decodeIfPresent(String.self, forKey: .tldDNSZone)
            p2pOnly = try container.decodeIfPresent(Bool.self, forKey: .p2pOnly)
            disableTCPHolePunching = try container.decodeIfPresent(Bool.self, forKey: .disableTCPHolePunching)
            lazyP2P = try container.decodeIfPresent(Bool.self, forKey: .lazyP2P)
            needP2P = try container.decodeIfPresent(Bool.self, forKey: .needP2P)
            instanceRecvBpsLimit = try container.decodeFlexibleUInt64(forKey: .instanceRecvBpsLimit)
            disableUPNP = try container.decodeIfPresent(Bool.self, forKey: .disableUPNP)
            disableRelayData = try container.decodeIfPresent(Bool.self, forKey: .disableRelayData)
            enableUDPBroadcastRelay = try container.decodeIfPresent(Bool.self, forKey: .enableUDPBroadcastRelay)
            socketMark = try container.decodeFlexibleUInt32(forKey: .socketMark)
            preferPeerRelay = try container.decodeIfPresent(Bool.self, forKey: .preferPeerRelay)
            enableUDPFEC = try container.decodeIfPresent(Bool.self, forKey: .enableUDPFEC)
            enableUDPFECKCP = try container.decodeIfPresent(Bool.self, forKey: .enableUDPFECKCP)
            enableUDPFECQUIC = try container.decodeIfPresent(Bool.self, forKey: .enableUDPFECQUIC)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(defaultProtocol, forKey: .defaultProtocol)
            try container.encodeIfPresent(devName, forKey: .devName)
            try container.encodeIfPresent(enableEncryption, forKey: .enableEncryption)
            try container.encodeIfPresent(enableIPv6, forKey: .enableIPv6)
            try container.encodeIfPresent(mtu, forKey: .mtu)
            try container.encodeIfPresent(latencyFirst, forKey: .latencyFirst)
            try container.encodeIfPresent(enableExitNode, forKey: .enableExitNode)
            try container.encodeIfPresent(noTUN, forKey: .noTUN)
            try container.encodeIfPresent(useSmoltcp, forKey: .useSmoltcp)
            try container.encodeIfPresent(relayNetworkWhitelist, forKey: .relayNetworkWhitelist)
            try container.encodeIfPresent(disableP2P, forKey: .disableP2P)
            try container.encodeIfPresent(relayAllPeerRPC, forKey: .relayAllPeerRPC)
            try container.encodeIfPresent(disableUDPHolePunching, forKey: .disableUDPHolePunching)
            try container.encodeIfPresent(multiThread, forKey: .multiThread)
            try container.encodeIfPresent(dataCompressAlgo, forKey: .dataCompressAlgo)
            try container.encodeIfPresent(bindDevice, forKey: .bindDevice)
            try container.encodeIfPresent(enableKCPProxy, forKey: .enableKCPProxy)
            try container.encodeIfPresent(disableKCPInput, forKey: .disableKCPInput)
            try container.encodeIfPresent(disableRelayKCP, forKey: .disableRelayKCP)
            try container.encodeIfPresent(proxyForwardBySystem, forKey: .proxyForwardBySystem)
            try container.encodeIfPresent(acceptDNS, forKey: .acceptDNS)
            try container.encodeIfPresent(privateMode, forKey: .privateMode)
            try container.encodeIfPresent(enableQUICProxy, forKey: .enableQUICProxy)
            try container.encodeIfPresent(disableQUICInput, forKey: .disableQUICInput)
            try container.encodeIfPresent(disableRelayQUIC, forKey: .disableRelayQUIC)
            try container.encodeIfPresent(quicListenPort, forKey: .quicListenPort)
            try container.encodeTOMLSafeUInt64(foreignRelayBpsLimit, forKey: .foreignRelayBpsLimit)
            try container.encodeIfPresent(multiThreadCount, forKey: .multiThreadCount)
            try container.encodeIfPresent(enableRelayForeignNetworkKCP, forKey: .enableRelayForeignNetworkKCP)
            try container.encodeIfPresent(enableRelayForeignNetworkQUIC, forKey: .enableRelayForeignNetworkQUIC)
            try container.encodeIfPresent(encryptionAlgorithm, forKey: .encryptionAlgorithm)
            try container.encodeIfPresent(disableSymHolePunching, forKey: .disableSymHolePunching)
            try container.encodeIfPresent(tldDNSZone, forKey: .tldDNSZone)
            try container.encodeIfPresent(p2pOnly, forKey: .p2pOnly)
            try container.encodeIfPresent(disableTCPHolePunching, forKey: .disableTCPHolePunching)
            try container.encodeIfPresent(lazyP2P, forKey: .lazyP2P)
            try container.encodeIfPresent(needP2P, forKey: .needP2P)
            try container.encodeTOMLSafeUInt64(instanceRecvBpsLimit, forKey: .instanceRecvBpsLimit)
            try container.encodeIfPresent(disableUPNP, forKey: .disableUPNP)
            try container.encodeIfPresent(disableRelayData, forKey: .disableRelayData)
            try container.encodeIfPresent(enableUDPBroadcastRelay, forKey: .enableUDPBroadcastRelay)
            try container.encodeIfPresent(socketMark, forKey: .socketMark)
            try container.encodeIfPresent(preferPeerRelay, forKey: .preferPeerRelay)
            try container.encodeIfPresent(enableUDPFEC, forKey: .enableUDPFEC)
            try container.encodeIfPresent(enableUDPFECKCP, forKey: .enableUDPFECKCP)
            try container.encodeIfPresent(enableUDPFECQUIC, forKey: .enableUDPFECQUIC)
        }
    }

    struct NetworkIdentity: Codable {
        var networkName: String
        var networkSecret: String?

        enum CodingKeys: String, CodingKey {
            case networkName = "network_name"
            case networkSecret = "network_secret"
        }
    }

    struct PeerConfig: Codable {
        var uri: String
        var peerPublicKey: String?

        enum CodingKeys: String, CodingKey {
            case uri
            case peerPublicKey = "peer_public_key"
        }
    }

    struct ProxyNetworkConfig: Codable {
        /// Mapped from Rust `cidr::Ipv4Cidr`
        var cidr: String

        /// Mapped from Rust `Option<cidr::Ipv4Cidr>`
        var mappedCIDR: String?

        var allow: [String]?

        enum CodingKeys: String, CodingKey {
            case cidr
            case mappedCIDR = "mapped_cidr"
            case allow
        }
    }

    struct VPNPortalClientConfig: Codable, Equatable {
        var name: String
        var virtualIP: String
        var groups: [String]?

        enum CodingKeys: String, CodingKey {
            case name
            case virtualIP = "virtual_ip"
            case groups
        }
    }

    struct VPNPortalConfig: Codable, Equatable {
        var enabled: Bool?

        /// Mapped from Rust `SocketAddr`
        var wireguardListen: String

        var wireguardPrivateKey: String?
        var clients: [VPNPortalClientConfig]?

        enum CodingKeys: String, CodingKey {
            case enabled
            case wireguardListen = "wireguard_listen"
            case wireguardPrivateKey = "wireguard_private_key"
            case clients
        }
    }

    struct PortForwardConfig: Codable {
        /// Mapped from Rust `SocketAddr`
        var bindAddr: String

        /// Mapped from Rust `SocketAddr`
        var dstAddr: String

        var proto: String

        var comment: String?

        enum CodingKeys: String, CodingKey {
            case bindAddr = "bind_addr"
            case dstAddr = "dst_addr"
            case proto
            case comment
        }
    }

    struct SecureModeConfig: Codable {
        var enabled: Bool
        var localPrivateKey: String?
        var localPublicKey: String?

        enum CodingKeys: String, CodingKey {
            case enabled
            case localPrivateKey = "local_private_key"
            case localPublicKey = "local_public_key"
        }
    }

    struct ManagedCredentialConfig: Codable, Equatable {
        var credentialID: String
        var credentialSecret: String
        var groups: [String]?
        var allowRelay: Bool?
        var allowedProxyCIDRs: [String]?
        var expiryUnix: Int64
        var reusable: Bool?

        enum CodingKeys: String, CodingKey {
            case credentialID = "credential_id"
            case credentialSecret = "credential_secret"
            case groups
            case allowRelay = "allow_relay"
            case allowedProxyCIDRs = "allowed_proxy_cidrs"
            case expiryUnix = "expiry_unix"
            case reusable
        }
    }

    struct ConfigSourceConfig: Codable, Equatable {
        var source: ConfigSource
    }

    var netns: String?
    var hostname: String?
    var dns: DNSConfig?
    var instanceName: String?
    var instanceId: String?
    var ipv4: String?
    var ipv6: String?
    var ipv6PublicAddrProvider: Bool?
    var ipv6PublicAddrAuto: Bool?
    var ipv6PublicAddrPrefix: String?
    var dhcp: DHCPConfig?
    var dhcpv6: DHCPConfig?
    var networkIdentity: NetworkIdentity?
    var listeners: [String]?
    var mappedListeners: [String]?

    /// Mapped from Rust `Vec<IpAddr>`
    var exitNodes: [String]?

    var peer: [PeerConfig]?
    var proxyNetwork: [ProxyNetworkConfig]?

    var vpnPortalConfig: VPNPortalConfig?

    /// Mapped from Rust `Vec<cidr::Ipv4Cidr>`
    var routes: [String]?
    var overrideDNS: [String]?

    var socks5Proxy: String?

    var portForward: [PortForwardConfig]?

    var secureMode: SecureModeConfig?

    var acl: ACLConfig?

    var flags: Flags?

    var tcpWhitelist: [String]?
    var udpWhitelist: [String]?
    var stunServers: [String]?
    var tcpStunServers: [String]?
    var stunServersV6: [String]?

    var credentialFile: String?
    var managedCredentials: [ManagedCredentialConfig]?
    var source: ConfigSourceConfig?

    enum CodingKeys: String, CodingKey {
        case netns
        case hostname
        case dns
        case instanceName = "instance_name"
        case instanceId = "instance_id"
        case ipv4
        case ipv6
        case ipv6PublicAddrProvider = "ipv6_public_addr_provider"
        case ipv6PublicAddrAuto = "ipv6_public_addr_auto"
        case ipv6PublicAddrPrefix = "ipv6_public_addr_prefix"
        case dhcp
        case dhcpv6
        case networkIdentity = "network_identity"
        case listeners
        case mappedListeners = "mapped_listeners"
        case exitNodes = "exit_nodes"
        case peer
        case proxyNetwork = "proxy_network"
        case vpnPortalConfig = "vpn_portal_config"
        case routes
        case overrideDNS = "override_dns"
        case socks5Proxy = "socks5_proxy"
        case portForward = "port_forward"
        case secureMode = "secure_mode"
        case acl
        case flags
        case tcpWhitelist = "tcp_whitelist"
        case udpWhitelist = "udp_whitelist"
        case stunServers = "stun_servers"
        case tcpStunServers = "tcp_stun_servers"
        case stunServersV6 = "stun_servers_v6"
        case credentialFile = "credential_file"
        case managedCredentials = "managed_credentials"
        case source
    }

    init(id: UUID, name: String) {
        self.instanceId = id.uuidString.lowercased()
        self.instanceName = name
    }

    mutating func apply(from profile: NetworkProfile) {
        // default profile for comparing
        let def = NetworkProfile(id: UUID())

        func takeIfChanged<T: Equatable>(_ current: T, _ original: T) -> T? {
            return current != original ? current : nil
        }

        func emptyAsNil<T>(_ list: [T]) -> [T]? {
            return list.isEmpty ? nil : list
        }

        self.instanceId = profile.id.uuidString.lowercased()
        self.instanceName = profile.networkName
        if !profile.hostname.isEmpty {
            self.hostname = profile.hostname
        } else {
            self.hostname = nil
        }

        if profile.dhcp {
            let trimmedCIDR = profile.dhcpIPv4CIDR.trimmingCharacters(in: .whitespacesAndNewlines)
            self.dhcp = trimmedCIDR.isEmpty ? .enabled(true) : .cidr(trimmedCIDR)
            self.ipv4 = nil
        } else {
            self.dhcp = .enabled(false)
            self.ipv4 = profile.virtualIPv4.cidrString
        }

        if profile.dhcpv6 {
            let trimmedCIDR = profile.dhcpIPv6CIDR.trimmingCharacters(in: .whitespacesAndNewlines)
            self.dhcpv6 = trimmedCIDR.isEmpty ? .enabled(true) : .cidr(trimmedCIDR)
        } else {
            self.dhcpv6 = nil
        }

        if profile.useCredential {
            self.networkIdentity = NetworkIdentity(networkName: profile.networkName, networkSecret: nil)
            let trimmedCredential = profile.credentialSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPublicKey = profile.secureModeLocalPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
            self.secureMode = SecureModeConfig(
                enabled: true,
                localPrivateKey: trimmedCredential.isEmpty ? nil : trimmedCredential,
                localPublicKey: trimmedCredential.isEmpty || trimmedPublicKey.isEmpty ? nil : trimmedPublicKey
            )
        } else {
            self.networkIdentity = NetworkIdentity(networkName: profile.networkName, networkSecret: profile.networkSecret)
            if profile.enableSecureMode ||
                !profile.secureModeLocalPrivateKey.isEmpty || !profile.secureModeLocalPublicKey.isEmpty {
                self.secureMode = SecureModeConfig(
                    enabled: profile.enableSecureMode,
                    localPrivateKey: profile.secureModeLocalPrivateKey.isEmpty ? nil : profile.secureModeLocalPrivateKey,
                    localPublicKey: profile.secureModeLocalPublicKey.isEmpty ? nil : profile.secureModeLocalPublicKey
                )
            } else {
                self.secureMode = nil
            }
        }

        self.peer = emptyAsNil(profile.peerConfigs.compactMap { item in
            guard !item.uri.isEmpty else { return nil }
            let peerPublicKey = item.peerPublicKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            return PeerConfig(
                uri: item.uri,
                peerPublicKey: peerPublicKey.flatMap { $0.isEmpty ? nil : $0 }
            )
        })

        self.listeners = emptyAsNil(profile.listenerURLs.compactMap { $0.text.isEmpty ? nil : $0.text })

        self.proxyNetwork = emptyAsNil(profile.proxyCIDRs.compactMap { cidr in
            let cidrString = cidr.cidrString
            guard !cidrString.isEmpty else { return nil }
            return ProxyNetworkConfig(
                cidr: cidrString,
                mappedCIDR: cidr.enableMapping ? cidr.mappedCIDRString : nil,
                allow: cidr.allow
            )
        })

        self.portForward = emptyAsNil(profile.portForwards.map {
            let trimmedComment = $0.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            return PortForwardConfig(
                bindAddr: "\($0.bindAddr):\($0.bindPort)",
                dstAddr: "\($0.destAddr):\($0.destPort)",
                proto: $0.proto,
                comment: trimmedComment.isEmpty ? nil : trimmedComment
            )
        })

        self.acl = profile.acl

        let trimmedListen = profile.vpnPortalWireguardListen.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveListen = trimmedListen.isEmpty ? "0.0.0.0:22022" : trimmedListen
        let trimmedPrivateKey = profile.vpnPortalWireguardPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let portalClients: [VPNPortalClientConfig] = profile.vpnPortalClients.compactMap { client in
            let name = client.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let virtualIP = client.virtualIP.cidrString
            guard !name.isEmpty, !virtualIP.isEmpty else { return nil }
            let groups = client.groups
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return VPNPortalClientConfig(
                name: name,
                virtualIP: virtualIP,
                groups: groups.isEmpty ? nil : groups
            )
        }
        if profile.enableVPNPortal {
            self.vpnPortalConfig = VPNPortalConfig(
                enabled: nil,
                wireguardListen: effectiveListen,
                wireguardPrivateKey: trimmedPrivateKey.isEmpty ? nil : trimmedPrivateKey,
                clients: portalClients.isEmpty ? nil : portalClients
            )
        } else if !trimmedPrivateKey.isEmpty || !portalClients.isEmpty || self.vpnPortalConfig != nil {
            self.vpnPortalConfig = VPNPortalConfig(
                enabled: false,
                wireguardListen: effectiveListen,
                wireguardPrivateKey: trimmedPrivateKey.isEmpty ? nil : trimmedPrivateKey,
                clients: portalClients.isEmpty ? nil : portalClients
            )
        } else {
            self.vpnPortalConfig = nil
        }

        let trimmedDomain = profile.magicDNSTLD.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDomain: String? = if trimmedDomain.isEmpty
            || trimmedDomain.caseInsensitiveCompare("et.net.") == .orderedSame
            || trimmedDomain.caseInsensitiveCompare("et.net") == .orderedSame
        {
            nil
        } else {
            trimmedDomain
        }
        let compiledZones: [DNSConfig.Zone] = profile.dnsZones.compactMap { zone in
            let origin = zone.origin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !origin.isEmpty else { return nil }
            let records = (zone.records ?? []).compactMap { record -> DNSConfig.Record? in
                let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = record.value?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, let value, !value.isEmpty else { return nil }
                return DNSConfig.Record(
                    id: record.id,
                    name: name,
                    type: record.type,
                    ttl: record.ttl,
                    value: value
                )
            }
            return DNSConfig.Zone(
                id: zone.id,
                origin: origin,
                ttl: zone.ttl,
                records: records.isEmpty ? nil : records
            )
        }
        if normalizedDomain != nil || !compiledZones.isEmpty {
            self.dns = DNSConfig(
                domain: normalizedDomain,
                zone: compiledZones.isEmpty ? nil : compiledZones
            )
        } else {
            self.dns = nil
        }

        if profile.enableManualRoutes {
            self.routes = profile.routes.map { $0.cidrString }
        } else {
            self.routes = nil
        }

        if profile.enableOverrideDNS {
            self.overrideDNS = emptyAsNil(profile.overrideDNS.compactMap { $0.text.isEmpty ? nil : $0.text })
        } else {
            self.overrideDNS = nil
        }

        self.exitNodes = emptyAsNil(profile.exitNodes.compactMap { $0.text.isEmpty ? nil : $0.text })

        if profile.enableSocks5 {
            self.socks5Proxy = "socks5://0.0.0.0:\(profile.socks5Port)"
        } else {
            self.socks5Proxy = nil
        }

        self.mappedListeners = emptyAsNil(profile.mappedListeners.compactMap { $0.text.isEmpty ? nil : $0.text })

        self.ipv6PublicAddrAuto = takeIfChanged(profile.ipv6PublicAddrAuto, def.ipv6PublicAddrAuto)

        if self.source?.source == .user {
            self.source = nil
        }

        var tempFlags = self.flags ?? Flags()

        tempFlags.mtu = profile.mtu
        tempFlags.latencyFirst = takeIfChanged(profile.latencyFirst, def.latencyFirst)
        tempFlags.enableExitNode = takeIfChanged(profile.enableExitNode, def.enableExitNode)
        tempFlags.noTUN = takeIfChanged(profile.noTUN, def.noTUN)
        tempFlags.useSmoltcp = takeIfChanged(profile.useSmoltcp, def.useSmoltcp)
        tempFlags.disableP2P = takeIfChanged(profile.disableP2P, def.disableP2P)
        tempFlags.relayAllPeerRPC = takeIfChanged(profile.relayAllPeerRPC, def.relayAllPeerRPC)
        tempFlags.disableTCPHolePunching = takeIfChanged(profile.disableTCPHolePunching, def.disableTCPHolePunching)
        tempFlags.disableUDPHolePunching = takeIfChanged(profile.disableUDPHolePunching, def.disableUDPHolePunching)
        tempFlags.disableUPNP = takeIfChanged(profile.disableUPNP, def.disableUPNP)
        tempFlags.disableSymHolePunching = takeIfChanged(profile.disableSymHolePunching, def.disableSymHolePunching)
        tempFlags.multiThread = takeIfChanged(profile.multiThread, def.multiThread)
        tempFlags.bindDevice = takeIfChanged(profile.bindDevice, def.bindDevice)
        tempFlags.enableKCPProxy = takeIfChanged(profile.enableKCPProxy, def.enableKCPProxy)
        tempFlags.disableKCPInput = takeIfChanged(profile.disableKCPInput, def.disableKCPInput)
        tempFlags.proxyForwardBySystem = takeIfChanged(profile.proxyForwardBySystem, def.proxyForwardBySystem)
        tempFlags.acceptDNS = takeIfChanged(profile.enableMagicDNS, def.enableMagicDNS)
        tempFlags.enableQUICProxy = takeIfChanged(profile.enableQUICProxy, def.enableQUICProxy)
        tempFlags.disableQUICInput = takeIfChanged(profile.disableQUICInput, def.disableQUICInput)
        tempFlags.tldDNSZone = nil
        tempFlags.p2pOnly = takeIfChanged(profile.p2pOnly, def.p2pOnly)
        tempFlags.lazyP2P = takeIfChanged(profile.lazyP2P, def.lazyP2P)
        tempFlags.needP2P = takeIfChanged(profile.needP2P, def.needP2P)
        tempFlags.privateMode = takeIfChanged(profile.enablePrivateMode, def.enablePrivateMode)
        tempFlags.disableRelayData = takeIfChanged(profile.disableRelayData, def.disableRelayData)
        tempFlags.preferPeerRelay = takeIfChanged(profile.preferPeerRelay, def.preferPeerRelay)
        tempFlags.enableUDPFEC = takeIfChanged(profile.enableUDPFEC, def.enableUDPFEC)
        tempFlags.enableUDPFECKCP = takeIfChanged(profile.enableUDPFECKCP, def.enableUDPFECKCP)
        tempFlags.enableUDPFECQUIC = takeIfChanged(profile.enableUDPFECQUIC, def.enableUDPFECQUIC)

        if let limit = profile.instanceRecvBpsLimit, limit > 0, limit < UInt64.max {
            tempFlags.instanceRecvBpsLimit = limit
        } else {
            tempFlags.instanceRecvBpsLimit = nil
        }

        if profile.disableIPv6 != def.disableIPv6 {
            tempFlags.enableIPv6 = !profile.disableIPv6
        } else {
            tempFlags.enableIPv6 = nil
        }

        if profile.disableEncryption != def.disableEncryption {
            tempFlags.enableEncryption = !profile.disableEncryption
        } else {
            tempFlags.enableEncryption = nil
        }

        let normalizedEncryption = EncryptionAlgorithmOption.normalize(profile.encryptionAlgorithm)
        tempFlags.encryptionAlgorithm = normalizedEncryption == EncryptionAlgorithmOption.aesGcm.rawValue
            ? nil
            : normalizedEncryption

        if profile.enableRelayNetworkWhitelist {
            tempFlags.relayNetworkWhitelist = profile.relayNetworkWhitelist
                .compactMap { $0.text.isEmpty ? nil : $0.text }.joined(separator: " ")
        } else {
            tempFlags.relayNetworkWhitelist = nil
        }

        tempFlags.dataCompressAlgo = profile.dataCompressAlgo == .none ? nil : profile.dataCompressAlgo

        if tempFlags == Flags() {
            self.flags = nil
        } else {
            self.flags = tempFlags
        }
    }

    static func splitCIDR(_ value: String, defaultLength: String) -> (ip: String, length: String) {
        let parts = value.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
            return (parts[0], parts[1])
        }
        return (value, defaultLength)
    }

    static func splitHostPort(_ value: String) -> (host: String, port: Int?) {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            return (value, nil)
        }
        let port = Int(parts.last ?? "")
        let host = parts.dropLast().joined(separator: ":")
        return (String(host), port)
    }

    static func parseSocks5Port(_ value: String) -> Int? {
        if let url = URL(string: value), let port = url.port {
            return port
        }
        return splitHostPort(value).port
    }
}

private extension KeyedDecodingContainer {
    func decodeFlexibleInt(forKey key: Key) throws -> Int? {
        guard contains(key) else { return nil }
        if try decodeNil(forKey: key) { return nil }
        if let value = try? decode(Int.self, forKey: key) {
            return value
        }
        let string = try decode(String.self, forKey: key)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(string) else {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: self,
                debugDescription: "Invalid integer value: \(string)"
            )
        }
        return value
    }

    func decodeFlexibleUInt32(forKey key: Key) throws -> UInt32? {
        guard contains(key) else { return nil }
        if try decodeNil(forKey: key) { return nil }
        if let value = try? decode(UInt32.self, forKey: key) {
            return value
        }
        let string = try decode(String.self, forKey: key)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt32(string) else {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: self,
                debugDescription: "Invalid UInt32 value: \(string)"
            )
        }
        return value
    }

    func decodeFlexibleUInt64(forKey key: Key) throws -> UInt64? {
        guard contains(key) else { return nil }
        if try decodeNil(forKey: key) { return nil }
        if let value = try? decode(UInt64.self, forKey: key) {
            return value
        }
        if let signed = try? decode(Int64.self, forKey: key) {
            guard signed >= 0 else {
                throw DecodingError.dataCorruptedError(
                    forKey: key,
                    in: self,
                    debugDescription: "Negative UInt64 value: \(signed)"
                )
            }
            return UInt64(signed)
        }
        let string = try decode(String.self, forKey: key)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt64(string) else {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: self,
                debugDescription: "Invalid UInt64 value: \(string)"
            )
        }
        return value
    }
}

private extension KeyedEncodingContainer {
    mutating func encodeTOMLSafeUInt64(_ value: UInt64?, forKey key: Key) throws {
        guard let value else { return }
        if value <= UInt64(Int64.max) {
            try encode(Int64(value), forKey: key)
        } else {
            try encode(String(value), forKey: key)
        }
    }
}
