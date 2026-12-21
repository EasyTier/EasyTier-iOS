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
    case preview = "preview"

    public var id: String { rawValue }
    public static let defaultVersion: EasyTierCoreVersion = .stable
    public static let storageKey: String = "coreVersion"

    public var versionNumber: String {
        switch self {
        case .stable: return EasyTierGeneratedCoreVersions.stable
        case .preview: return EasyTierGeneratedCoreVersions.preview
        }
    }

    public var commitID: String? {
        switch self {
        case .stable: return EasyTierGeneratedCoreVersions.stableCommit
        case .preview: return EasyTierGeneratedCoreVersions.previewCommit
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
        case .preview: return "\(APP_BUNDLE_ID).tunnel.preview"
        }
    }

    public var localizedProfileDescription: String {
        switch self {
        case .stable: return "EasyTier"
        case .preview: return "EasyTier Preview"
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

private let sharedNELogger = Logger(subsystem: APP_BUNDLE_ID, category: "ne.prefs")

final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !fired else { return false }
        fired = true
        return true
    }
}

/// 一次性 continuation 封装，确保最多 resume 一次并忽略后续重复回调。
/// 用于防护系统框架（例如 iOS 27.2.1 下的 NEVPNManager.saveToPreferencesWithCompletionHandler:）
/// 重复触发 completion block 导致 Swift 自动桥接 continuation 二次 resume 崩溃。
public final class OneShotContinuationBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private let operation: String
    private var continuation: CheckedContinuation<T, any Error>?

    public init(_ continuation: CheckedContinuation<T, any Error>, operation: String) {
        self.continuation = continuation
        self.operation = operation
    }

    @discardableResult
    public func resume(returning value: sending T) -> Bool {
        lock.lock()
        guard let continuation else {
            lock.unlock()
            sharedNELogger.warning("Ignored duplicate completion for \(self.operation, privacy: .public)")
            return false
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
        return true
    }

    @discardableResult
    public func resume(throwing error: any Error) -> Bool {
        lock.lock()
        guard let continuation else {
            lock.unlock()
            sharedNELogger.warning("Ignored duplicate error completion for \(self.operation, privacy: .public)")
            return false
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(throwing: error)
        return true
    }
}

public func withOneShotCheckedThrowingContinuation<T>(
    operation: String,
    _ body: (OneShotContinuationBox<T>) -> Void
) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        let box = OneShotContinuationBox(continuation, operation: operation)
        body(box)
    }
}

func withOneShotCompletion(
    operation: String,
    _ invoke: (@escaping @Sendable ((any Error)?) -> Void) -> Void
) async throws {
    let _: Void = try await withOneShotCheckedThrowingContinuation(operation: operation) { box in
        invoke { error in
            if let error {
                box.resume(throwing: error)
            } else {
                box.resume(returning: ())
            }
        }
    }
}

private struct UncheckedSendableValue<Value>: @unchecked Sendable {
    let value: Value
}

func withOneShotManagersContinuation(
    operation: String,
    _ invoke: (@escaping @Sendable ([NETunnelProviderManager]?, (any Error)?) -> Void) -> Void
) async throws -> [NETunnelProviderManager] {
    let boxed: UncheckedSendableValue<[NETunnelProviderManager]> =
        try await withOneShotCheckedThrowingContinuation(operation: operation) { box in
            invoke { managers, error in
                if let error {
                    box.resume(throwing: error)
                } else {
                    box.resume(returning: UncheckedSendableValue(value: managers ?? []))
                }
            }
        }
    return boxed.value
}

func oneShotCompletionHandler(
    operation: String,
    _ handler: @escaping @Sendable ((any Error)?) -> Void
) -> @Sendable ((any Error)?) -> Void {
    let gate = OneShotGate()
    return { error in
        guard gate.claim() else {
            sharedNELogger.warning("Ignored duplicate completion for \(operation, privacy: .public)")
            return
        }
        handler(error)
    }
}

public extension NEVPNManager {
    /// 安全保存 VPN 偏好配置，防止底层重复触发 completionHandler 导致崩溃。
    func saveToPreferencesSafely() async throws {
        try await withOneShotCompletion(operation: "NEVPNManager.saveToPreferences") { completion in
            self.saveToPreferences(completionHandler: completion)
        }
    }

    /// 安全删除 VPN 偏好配置，防止底层重复触发 completionHandler 导致崩溃。
    func removeFromPreferencesSafely() async throws {
        try await withOneShotCompletion(operation: "NEVPNManager.removeFromPreferences") { completion in
            self.removeFromPreferences(completionHandler: completion)
        }
    }
}

public extension NETunnelProviderManager {
    /// 安全加载全部隧道配置，防止底层重复触发 completionHandler 导致崩溃。
    static func loadAllFromPreferencesSafely() async throws -> [NETunnelProviderManager] {
        try await withOneShotManagersContinuation(operation: "NETunnelProviderManager.loadAllFromPreferences") { completion in
            self.loadAllFromPreferences(completionHandler: completion)
        }
    }
}

public func connectWithManager(_ manager: NETunnelProviderManager, logger: Logger? = nil) async throws {
    configureManagerForConnection(manager, logger: logger)
    try await manager.saveToPreferencesSafely()
    try manager.connection.startVPNTunnel()
}

public func connectWithManager(_ manager: NETunnelProviderManager, logger: Logger? = nil, completionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {
    configureManagerForConnection(manager, logger: logger)
    manager.saveToPreferences(completionHandler: oneShotCompletionHandler(operation: "connectWithManager.saveToPreferences") { error in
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
    })
}
