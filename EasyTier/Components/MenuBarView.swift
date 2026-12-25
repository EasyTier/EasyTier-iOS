#if os(macOS)
import AppKit
import EasyTierShared
import NetworkExtension
import SwiftUI

struct MenuBarView<Manager: NetworkExtensionManagerProtocol>: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var manager: Manager
    @AppStorage(
        "selectedProfileName",
        store: UserDefaults(suiteName: APP_GROUP_ID)
    ) private var selectedProfileName: String?

    @State private var isPerformingAction = false
    @State private var errorMessage: String?
    @State private var status: NetworkStatus?
    @State private var trafficTracker = TrafficRateTracker()
    @State private var webStatus: TunnelInstanceStatus?
    @State private var statusRequest: UInt64 = 0
    @AppStorage("connectionMode", store: UserDefaults(suiteName: APP_GROUP_ID))
    private var connectionMode = EasyTierConnectionMode.local.rawValue
    @AppStorage("webManagementServer", store: UserDefaults(suiteName: APP_GROUP_ID))
    private var webServer = ""
    @AppStorage("VPNConfig", store: UserDefaults(suiteName: APP_GROUP_ID))
    private var savedVPNConfigData: Data?
    @State private var errorObserver: DarwinNotificationObserver?

    private var isConnected: Bool {
        [.connected, .disconnecting, .reasserting].contains(manager.status)
    }

    private var isPending: Bool {
        isPerformingAction || [.connecting, .disconnecting, .reasserting].contains(manager.status)
    }

    private var canConnect: Bool {
        if isConnected { return true }
        guard let savedVPNConfigData,
              let options = try? JSONDecoder().decode(EasyTierOptions.self, from: savedVPNConfigData) else {
            return false
        }
        if connectionMode == EasyTierConnectionMode.web.rawValue {
            let server = options.webManagement?.server.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return options.mode == .web
                && !webServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !server.isEmpty
        }
        return !(selectedProfileName ?? "").isEmpty
            && options.mode == .local
            && !options.config.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var statusColor: Color {
        switch manager.status {
        case .connected:
            return .green
        case .connecting, .reasserting, .disconnecting:
            return .orange
        case .invalid, .disconnected:
            return .secondary
        @unknown default:
            return .secondary
        }
    }

    private var statusText: String {
        if manager.isLoading {
            return String(localized: "menubar.status.loading")
        }

        switch manager.status {
        case .invalid:
            return String(localized: "menubar.status.not_configured")
        case .disconnected:
            return String(localized: "menubar.status.disconnected")
        case .connecting:
            return String(localized: "menubar.status.connecting")
        case .connected:
            return String(localized: "menubar.status.connected")
        case .reasserting:
            return String(localized: "menubar.status.reconnecting")
        case .disconnecting:
            return String(localized: "menubar.status.disconnecting")
        @unknown default:
            return String(localized: "menubar.status.unknown")
        }
    }

    private var networkName: String {
        if connectionMode == EasyTierConnectionMode.web.rawValue {
            return webStatus?.networkName ?? webStatus?.instanceName ?? String(localized: "web_management.title")
        }
        return selectedProfileName ?? "EasyTier"
    }

    private var virtualIPv4: String {
        status?.myNodeInfo?.virtualIPv4?.description ?? String(localized: "not_available")
    }

    private var peerCount: String {
        String(status?.devicePeerRoutePairs.count ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            statusPanel

            if let message = errorMessage ?? webStatus?.error ?? status?.errorMsg {
                Divider()
                errorPanel(message)
            }

            Divider()
            actionPanel
        }
        .frame(width: 340)
        .task {
            if manager.isLoading {
                try? await manager.load()
            }
            await refreshStatusLoop()
        }
        .onChange(of: manager.status) { _ in refreshStatus() }
        .onChange(of: connectionMode) { _ in
            status = nil
            trafficTracker.reset()
            webStatus = nil
            errorMessage = nil
            refreshStatus()
        }
        .onAppear {
            errorObserver = DarwinNotificationObserver(name: "\(APP_BUNDLE_ID).error") {
                let defaults = UserDefaults(suiteName: APP_GROUP_ID)
                if let msg = defaults?.string(forKey: "TunnelLastError") {
                    DispatchQueue.main.async {
                        self.errorMessage = msg
                    }
                }
            }
        }
        .onDisappear {
            statusRequest &+= 1
            trafficTracker.reset()
            errorObserver = nil
        }
    }

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text(networkName)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(statusText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }

            if isConnected {
                HStack(spacing: 24) {
                    TrafficItem(
                        trafficType: .Rx,
                        bytesPerSecond: trafficTracker.currentRate.rxBytesPerSecond
                    )
                    TrafficItem(
                        trafficType: .Tx,
                        bytesPerSecond: trafficTracker.currentRate.txBytesPerSecond
                    )
                }

                HStack(spacing: 10) {
                    compactStat(
                        title: String(localized: "virtual_ipv4"),
                        value: virtualIPv4,
                        systemImage: "network"
                    )
                    compactStat(
                        title: String(localized: "peer_info"),
                        value: peerCount,
                        systemImage: "person.2"
                    )
                }
            }
        }
        .padding(14)
    }

    private var actionPanel: some View {
        HStack(spacing: 8) {
            Button(role: isConnected ? .destructive : nil) {
                toggleConnection()
            } label: {
                Label(
                    isConnected ? "vpn_disconnect" : "vpn_connect",
                    systemImage: isConnected ? "stop.fill" : "play.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(MenuBarActionButtonStyle(variant: .prominent(isConnected ? .red : .accentColor)))
            .disabled(manager.isLoading || isPending || !canConnect)

            Button {
                openMainWindow()
            } label: {
                Image(systemName: "macwindow")
            }
            .buttonStyle(MenuBarActionButtonStyle(variant: .secondary, width: 32))
            .help(String(localized: "menubar.open"))
            .keyboardShortcut("o")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(MenuBarActionButtonStyle(variant: .secondary, width: 32))
            .help(String(localized: "menubar.quit"))
            .keyboardShortcut("q")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func compactStat(title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func errorPanel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
    }

    private func toggleConnection() {
        guard !isPending else { return }
        isPerformingAction = true
        errorMessage = nil

        Task { @MainActor in
            if isConnected {
                await manager.disconnect()
            } else {
                do {
                    try await manager.connect()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            isPerformingAction = false
        }
    }

    private func openMainWindow() {
        let app = NSApplication.shared
        if app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
        }
        openWindow(id: "main")
        Self.activateApp(app)

        Task { @MainActor in
            await Task.yield()
            for attempt in 0..<5 {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                Self.activateApp(app)
                if let window = Self.findMainWindow(in: app) {
                    if window.isMiniaturized {
                        window.deminiaturize(nil)
                    }
                    window.orderFrontRegardless()
                    window.makeKeyAndOrderFront(nil)
                    if app.isActive && window.isKeyWindow {
                        break
                    }
                }
            }
        }
    }

    @MainActor
    private static func activateApp(_ app: NSApplication) {
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(ignoringOtherApps: true)
        }
        NSRunningApplication.current.activate(options: .activateAllWindows)
    }

    @MainActor
    private static func findMainWindow(in app: NSApplication) -> NSWindow? {
        let candidates = app.windows.filter { window in
            if let identifier = window.identifier?.rawValue {
                return identifier == "main" || identifier.hasPrefix("main-")
            }
            return window.canBecomeMain && !(window is NSPanel)
        }
        return candidates.first { $0.isVisible || $0.isMiniaturized } ?? candidates.first
    }

    private func refreshStatus() {
        statusRequest &+= 1
        let request = statusRequest
        let mode = connectionMode
        let connectionStatus = manager.status
        guard isConnected else {
            status = nil
            trafficTracker.reset()
            webStatus = nil
            return
        }

        if mode == EasyTierConnectionMode.web.rawValue {
            manager.fetchWebManagementStatus { info in
                DispatchQueue.main.async {
                    guard statusRequest == request, connectionMode == mode,
                          manager.status == connectionStatus, isConnected else { return }
                    webStatus = info
                    if info?.status != .running {
                        status = nil
                        trafficTracker.reset()
                    }
                }
            }
        } else {
            webStatus = nil
        }
        manager.fetchRunningInfo { info in
            DispatchQueue.main.async {
                guard statusRequest == request, connectionMode == mode,
                      manager.status == connectionStatus, isConnected else { return }
                let now = Date()
                status = info
                let instanceKey = "\(networkName)|\(TrafficRateTracker.defaultInstanceKey(for: info))"
                trafficTracker.recordSample(status: info, instanceKey: instanceKey, at: now)
            }
        }
    }

    private func refreshStatusLoop() async {
        while !Task.isCancelled {
            refreshStatus()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

private struct MenuBarActionButtonStyle: ButtonStyle {
    enum Variant {
        case prominent(Color)
        case secondary
    }

    let variant: Variant
    var width: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, variant: variant, width: width)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let variant: Variant
        let width: CGFloat?

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        private var isProminent: Bool {
            if case .prominent = variant { return true }
            return false
        }

        private var foregroundColor: Color {
            isProminent ? .white : .primary
        }

        private var backgroundFill: Color {
            switch variant {
            case .prominent(let color):
                return color.opacity(configuration.isPressed ? 0.78 : (isHovering ? 0.9 : 1.0))
            case .secondary:
                return Color.primary.opacity(configuration.isPressed ? 0.22 : (isHovering ? 0.16 : 0.10))
            }
        }

        private var borderColor: Color {
            isProminent ? Color.white.opacity(0.14) : Color.primary.opacity(0.08)
        }

        var body: some View {
            configuration.label
                .font(isProminent ? .subheadline.weight(.medium) : .subheadline)
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, width == nil ? 10 : 0)
                .frame(width: width, height: 26)
                .background(backgroundFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 0.5)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(isEnabled ? 1.0 : 0.45)
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
#endif
