import Combine
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

import EasyTierShared

struct StatusView<Manager: NetworkExtensionManagerProtocol>: View {
    @ObservedObject var manager: Manager
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.horizontalSizeClass) var sizeClass
    @AppStorage("statusRefreshInterval") var statusRefreshInterval: Double = 1.0
    @State var timer = Timer.publish(every: 1.0, on: .main, in: .common)
    @State var timerSubscription: Cancellable?
    @State var status: NetworkStatus?
    @State var trafficTracker = TrafficRateTracker()
    
    @State var selectedInfoKind: InfoKind = .peerInfo
    @State var selectedPeerRoute: SelectedPeerRoute?
    @State var showNodeInfo = false
    @State var showIPInfo = false
    @State var showStunInfo = false
    @State var showNetworkSettings = false
    @State var lastNetworkSettings: TunnelNetworkSettingsSnapshot?
    
    let networkName: String
    
    init(_ name: String, manager: Manager) {
        networkName = name
        _manager = ObservedObject(wrappedValue: manager)
    }
    
    enum InfoKind: Identifiable, CaseIterable {
        var id: Self { self }
        case peerInfo
        case eventLog
        
        var description: LocalizedStringKey {
            switch self {
            case .peerInfo: "peer_info"
            case .eventLog: "event_log"
            }
        }
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                ViewThatFits(in: .horizontal) {
                    doubleComlum
                    singleColumn
                }
            } else {
                singleColumn
            }
        }
        .onAppear {
            refreshStatus()
            startTimer()
        }
        .onDisappear {
            stopTimer()
            trafficTracker.reset()
        }
        .onChange(of: networkName) { _ in
            trafficTracker.reset()
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                refreshStatus()
                startTimer()
            case .inactive, .background:
                stopTimer()
            @unknown default:
                break
            }
        }
        .onChange(of: statusRefreshInterval) { _ in
            guard timerSubscription != nil else { return }
            stopTimer()
            startTimer()
        }
        .onReceive(timer) { _ in
            if [.inactive, .background].contains(scenePhase) {
                stopTimer()
                return
            }
            refreshStatus()
        }
        .sheet(item: $selectedPeerRoute) { selection in
            PeerConnDetailSheet(status: $status, peerRouteID: selection.id)
        }
        .sheet(isPresented: $showNodeInfo) {
            NodeInfoSheet(status: $status)
        }
        .sheet(isPresented: $showIPInfo) {
            IPInfoSheet(status: $status)
        }
        .sheet(isPresented: $showStunInfo) {
            StunInfoSheet(status: $status)
        }
        .sheet(isPresented: $showNetworkSettings) {
            NetworkSettingsSheet(settings: $lastNetworkSettings)
        }
    }
    
    var singleColumn: some View {
        Form {
            Section("device.status") {
                localStatus
            }

            if let error = status?.errorMsg {
                Section("common.error") {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(error)
                    }
                    .foregroundStyle(.red)
                }
            }

            let info = Group {
                Picker(
                    "common.info",
                    selection: $selectedInfoKind
                ) {
                    ForEach(InfoKind.allCases) {
                        kind in
                        Text(kind.description).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                switch (selectedInfoKind) {
                case .peerInfo:
                    peerInfo
                case .eventLog:
                    TimelineLogPanel(events: status?.events ?? [])
                }
            }
#if os(iOS)
            Section("common.info") { info }
#else
            info
#endif
        }
        .formStyle(.grouped)
    }
    
    var doubleComlum: some View {
        HStack(spacing: columnSpacing) {
            Form {
                Section("device.status") {
                    localStatus
                }

                if let error = status?.errorMsg {
                    Section("common.error") {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(error)
                        }
                        .foregroundStyle(.red)
                    }
                }
                
                Section("peer_info") {
                    peerInfo
                }
            }
            .formStyle(.grouped)
            .columnGutter(.trailing)
            .frame(minWidth: columnMinWidth, maxWidth: columnMaxWidth)
            Form {
                Section("event_log") {
                    TimelineLogPanel(events: status?.events ?? [])
                }
            }
            .formStyle(.grouped)
            .columnGutter(.leading)
            .frame(minWidth: columnMinWidth)
        }
    }
    
    var localStatus: some View {
        Group {
            Button {
                manager.fetchLastNetworkSettings { settings in
                    DispatchQueue.main.async {
                        lastNetworkSettings = settings
                        showNetworkSettings = true
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(networkName)
                            .font(.title2)
                            .fontWeight(.bold)
                        Text(status?.myNodeInfo?.version ?? String(localized: "not_available"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusBadge(status: .init(status?.running))
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            
            HStack(spacing: 42) {
                TrafficItem(
                    trafficType: .Rx,
                    bytesPerSecond: trafficTracker.currentRate.rxBytesPerSecond
                )
                TrafficItem(
                    trafficType: .Tx,
                    bytesPerSecond: trafficTracker.currentRate.txBytesPerSecond
                )
            }

            HStack(spacing: 42) {
                Button {
                    showIPInfo = true
                } label: {
                    StatItem(
                        label: "virtual_ipv4",
                        value: LocalizedStringKey(stringLiteral: status?.myNodeInfo?.virtualIPv4?.description ?? "not_available"),
                        icon: "network"
                    )
                }
                .buttonStyle(.plain)
                
                Button {
                    showStunInfo = true
                } label: {
                    StatItem(
                        label: "nat_type",
                        value: status?.myNodeInfo?.stunInfo?.udpNATType.description ?? LocalizedStringKey(stringLiteral: "not_available"),
                        icon: "shield"
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    var peerInfo: some View {
        let overlayOwnerByPeerId = status?.overlayOwnerByPeerId ?? [:]
        let devicePairs = status?.devicePeerRoutePairs ?? []
        let overlayPeers = status?.overlayPeers ?? []

        return Group {
            if let myNodeInfo = status?.myNodeInfo {
                Button {
                    showNodeInfo = true
                } label: {
                    LocalPeerRowView(myNodeInfo: myNodeInfo)
                }
                .buttonStyle(.plain)
            }
            
            ForEach(devicePairs) { pair in
                Button {
                    selectedPeerRoute = SelectedPeerRoute(id: pair.id)
                } label: {
                    RemotePeerRowView(
                        pair: pair,
                        isOverlayNextHop: overlayOwnerByPeerId[pair.route.nextHopPeerId] != nil
                    )
                }
                .buttonStyle(.plain)
            }

            if !overlayPeers.isEmpty {
                DisclosureGroup {
                    ForEach(overlayPeers) { overlay in
                        Button {
                            selectedPeerRoute = SelectedPeerRoute(id: overlay.peerId)
                        } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: "Peer ID \(overlay.peerId)")
                                    .font(.caption)
                                    .monospacedDigit()
                                Spacer()
                                Text(verbatim: "\(String(localized: "status.overlay_owner")) \(overlay.ownerPeerId)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } label: {
                    Text(verbatim: "\(String(localized: "status.overlay_peers")) (\(overlayPeers.count))")
                        .font(.subheadline)
                }
            }
        }
    }

    func refreshStatus() {
        manager.fetchRunningInfo { info in
            let now = Date()
            status = info
            let instanceKey = "\(networkName)|\(TrafficRateTracker.defaultInstanceKey(for: info))"
            trafficTracker.recordSample(status: info, instanceKey: instanceKey, at: now)
        }
    }

    func startTimer() {
        guard timerSubscription == nil else { return }
        let interval = max(0.2, statusRefreshInterval)
        timer = Timer.publish(every: interval, on: .main, in: .common)
        timerSubscription = timer.connect()
    }

    private func stopTimer() {
        timerSubscription?.cancel()
        timerSubscription = nil
    }
}

struct PeerRowView<RightView>: View where RightView: View {
    let color: Color
    let iconSystemName: String
    let hostname: String
    let firstLineText: String
    let secondLineText: String
    @ViewBuilder let rightView: () -> RightView
    
    var body: some View {
        HStack(alignment: .center) {
            // Icon
            ZStack {
                Circle()
                    .fill(color.opacity(0.1))
#if os(iOS)
                    .frame(width: 44, height: 44)
#else
                    .frame(width: 36, height: 36)
#endif
                Image(systemName: iconSystemName)
                    .foregroundStyle(color)
                    .symbolRenderingMode(.monochrome)

            }.padding(.trailing, 8)

            // Info
            VStack(alignment: .leading, spacing: 4) {
                Text(hostname)
                    .font(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)
                
                VStack(alignment: .leading, spacing: 4) {
                    if !firstLineText.isEmpty {
                        Text(firstLineText)
                    }
                    
                    if !secondLineText.isEmpty {
                        Text(secondLineText)
                    }
                }
                .lineLimit(1)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            // Metrics
            rightView()
        }
        .contentShape(Rectangle())
    }
}

struct LocalPeerRowView: View {
    let myNodeInfo: NetworkStatus.MyNodeInfo
    
    var iconSystemName: String {
#if os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .phone:
            "iphone"
        case .pad:
            "ipad"
        case .mac:
            "macbook"
        case .vision:
            "vision.pro"
        default:
            "macmini"
        }
#else
        "macbook"
#endif
    }
    
    var firstLineText: String {
        if let id = myNodeInfo.peerID {
            "ID: \(id)"
        } else { "" }
    }
    
    var secondLineText: String {
        if let ip = myNodeInfo.virtualIPv4?.description {
            "IP: \(ip)"
        } else { "" }
    }
    
    var body: some View {
        PeerRowView(
            color: .green,
            iconSystemName: iconSystemName,
            hostname: myNodeInfo.hostname,
            firstLineText: firstLineText,
            secondLineText: secondLineText,
        ) {
            Text("local")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.secondary.opacity(0.1))
                .clipShape(Capsule())
        }
    }
}

struct RemotePeerRowView: View {
    let pair: NetworkStatus.PeerRoutePair
    var isOverlayNextHop: Bool = false
    
    var isPublicServer: Bool {
        pair.route.featureFlag?.isPublicServer ?? false
    }

    var latency: Double? {
        let latencies = pair.peer?.conns.compactMap {
            $0.stats?.latencyUs
        }
        guard let latencies, !latencies.isEmpty else { return nil }
        return Double(latencies.reduce(0, +)) / Double(latencies.count)
    }

    var lossRate: Double? {
        let lossRates = pair.peer?.conns.compactMap {
            $0.lossRate
        }
        guard let lossRates, !lossRates.isEmpty else { return nil }
        return lossRates.reduce(0, +) / Double(lossRates.count)
    }
    
    var firstLineText: String {
        var infoLine: [String] = []
        infoLine.append("ID: \(String(pair.route.peerId))")
        if let conns = pair.peer?.conns, !conns.isEmpty {
            let types = conns.compactMap(\.tunnel?.tunnelType);
            if !types.isEmpty {
                infoLine.append(Array(Set(types)).sorted().joined(separator: "&").uppercased())
            }
        }
        return infoLine.joined(separator: " ")
    }
    
    var secondLineText: String {
        var infoLine: [String] = []
        if let ip = pair.route.ipv4Addr {
            infoLine.append("IP: \(ip.description)")
            if let _ = pair.route.ipv6Addr {
                infoLine.append("(+IPv6)")
            }
        } else if let ip = pair.route.ipv6Addr {
            infoLine.append("IP: \(ip.description)")
        }
        return infoLine.joined(separator: " ")
    }

    var body: some View {
        PeerRowView(
            color: isPublicServer ? Color.pink : Color.blue,
            iconSystemName: isPublicServer ? "server.rack" : "rectangle.connected.to.line.below",
            hostname: pair.route.hostname,
            firstLineText: firstLineText,
            secondLineText: secondLineText
        ) {
            VStack(alignment: .trailing, spacing: 4) {
                if let latency {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                        Text("\(String(format: "%.1f", latency / 1000.0)) ms")
                            .font(.callout)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    .foregroundStyle(latencyColor(latency))
                }
                
                HStack {
                    let costColor: Color = isOverlayNextHop ? .teal : (pair.route.cost == 1 ? .blue : .purple)
                    Group {
                        if isOverlayNextHop {
                            Text(verbatim: "\(String(localized: "status.overlay")) (\(pair.route.cost))")
                        } else {
                            Text(pair.route.cost == 1 ? "p2p" : "relay_\(pair.route.cost)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(costColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(costColor.opacity(0.1))
                    .clipShape(Capsule())
                    if let lossRate {
                        let lossPercent = String(format: "%.0f", lossRate * 100)
                        Text("loss_rate_format_\(lossPercent)")
                            .font(.caption2)
                            .foregroundStyle(lossRateColor(lossRate))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(lossRateColor(lossRate).opacity(0.1))
                            .clipShape(Capsule())
                    }
                }
            }
        }
    }

    func latencyColor(_ us: Double) -> Color {
        switch us {
        case 0..<100_000: return .green
        case 100_000..<200_000: return .orange
        default: return .red
        }
    }
    
    func lossRateColor(_ rate: Double) -> Color {
        switch rate {
        case 0..<0.02: return .secondary
        case 0.02..<0.1: return .orange
        default: return .red
        }
    }
}

struct SelectedPeerRoute: Identifiable {
    let id: Int
}

struct TrafficItem: View {
    let trafficType: TrafficType
    let bytesPerSecond: Double

    enum TrafficType {
        case Tx
        case Rx
    }

    private var sanitizedSpeed: Double {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return 0 }
        return bytesPerSecond
    }
    
    var unifiedValue: Double {
        let v = sanitizedSpeed
        return switch v {
        case ..<1024:
            v
        case ..<1048576:
            v / 1024
        case ..<1073741824:
            v / 1048576
        case ..<1099511627776:
            v / 1073741824
        default:
            v / 1099511627776
        }
    }
    var unit: String {
        switch sanitizedSpeed {
        case ..<1024:
            "B/s"
        case ..<1048576:
            "KB/s"
        case ..<1073741824:
            "MB/s"
        case ..<1099511627776:
            "GB/s"
        default:
            "TB/s"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch trafficType {
            case .Tx:
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.orange, .orange.opacity(0.3))
                    Text("upload")
                        .foregroundStyle(.orange)
                }
                .font(.subheadline)
            case .Rx:
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.blue.opacity(0.3), .blue)
                    Text("download")
                        .foregroundStyle(.blue)
                }
                .font(.subheadline)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.0f", unifiedValue))
                    .font(.title3)
                    .fontWeight(.medium)
                    .monospacedDigit()
                Text(unit)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatItem: View {
    let label: LocalizedStringKey
    let value: LocalizedStringKey
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if #available(iOS 26.0, macOS 26.0, *) {
                Label(label, systemImage: icon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .labelIconToTitleSpacing(2)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.caption)
                    Text(label)
                        .font(.caption)
                }
                .padding(.leading, 4)
                .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.subheadline)
                .fontWeight(.medium)
                .padding(.horizontal, 8)
        }
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatusBadge: View {
    let status: ActiveStatus

    var badgeColor: Color {
        switch status {
        case .Stopped:
            .red
        case .Running:
            .green
        case .Loading:
            .orange
        }
    }

    enum ActiveStatus: LocalizedStringKey {
        case Stopped = "stopped"
        case Running = "running"
        case Loading = "loading"

        init(_ active: Bool?) {
            if let active {
                self = active ? .Running : .Stopped
            } else {
                self = .Loading
            }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(badgeColor)
                .frame(width: 8, height: 8)
            Text(status.rawValue)
                .font(.caption)
                .fontWeight(.bold)
                .foregroundStyle(badgeColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(badgeColor.opacity(0.1))
        .clipShape(Capsule())
    }
}

#if DEBUG
#Preview("Status Portrait") {
    let manager = MockNEManager()
    StatusView("Example", manager: manager)
        .environmentObject(manager)
}
#endif
