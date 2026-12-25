import Foundation

enum DerpMapImportError: Error, LocalizedError, Equatable {
    case invalidSource
    case fetchFailed
    case timeout
    case tooLarge
    case invalidMap
    case noNodes

    var errorDescription: String? {
        switch self {
        case .invalidSource:
            String(localized: "derp_map.invalid_source")
        case .fetchFailed:
            String(localized: "derp_map.fetch_failed")
        case .timeout:
            String(localized: "derp_map.timeout")
        case .tooLarge:
            String(localized: "derp_map.too_large")
        case .invalidMap:
            String(localized: "derp_map.invalid_map")
        case .noNodes:
            String(localized: "derp_map.no_nodes")
        }
    }
}

enum DerpMapImporter {
    static let maxMapBytes = 1024 * 1024
    static let fetchTimeoutSeconds: TimeInterval = 10

    private struct DerpMapPayload: Decodable {
        let regions: [String: Region]

        enum CodingKeys: String, CodingKey {
            case regions = "Regions"
        }

        struct Region: Decodable {
            let regionID: UInt32
            let nodes: [Node]

            enum CodingKeys: String, CodingKey {
                case regionID = "RegionID"
                case nodes = "Nodes"
            }
        }

        struct Node: Decodable {
            let regionID: UInt32
            let hostName: String
            let derpPort: UInt16?
            let stunOnly: Bool?
            let insecureForTests: Bool?

            enum CodingKeys: String, CodingKey {
                case regionID = "RegionID"
                case hostName = "HostName"
                case derpPort = "DERPPort"
                case stunOnly = "STUNOnly"
                case insecureForTests = "InsecureForTests"
            }
        }
    }

    /// Validates raw user input before importing. Returns `nil` when empty or valid.
    static func validateSource(_ raw: String) -> DerpMapImportError? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.utf8.count > maxMapBytes {
            return .tooLarge
        }
        if trimmed.hasPrefix("{") {
            guard (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil else {
                return .invalidMap
            }
            return nil
        }
        return validateURL(trimmed) == nil ? .invalidSource : nil
    }

    /// Validates an absolute `http://` or `https://` URL without credentials, fragments, or port 0.
    static func validateURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("#"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        let lower = trimmed.lowercased()
        let schemePrefix: String
        if lower.hasPrefix("https://") {
            schemePrefix = "https://"
        } else if lower.hasPrefix("http://") {
            schemePrefix = "http://"
        } else {
            return nil
        }
        let afterScheme = trimmed.dropFirst(schemePrefix.count)
        guard let firstChar = afterScheme.first, firstChar != "/" else {
            return nil
        }
        let authority = afterScheme.prefix { $0 != "/" && $0 != "?" }
        if authority.contains("@") {
            return nil
        }
        if let colonIndex = authority.lastIndex(of: ":") {
            let portPart = authority[authority.index(after: colonIndex)...]
            if !authority.hasSuffix("]") {
                guard !portPart.isEmpty, let port = Int(portPart), port > 0, port <= 65535 else {
                    return nil
                }
            }
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        if let port = components.port, port <= 0 || port > 65535 {
            return nil
        }
        return components.url
    }

    /// Parses a Tailscale/EasyTier DERP map JSON payload into deduplicated `derp://host:port` URLs.
    static func parse(data: Data) throws -> [String] {
        guard data.count <= maxMapBytes else {
            throw DerpMapImportError.tooLarge
        }
        let payload: DerpMapPayload
        do {
            payload = try JSONDecoder().decode(DerpMapPayload.self, from: data)
        } catch {
            throw DerpMapImportError.invalidMap
        }
        guard payload.regions.count <= 256 else {
            throw DerpMapImportError.invalidMap
        }

        var keyedRegions: [(UInt32, DerpMapPayload.Region)] = []
        keyedRegions.reserveCapacity(payload.regions.count)
        for (rawKey, region) in payload.regions {
            guard let id = UInt32(rawKey),
                  id != 0,
                  id == region.regionID,
                  region.nodes.count <= 32 else {
                throw DerpMapImportError.invalidMap
            }
            keyedRegions.append((id, region))
        }
        keyedRegions.sort { $0.0 < $1.0 }

        var peers: [String] = []
        var seen = Set<String>()
        for (id, region) in keyedRegions {
            for node in region.nodes {
                if node.stunOnly == true {
                    continue
                }
                guard node.regionID == id,
                      node.insecureForTests != true,
                      isValidHostName(node.hostName) else {
                    throw DerpMapImportError.invalidMap
                }
                let port = (node.derpPort ?? 0) == 0 ? 443 : node.derpPort!
                let peerURL = "derp://\(node.hostName):\(port)"
                let key = normalizedPeerKey(peerURL)
                if seen.insert(key).inserted {
                    peers.append(peerURL)
                }
            }
        }

        if peers.isEmpty {
            throw DerpMapImportError.noNodes
        }
        return peers
    }

    /// Imports DERP peer URLs from raw JSON or an absolute `http://`/`https://` URL.
    static func importPeers(
        from source: String,
        session: URLSession? = nil
    ) async throws -> [String] {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DerpMapImportError.invalidSource
        }
        guard trimmed.utf8.count <= maxMapBytes else {
            throw DerpMapImportError.tooLarge
        }

        let data: Data
        if trimmed.hasPrefix("{") {
            data = Data(trimmed.utf8)
        } else {
            guard let url = validateURL(trimmed) else {
                throw DerpMapImportError.invalidSource
            }
            data = try await fetch(url: url, session: session)
        }

        return try parse(data: data)
    }

    static func normalizedPeerKey(_ peer: String) -> String {
        let value = peer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.hasPrefix("derp://") else {
            return value
        }
        var rest = String(value.dropFirst("derp://".count))
        if rest.hasSuffix("/") {
            rest.removeLast()
        }
        guard !rest.isEmpty, !rest.contains("/") else {
            return value
        }
        if let colonIndex = rest.lastIndex(of: ":") {
            let host = rest[..<colonIndex]
            let portPart = rest[rest.index(after: colonIndex)...]
            if !host.isEmpty, let port = Int(portPart) {
                return "derp://\(host):\(port)"
            }
            return value
        }
        return "derp://\(rest):443"
    }

    static func mergePeers(
        imported: [String],
        into existing: inout [NetworkProfile.PeerSetting]
    ) -> (added: Int, skipped: Int) {
        var known = Set(existing.map { normalizedPeerKey($0.uri) })
        var added = 0
        for url in imported {
            let key = normalizedPeerKey(url)
            guard known.insert(key).inserted else { continue }
            existing.append(NetworkProfile.PeerSetting(uri: url))
            added += 1
        }
        return (added, imported.count - added)
    }

    private static func isValidHostName(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else {
            return false
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard !label.isEmpty,
                  label.count <= 63,
                  !label.hasPrefix("-"),
                  !label.hasSuffix("-") else {
                return false
            }
            for byte in label.utf8 {
                let isAlnum = (byte >= 0x30 && byte <= 0x39)
                    || (byte >= 0x41 && byte <= 0x5A)
                    || (byte >= 0x61 && byte <= 0x7A)
                if !isAlnum && byte != 0x2D {
                    return false
                }
            }
        }
        return true
    }

    private static func fetch(url: URL, session: URLSession?) async throws -> Data {
        let activeSession: URLSession
        let ownsSession: Bool
        if let session {
            activeSession = session
            ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = fetchTimeoutSeconds
            config.timeoutIntervalForResource = fetchTimeoutSeconds
            activeSession = URLSession(configuration: config)
            ownsSession = true
        }
        defer {
            if ownsSession {
                activeSession.finishTasksAndInvalidate()
            }
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = fetchTimeoutSeconds

        do {
            let (bytes, response) = try await activeSession.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                throw DerpMapImportError.fetchFailed
            }
            if httpResponse.expectedContentLength > Int64(maxMapBytes) {
                throw DerpMapImportError.tooLarge
            }

            var data = Data()
            for try await byte in bytes {
                if data.count >= maxMapBytes {
                    throw DerpMapImportError.tooLarge
                }
                data.append(byte)
            }
            return data
        } catch let error as DerpMapImportError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw DerpMapImportError.timeout
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DerpMapImportError.fetchFailed
        }
    }
}
