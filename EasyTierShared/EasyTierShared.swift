@preconcurrency import NetworkExtension
import os

public let APP_BUNDLE_ID: String = "cn.easytier"
public let APP_GROUP_ID: String = "group.cn.easytier"
public let ICLOUD_CONTAINER_ID: String = "iCloud.cn.easytier"
public let LOG_FILENAME: String = "easytier.log"

public enum LogLevel: String, Codable, CaseIterable {
    case trace = "trace"
    case debug = "debug"
    case info = "info"
    case warn = "warn"
    case error = "error"
}

public enum EasyTierConnectionMode: String, Codable, CaseIterable {
    case local
    case web
}

public enum EasyTierCoreVersion: String, Codable, CaseIterable, Identifiable, Sendable {
    case stable = "stable"
    case oldStable = "old_stable"

    public var id: String { rawValue }
    public static let defaultVersion: EasyTierCoreVersion = .stable
    public static let storageKey: String = "coreVersion"
    public static let deprecatedPreviewProviderBundleIdentifier: String = "\(APP_BUNDLE_ID).tunnel-preview"

    public var versionNumber: String {
        switch self {
        case .stable: return EasyTierGeneratedCoreVersions.stable
        case .oldStable: return EasyTierGeneratedCoreVersions.oldStable
        }
    }

    public var commitID: String? {
        switch self {
        case .stable: return EasyTierGeneratedCoreVersions.stableCommit
        case .oldStable: return EasyTierGeneratedCoreVersions.oldStableCommit
        }
    }

    public var detailedVersion: String {
        guard let commitID, !commitID.isEmpty else {
            return versionNumber
        }
        return "\(versionNumber) (\(commitID))"
    }

    public var providerBundleIdentifier: String {
        switch self {
        case .stable: return "\(APP_BUNDLE_ID).tunnel"
        case .oldStable: return "\(APP_BUNDLE_ID).tunnel-alter"
        }
    }

    public var localizedProfileDescription: String {
        switch self {
        case .stable: return "EasyTier"
        case .oldStable: return "EasyTier (Old Stable)"
        }
    }

    public init?(providerBundleIdentifier: String?) {
        guard let providerBundleIdentifier else { return nil }
        guard let match = Self.allCases.first(where: { $0.providerBundleIdentifier == providerBundleIdentifier }) else {
            return nil
        }
        self = match
    }

    public static func current(defaults: UserDefaults? = UserDefaults(suiteName: APP_GROUP_ID)) -> EasyTierCoreVersion {
        guard let raw = defaults?.string(forKey: storageKey),
              let version = EasyTierCoreVersion(rawValue: raw) else {
            return defaultVersion
        }
        return version
    }
}

public struct WebManagementOptions: Codable, Equatable {
    public var server: String
    public var machineID: String
    public var hostname: String
    public var secureMode: Bool

    public init(server: String = "", machineID: String = "", hostname: String = "", secureMode: Bool = false) {
        self.server = server
        self.machineID = machineID
        self.hostname = hostname
        self.secureMode = secureMode
    }

    private enum CodingKeys: String, CodingKey {
        case server, machineID, hostname, secureMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        server = try container.decode(String.self, forKey: .server)
        machineID = try container.decode(String.self, forKey: .machineID)
        hostname = try container.decode(String.self, forKey: .hostname)
        secureMode = try container.decodeIfPresent(Bool.self, forKey: .secureMode) ?? false
    }
}

public struct EasyTierOptions: Codable {
    public static let defaultLogMaxSizeMB: Int = 10

    public var mode: EasyTierConnectionMode = .local
    public var webManagement: WebManagementOptions?
    public var config: String = ""
    public var ipv4: String?
    public var ipv6: String?
    public var mtu: Int?
    public var routes: [String] = []
    public var logLevel: LogLevel = .info
    public var logMaxSizeMB: Int = EasyTierOptions.defaultLogMaxSizeMB
    public var magicDNS: Bool = false
    public var magicDNSDomains: [String] = []
    public var dns: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, webManagement, config, ipv4, ipv6, mtu, routes, logLevel, logMaxSizeMB, magicDNS, magicDNSDomains, dns
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(EasyTierConnectionMode.self, forKey: .mode) ?? .local
        webManagement = try container.decodeIfPresent(WebManagementOptions.self, forKey: .webManagement)
        config = try container.decodeIfPresent(String.self, forKey: .config) ?? ""
        ipv4 = try container.decodeIfPresent(String.self, forKey: .ipv4)
        ipv6 = try container.decodeIfPresent(String.self, forKey: .ipv6)
        mtu = try container.decodeIfPresent(Int.self, forKey: .mtu)
        routes = try container.decodeIfPresent([String].self, forKey: .routes) ?? []
        logLevel = try container.decodeIfPresent(LogLevel.self, forKey: .logLevel) ?? .info
        logMaxSizeMB = max(0, try container.decodeIfPresent(Int.self, forKey: .logMaxSizeMB) ?? Self.defaultLogMaxSizeMB)
        magicDNS = try container.decodeIfPresent(Bool.self, forKey: .magicDNS) ?? false
        magicDNSDomains = try container.decodeIfPresent([String].self, forKey: .magicDNSDomains) ?? []
        dns = try container.decodeIfPresent([String].self, forKey: .dns) ?? []
    }
}

public enum TunnelInstanceState: String, Codable {
    case idle
    case connectingServer = "connecting_server"
    case waitingConfig = "waiting_config"
    case starting
    case running
    case error
}

public struct TunnelInstanceOptions: Codable, Equatable {
    public var ipv4: String?
    public var ipv6: String?
    public var mtu: Int?
    public var routes: [String]
    public var magicDNS: Bool
    public var magicDNSDomains: [String]
    public var dns: [String]

    public init(
        ipv4: String? = nil,
        ipv6: String? = nil,
        mtu: Int? = nil,
        routes: [String] = [],
        magicDNS: Bool = false,
        magicDNSDomains: [String] = [],
        dns: [String] = []
    ) {
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.mtu = mtu
        self.routes = routes
        self.magicDNS = magicDNS
        self.magicDNSDomains = magicDNSDomains
        self.dns = dns
    }

    private enum CodingKeys: String, CodingKey {
        case ipv4, ipv6, mtu, routes, magicDNS, magicDNSDomains, dns
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ipv4 = try container.decodeIfPresent(String.self, forKey: .ipv4)
        ipv6 = try container.decodeIfPresent(String.self, forKey: .ipv6)
        mtu = try container.decodeIfPresent(Int.self, forKey: .mtu)
        routes = try container.decodeIfPresent([String].self, forKey: .routes) ?? []
        magicDNS = try container.decodeIfPresent(Bool.self, forKey: .magicDNS) ?? false
        magicDNSDomains = try container.decodeIfPresent([String].self, forKey: .magicDNSDomains) ?? []
        dns = try container.decodeIfPresent([String].self, forKey: .dns) ?? []
    }

    public func applying(to source: EasyTierOptions) -> EasyTierOptions {
        var result = source
        result.ipv4 = ipv4
        result.ipv6 = ipv6
        // Local profiles also contain host-only defaults (effective MTU and DNS).
        result.mtu = source.mode == .local ? (source.mtu ?? mtu) : mtu
        result.routes = routes
        result.magicDNS = magicDNS
        result.magicDNSDomains = magicDNS
            ? (!magicDNSDomains.isEmpty ? magicDNSDomains : (source.mode == .local ? source.magicDNSDomains : []))
            : []
        result.dns = source.mode == .local ? source.dns : dns
        return result
    }
}

public struct TunnelInstanceStatus: Codable, Equatable {
    public var status: TunnelInstanceState
    public var serverConnected: Bool
    public var instanceID: String?
    public var instanceName: String?
    public var networkName: String?
    public var generation: UInt64
    public var error: String?
    public var options: TunnelInstanceOptions?
}

public struct TunnelInstanceEvent: Codable, Equatable {
    public var event: String
    public var instanceID: String
    public var instanceName: String
    public var networkName: String
    public var generation: UInt64

    private enum CodingKeys: String, CodingKey {
        case event, generation
        case instanceID = "instance_id"
        case instanceName = "instance_name"
        case networkName = "network_name"
    }
}

public struct TunnelNetworkSettingsSnapshot: Codable, Equatable {
    public struct IPv4Subnet: Codable, Hashable {
        public var address: String
        public var subnetMask: String

        public init(address: String, subnetMask: String) {
            self.address = address
            self.subnetMask = subnetMask
        }
    }

    public struct IPv6Subnet: Codable, Hashable {
        public var address: String
        public var networkPrefixLength: Int

        public init(address: String, networkPrefixLength: Int) {
            self.address = address
            self.networkPrefixLength = networkPrefixLength
        }
    }

    public struct IPv4: Codable, Equatable {
        public var subnets: Set<IPv4Subnet>
        public var includedRoutes: Set<IPv4Subnet>?
        public var excludedRoutes: Set<IPv4Subnet>?

        public init(
            addresses: [String],
            subnetMasks: [String],
            includedRoutes: [IPv4Subnet]? = nil,
            excludedRoutes: [IPv4Subnet]? = nil
        ) {
            subnets = .init()
            for (index, address) in addresses.enumerated() {
                subnets.insert(
                    IPv4Subnet(address: address, subnetMask: subnetMasks[index])
                )
            }
            if let includedRoutes, !includedRoutes.isEmpty {
                self.includedRoutes = Set(includedRoutes)
            }
            if let excludedRoutes, !excludedRoutes.isEmpty {
                self.excludedRoutes = Set(excludedRoutes)
            }
        }
    }

    public struct IPv6: Codable, Equatable {
        public var subnets: Set<IPv6Subnet>
        public var includedRoutes: Set<IPv6Subnet>?
        public var excludedRoutes: Set<IPv6Subnet>?

        public init(
            addresses: [String],
            networkPrefixLengths: [Int],
            includedRoutes: [IPv6Subnet]? = nil,
            excludedRoutes: [IPv6Subnet]? = nil
        ) {
            subnets = .init()
            for (index, address) in addresses.enumerated() {
                subnets.insert(
                    IPv6Subnet(
                        address: address,
                        networkPrefixLength: networkPrefixLengths[index]
                    )
                )
            }
            if let includedRoutes {
                self.includedRoutes = Set(includedRoutes)
            }
            if let excludedRoutes {
                self.excludedRoutes = Set(excludedRoutes)
            }
        }
    }

    public struct DNS: Codable, Equatable {
        public var servers: Set<String>
        public var searchDomains: Set<String>?
        public var matchDomains: Set<String>?

        public init(
            servers: [String],
            searchDomains: [String]? = nil,
            matchDomains: [String]? = nil
        ) {
            self.servers = Set(servers)
            if let searchDomains {
                self.searchDomains = Set(searchDomains)
            }
            if let matchDomains {
                self.matchDomains = Set(matchDomains)
            }
        }
    }

    public var ipv4: IPv4?
    public var ipv6: IPv6?
    public var dns: DNS?
    public var mtu: UInt32?

    public init(ipv4: IPv4? = nil, ipv6: IPv6? = nil, dns: DNS? = nil, mtu: UInt32? = nil) {
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.dns = dns
        self.mtu = mtu
    }
}

public enum ProviderCommand: String, Codable, CaseIterable {
    case clearLog = "clear_log"
    case exportOSLog = "export_oslog"
    case runningInfo = "running_info"
    case lastNetworkSettings = "last_network_settings"
    case webManagementStatus = "web_management_status"
}

public enum TunnelManagerError: LocalizedError {
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return "EasyTier VPN configuration is unavailable."
        }
    }
}

public func providerBundleIdentifier(of manager: NETunnelProviderManager) -> String? {
    (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
}

private let activeTunnelStatuses: Set<NEVPNStatus> = [
    .connecting, .connected, .reasserting, .disconnecting
]

public func deduplicateTunnelManagers(
    _ managers: [NETunnelProviderManager]
) -> (kept: [NETunnelProviderManager], toRemove: [NETunnelProviderManager]) {
    var grouped: [String: [NETunnelProviderManager]] = [:]
    var orderedBundleIDs: [String] = []
    var toRemove: [NETunnelProviderManager] = []

    for manager in managers {
        guard let bundleID = providerBundleIdentifier(of: manager),
              EasyTierCoreVersion(providerBundleIdentifier: bundleID) != nil else {
            toRemove.append(manager)
            continue
        }
        if grouped[bundleID] == nil {
            orderedBundleIDs.append(bundleID)
        }
        grouped[bundleID, default: []].append(manager)
    }

    var kept: [NETunnelProviderManager] = []
    for bundleID in orderedBundleIDs {
        guard let candidates = grouped[bundleID], !candidates.isEmpty else { continue }
        let selected = candidates.first(where: { activeTunnelStatuses.contains($0.connection.status) })
            ?? candidates[0]
        kept.append(selected)
        for candidate in candidates where candidate !== selected {
            toRemove.append(candidate)
        }
    }

    return (kept, toRemove)
}

public func resolveTunnelManager(
    from managers: [NETunnelProviderManager],
    preferredVersion: EasyTierCoreVersion? = nil
) -> NETunnelProviderManager? {
    if let active = managers.first(where: {
        EasyTierCoreVersion(providerBundleIdentifier: providerBundleIdentifier(of: $0)) != nil
            && activeTunnelStatuses.contains($0.connection.status)
    }) {
        return active
    }
    let target = preferredVersion ?? EasyTierCoreVersion.current()
    return managers.first {
        providerBundleIdentifier(of: $0) == target.providerBundleIdentifier
    }
}

private func configureManagerForConnection(_ manager: NETunnelProviderManager, logger: Logger?) {
    manager.isEnabled = true
    if let defaults = UserDefaults(suiteName: APP_GROUP_ID) {
        manager.protocolConfiguration?.includeAllNetworks = defaults.bool(forKey: "includeAllNetworks")
        manager.protocolConfiguration?.excludeLocalNetworks = defaults.bool(forKey: "excludeLocalNetworks")
        if #available(iOS 16.4, macOS 13.3, *) {
            manager.protocolConfiguration?.excludeCellularServices = defaults.bool(forKey: "excludeCellularServices")
            manager.protocolConfiguration?.excludeAPNs = defaults.bool(forKey: "excludeAPNs")
        }
        if #available(iOS 17.4, macOS 14.4, *) {
            manager.protocolConfiguration?.excludeDeviceCommunication = defaults.bool(forKey: "excludeDeviceCommunication")
        }
        manager.protocolConfiguration?.enforceRoutes = defaults.bool(forKey: "enforceRoutes")
        if let logger {
            logger.debug("connect with protocol configuration: \(manager.protocolConfiguration)")
        }
    }
}

private final class OneShotFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    func claim() -> Bool {
        lock.withLock { claimed in
            if claimed {
                return false
            }
            claimed = true
            return true
        }
    }
}

private final class OneShotContinuation<T>: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<CheckedContinuation<T, Error>?>(initialState: nil)

    init(_ continuation: CheckedContinuation<T, Error>) {
        lock.withLock { $0 = continuation }
    }

    func resume(returning value: sending T) {
        let continuation = lock.withLock { state -> CheckedContinuation<T, Error>? in
            let current = state
            state = nil
            return current
        }
        continuation?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let continuation = lock.withLock { state -> CheckedContinuation<T, Error>? in
            let current = state
            state = nil
            return current
        }
        continuation?.resume(throwing: error)
    }
}

public extension NEVPNManager {
    func saveToPreferencesSafely() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation(continuation)
            saveToPreferences { error in
                if let error {
                    oneShot.resume(throwing: error)
                } else {
                    oneShot.resume(returning: ())
                }
            }
        }
    }

    func removeFromPreferencesSafely() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation(continuation)
            removeFromPreferences { error in
                if let error {
                    oneShot.resume(throwing: error)
                } else {
                    oneShot.resume(returning: ())
                }
            }
        }
    }

    func loadFromPreferencesSafely() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation(continuation)
            loadFromPreferences { error in
                if let error {
                    oneShot.resume(throwing: error)
                } else {
                    oneShot.resume(returning: ())
                }
            }
        }
    }
}

public extension NETunnelProviderManager {
    static func loadAllFromPreferencesSafely() async throws -> [NETunnelProviderManager] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[NETunnelProviderManager], Error>) in
            let oneShot = OneShotContinuation(continuation)
            Self.loadAllFromPreferences { managers, error in
                if let error {
                    oneShot.resume(throwing: error)
                } else {
                    nonisolated(unsafe) let result = managers ?? []
                    oneShot.resume(returning: result)
                }
            }
        }
    }
}

public func loadReadyConnectionOptions(
    defaults: UserDefaults? = UserDefaults(suiteName: APP_GROUP_ID)
) -> EasyTierOptions? {
    guard let data = defaults?.data(forKey: "VPNConfig"),
          let options = try? JSONDecoder().decode(EasyTierOptions.self, from: data) else {
        return nil
    }
    switch options.mode {
    case .local:
        return options.config.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : options
    case .web:
        let server = options.webManagement?.server.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return server.isEmpty ? nil : options
    }
}

public func hasReadyConnectionOptions(
    defaults: UserDefaults? = UserDefaults(suiteName: APP_GROUP_ID)
) -> Bool {
    loadReadyConnectionOptions(defaults: defaults) != nil
}

public func connectWithManager(_ manager: NETunnelProviderManager, logger: Logger? = nil) async throws {
    configureManagerForConnection(manager, logger: logger)
    try await manager.saveToPreferencesSafely()
    try manager.connection.startVPNTunnel()
}

public func connectWithManager(_ manager: NETunnelProviderManager, logger: Logger? = nil, completionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {
    configureManagerForConnection(manager, logger: logger)
    let oneShot = OneShotFlag()
    manager.saveToPreferences { error in
        guard oneShot.claim() else { return }
        if let error {
            completionHandler?(error)
            return
        }
        do {
            try manager.connection.startVPNTunnel()
        } catch {
            completionHandler?(error)
            return
        }
        completionHandler?(nil)
    }
}
