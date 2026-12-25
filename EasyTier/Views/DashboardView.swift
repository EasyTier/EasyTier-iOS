import SwiftUI
import Combine
import NetworkExtension
import os
import TOML
import UniformTypeIdentifiers
import EasyTierShared
#if os(iOS)
import UIKit
#else
import AppKit
import SystemConfiguration
#endif

private let dashboardLogger = Logger(subsystem: APP_BUNDLE_ID, category: "main.dashboard")
private let autoSaveInterval: UInt64 = 1_200_000_000

private struct ProfileTextDraft: Identifiable {
    let id = UUID()
    let text: String
}

private struct ProfileSyncTrigger: Hashable {
    let mode: EasyTierConnectionMode
    let selectedProfileName: String?
}

private struct EditModeAwareConfirmationButton: View {
#if os(iOS)
    @Environment(\.editMode) private var editMode
#endif

    let action: () -> Void

    var body: some View {
#if os(iOS)
        if editMode?.wrappedValue.isEditing != true {
            Button(action: action) {
                Image(systemName: "checkmark")
            }
            .buttonStyle(.borderedProminent)
        }
#else
        Button(action: action) {
            Image(systemName: "checkmark")
        }
        .buttonStyle(.borderedProminent)
#endif
    }
}

private struct ProfileTextEditor: View {
    @State private var text: String

    let onCancel: () -> Void
    let onSave: (String) -> Void

    init(text: String, onCancel: @escaping () -> Void, onSave: @escaping (String) -> Void) {
        _text = State(initialValue: text)
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
            }
            .navigationTitle("edit_config")
            .adaptiveNavigationBarTitleInline()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("save") {
                        onSave(text)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct DashboardView<Manager: NetworkExtensionManagerProtocol>: View {
    @Environment(\.scenePhase) var scenePhase
    @ObservedObject var manager: Manager
    @ObservedObject var selectedSession: SelectedProfileSession
    
    @AppStorage("selectedProfileName", store: UserDefaults(suiteName: APP_GROUP_ID)) var lastSelected: String?
    @AppStorage("connectionMode", store: UserDefaults(suiteName: APP_GROUP_ID)) var connectionModeRaw = EasyTierConnectionMode.local.rawValue
    @AppStorage("webManagementServer", store: UserDefaults(suiteName: APP_GROUP_ID)) var webServer = ""
    @AppStorage("webManagementHostname", store: UserDefaults(suiteName: APP_GROUP_ID)) var webHostname = ""
    @AppStorage("webManagementMachineID", store: UserDefaults(suiteName: APP_GROUP_ID)) var webMachineID = ""
    @AppStorage("webManagementSecureMode", store: UserDefaults(suiteName: APP_GROUP_ID)) var webSecureMode = false

    @State var currentProfile: NetworkProfile
    @State var isLocalPending = false
    @State var profileSynchronizationID: UUID?

    @State var showManageSheet = false
    @State var showNewNetworkAlert = false
    @State var newNetworkInput = ""
    @State var showEditConfigNameAlert = false
    @State var editConfigNameInput = ""
    @State var editingProfileName: String?

    @State var showImportPicker = false
#if os(iOS)
    @State var exportURL: IdentifiableURL?
#endif
    @State private var editDraft: ProfileTextDraft?

    @State var errorMessage: TextItem?
    @State var showConflictAlert = false
    @State var conflictConfigName: String?
    @State var conflictDetails: String = ""
    @State var migrationNotice: ConfigMigrationNotice?

    @State var darwinObserver: DarwinNotificationObserver? = nil
    @State var webDarwinObserver: DarwinNotificationObserver? = nil
    @State var autoSaveTask: Task<Void, Never>? = nil
    @State var webStatus: TunnelInstanceStatus?
    @State private var webStatusRequest: UInt64 = 0
    @State private var isSwitchingMode = false
    
    init(manager: Manager, selectedSession: SelectedProfileSession) {
        _manager = ObservedObject(wrappedValue: manager)
        _selectedSession = ObservedObject(wrappedValue: selectedSession)
        _currentProfile = State(initialValue: selectedSession.session?.document.profile ?? NetworkProfile())
    }

    struct ProfileEntry: Identifiable, Equatable {
        var id: String { configName }
        var configName: String
        var profile: NetworkProfile?
    }

    var isTunnelActive: Bool {
        [.connecting, .connected, .disconnecting, .reasserting].contains(manager.status)
    }
    var isConnected: Bool {
        [.connected, .disconnecting, .reasserting].contains(manager.status)
    }
    var isPending: Bool {
        isSwitchingMode || isLocalPending || isSynchronizingProfile
            || [.connecting, .disconnecting, .reasserting].contains(manager.status)
    }

    var connectionMode: EasyTierConnectionMode {
        EasyTierConnectionMode(rawValue: connectionModeRaw) ?? .local
    }

    private var profileSyncTrigger: ProfileSyncTrigger {
        ProfileSyncTrigger(mode: connectionMode, selectedProfileName: lastSelected)
    }

    private var shouldPollWebStatus: Bool {
        connectionMode == .web && isConnected && scenePhase == .active
    }

    private var defaultWebHostname: String {
#if os(iOS)
        UIDevice.current.name
#else
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
#endif
    }

    var connectionDefaults: UserDefaults? { UserDefaults(suiteName: APP_GROUP_ID) }

    var connectionModeBinding: Binding<EasyTierConnectionMode> {
        Binding(
            get: { connectionMode },
            set: { mode in
                guard !isConnected, !isPending, mode != connectionMode else { return }
                isSwitchingMode = true
                if mode == .web {
                    let previousMode = connectionMode
                    let selection = lastSelected
                    let session = selectedSession.session
                    Task { @MainActor in
                        defer { isSwitchingMode = false }
                        autoSaveTask?.cancel()
                        autoSaveTask = nil
                        guard await saveProfile(saveOptions: false) else { return }
                        guard !Task.isCancelled,
                              !isTunnelActive,
                              !isLocalPending,
                              !isSynchronizingProfile,
                              connectionMode == previousMode,
                              lastSelected == selection,
                              selectedSession.session === session else { return }
                        saveWebOptions()
                        connectionModeRaw = mode.rawValue
                    }
                } else {
                    Task { @MainActor in
                        defer { isSwitchingMode = false }
                        _ = await prepareLocalConnection {
                            connectionModeRaw = mode.rawValue
                        }
                    }
                }
            }
        )
    }

    var mainView: some View {
        Group {
            if connectionMode == .web {
                webManagementView
            } else if hasSelectedProfile {
                if isConnected {
                    StatusView(currentProfile.networkName, manager: manager)
                } else {
                    NetworkEditView(profile: $currentProfile)
                        .disabled(isPending)
                }
            } else {
                VStack {
                    Spacer()
                    Image(systemName: "network.slash")
                        .resizable()
                        .frame(width: 64, height: 64)
                        .foregroundStyle(Color.accentColor)
                    Text("no_network_selected")
                    Spacer()
                }
                .frame(maxWidth: .infinity)
#if os(iOS)
                .background(Color(.systemGroupedBackground))
#endif
            }
        }
    }

    @ViewBuilder
    var webManagementView: some View {
        if isConnected, webStatus?.status == .running {
            StatusView(webStatus?.networkName ?? webStatus?.instanceName ?? String(localized: "web_management.title"), manager: manager)
        } else if isConnected {
            Form {
                Section("web_management.title") {
                    LabeledContent("web_management.status.label", value: webStatusLabel)
                    if let instanceName = webStatus?.instanceName, !instanceName.isEmpty {
                        LabeledContent("web_management.instance", value: instanceName)
                    }
                    if let error = webStatus?.error, !error.isEmpty {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            WebManagementEditView(
                server: $webServer,
                hostname: $webHostname,
                machineID: $webMachineID,
                secureMode: $webSecureMode,
                onSave: saveWebOptions
            )
            .disabled(isPending)
        }
    }

    var webStatusLabel: String {
        switch webStatus?.status {
        case .connectingServer: return String(localized: "web_management.status.connecting_server")
        case .idle, .waitingConfig: return String(localized: "web_management.status.waiting_config")
        case .starting: return String(localized: "menubar.status.connecting")
        case .running: return String(localized: "running")
        case .error: return String(localized: "common.error")
        case nil: return String(localized: "web_management.status.connecting_server")
        }
    }

    func ensureWebIdentity() {
        if webMachineID.isEmpty {
            webMachineID = UUID().uuidString.lowercased()
        }
        if webHostname.isEmpty {
            webHostname = defaultWebHostname
        }
    }

    func saveWebOptions() {
        let trimmedServer = webServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedServer.isEmpty else {
            clearConnectionOptions()
            return
        }
        if webMachineID.isEmpty {
            webMachineID = UUID().uuidString.lowercased()
        }
        let trimmedHostname = webHostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveHostname = trimmedHostname.isEmpty ? defaultWebHostname : trimmedHostname
        var options = EasyTierOptions()
        options.mode = .web
        options.webManagement = WebManagementOptions(
            server: trimmedServer,
            machineID: webMachineID,
            hostname: effectiveHostname,
            secureMode: webSecureMode
        )
        if let raw = UserDefaults.standard.string(forKey: "logLevel"),
           let level = LogLevel(rawValue: raw) {
            options.logLevel = level
        }
        if UserDefaults.standard.object(forKey: "logMaxSizeMB") != nil {
            options.logMaxSizeMB = max(0, UserDefaults.standard.integer(forKey: "logMaxSizeMB"))
        }
        NetworkExtensionManager.saveOptions(options)
    }

    func refreshWebStatus() {
        webStatusRequest &+= 1
        let request = webStatusRequest
        guard connectionMode == .web, isConnected else {
            webStatus = nil
            return
        }
        manager.fetchWebManagementStatus { status in
            DispatchQueue.main.async {
                guard self.webStatusRequest == request, self.connectionMode == .web, self.isConnected else { return }
                self.webStatus = status
            }
        }
    }

    func createProfile() {
        let baseName = newNetworkInput.isEmpty ? String(localized: "new_network") : newNetworkInput
        guard let sanitizedName = availableConfigName(baseName) else { return }
        let profile = NetworkProfile()
        Task { @MainActor in
            do {
                try ProfileStore.save(profile, named: sanitizedName)
                await loadProfile(sanitizedName)
            } catch {
                dashboardLogger.error("create profile failed: \(error)")
                errorMessage = .init(error.localizedDescription)
            }
        }
    }

    var manageSheet: some View {
        NavigationStack {
            Form {
                Section("web_management.connection_mode") {
                    Picker("web_management.connection_mode", selection: connectionModeBinding) {
                        Text("web_management.mode.local").tag(EasyTierConnectionMode.local)
                        Text("web_management.title").tag(EasyTierConnectionMode.web)
                    }
                    .pickerStyle(.segmented)
                    .disabled(isPending || isConnected)
                }
                if connectionMode == .local {
                Section("network") {
                    let profiles = ProfileStore.loadIndexOrEmpty().map{ IdenticalTextItem($0) }
                    ForEach(profiles) { item in
                        HStack {
                            Text(item.id)
                                .foregroundColor(.primary)
                            Spacer()
                            if selectedSession.session?.name == item.id {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {  
                            if selectedSession.session?.name == item.id {
                                Task { @MainActor in
                                    await closeSelectedSession()
                                }
                            } else {
                                Task { @MainActor in
                                    await loadProfile(item.id)
                                }
                            }
                        }
                        .contextMenu {
                            Button {
                                editingProfileName = item.id
                                editConfigNameInput = item.id
                                showEditConfigNameAlert = true
                            } label: {
                                Label("rename", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                Task { @MainActor in
                                    do {
                                        if selectedSession.session?.name == item.id {
                                            await closeSelectedSession(save: false)
                                        }
                                        try ProfileStore.deleteProfile(named: item.id)
                                    } catch {
                                        dashboardLogger.error("delete profile failed: \(error)")
                                        errorMessage = .init(error.localizedDescription)
                                    }
                                }
                            } label: {
                                Label("delete", systemImage: "trash")
                                    .tint(.red)
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                editingProfileName = item.id
                                editConfigNameInput = item.id
                                showEditConfigNameAlert = true
                            } label: {
                                Label("rename", systemImage: "pencil")
                            }
                            .tint(.orange)
                        }
                    }
                    .onDelete { indexSet in
                        withAnimation {
                            for index in indexSet {
                                Task { @MainActor in
                                    do {
                                        if selectedSession.session?.name == profiles[index].id {
                                            await closeSelectedSession(save: false)
                                        }
                                        try ProfileStore.deleteProfile(named: profiles[index].id)
                                    } catch {
                                        dashboardLogger.error("delete profile failed: \(error)")
                                        errorMessage = .init(error.localizedDescription)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("device.management") {
                    Button {
                        showNewNetworkAlert = true
                    } label: {
                        HStack(spacing: 12) {
                            if #available(iOS 18.0, *) {
                                Image(systemName: "document.badge.plus")
                            } else {
                                Image(systemName: "plus.app")
                            }
                            Text("profile.create_network")
                        }
                    }
#if os(macOS)
                    .buttonStyle(.borderless)
                    .tint(.accentColor)
#endif
                    Button {
                        presentEditInText()
                    } label: {
                        HStack(spacing: 12) {
                            if #available(iOS 18.4, *) {
                                Image(systemName: "long.text.page.and.pencil")
                            } else {
                                Image(systemName: "square.and.pencil")
                            }
                            Text("profile.edit_in_text")
                        }
                    }
#if os(macOS)
                    .buttonStyle(.borderless)
                    .tint(.accentColor)
#endif
                    Button {
                        showImportPicker = true
                    } label: {
                        HStack(spacing: 12) {
                            if #available(iOS 18.0, *) {
                                Image(systemName: "arrow.down.document")
                            } else {
                                Image(systemName: "square.and.arrow.down")
                            }
                            Text("profile.import_config")
                        }
                    }
#if os(macOS)
                    .buttonStyle(.borderless)
                    .tint(.accentColor)
#endif
                    Button {
                        exportSelectedProfile()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "square.and.arrow.up")
                            Text("profile.export_config")
                        }
                    }
#if os(macOS)
                    .buttonStyle(.borderless)
                    .tint(.accentColor)
#endif
                }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("device.management")
            .adaptiveNavigationBarTitleInline()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    EditModeAwareConfirmationButton {
                        showManageSheet = false
                    }
                }
            }
            .listEditingToolbar(
                isVisible: connectionMode == .local && !ProfileStore.loadIndexOrEmpty().isEmpty,
                placement: .cancellationAction
            )
            .alert("add_new_network", isPresented: $showNewNetworkAlert) {
                TextField("config_name", text: $newNetworkInput)
                    .adaptiveNoTextInputAutocapitalization()
                if #available(iOS 26.0, macOS 26.0, *) {
                    Button(role: .cancel) {}
                    Button("network.create", role: .confirm, action: createProfile)
                } else {
                    Button("common.cancel") {}
                    Button("network.create", action: createProfile)
                }
            }
            .alert("edit_config_name", isPresented: $showEditConfigNameAlert) {
                TextField("config_name", text: $editConfigNameInput)
                    .adaptiveNoTextInputAutocapitalization()
                Button("common.cancel") {}
                Button("save") {
                    commitConfigNameEdit()
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            mainView
                .navigationTitle(connectionMode == .web ? String(localized: "web_management.title") : (selectedSession.session?.name ?? String(localized: "select_network")))
            .toolbar {
                ToolbarItem(placement: ToolbarLeading) {
                    Button("select_network", systemImage: "chevron.up.chevron.down") {
                        showManageSheet = true
                    }
                    .disabled(isPending || isConnected)
                }
                ToolbarItem(placement: ToolbarTrailing) {
                    Button {
                        guard !isPending else { return }
                        isLocalPending = true
                        Task { @MainActor in
                            if isConnected {
                                await manager.disconnect()
                            } else {
                                let ready: Bool
                                if connectionMode == .web {
                                    saveWebOptions()
                                    ready = true
                                } else {
                                    do {
                                        try currentProfile.validateForConnection()
                                        let snapshot = currentProfile
                                        let saved = await saveProfile()
                                        ready = saved && currentProfile == snapshot && currentProfile.canConnect
                                    } catch {
                                        errorMessage = .init(error.localizedDescription)
                                        ready = false
                                    }
                                }
                                if ready {
                                    do {
                                        try await manager.connect()
                                    } catch {
                                        dashboardLogger.error("connect failed: \(error)")
                                        errorMessage = .init(error.localizedDescription)
                                    }
                                }
                            }
                            isLocalPending = false
                        }
                    } label: {
                        Label(
                            isConnected ? "vpn_disconnect" : "vpn_connect",
                            systemImage: isConnected ? "cable.connector.slash" : "cable.connector"
                        )
                        .adaptiveToolbarLabelStyle(padding: 10)
                    }
                    .disabled(
                        (connectionMode == .local && !hasSelectedProfile && !isConnected)
                            || (connectionMode == .web && webServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isConnected)
                            || manager.isLoading
                            || isPending
                    )
#if os(iOS)
                    .buttonStyle(.plain)
#endif
                    .foregroundStyle(isConnected ? Color.red : Color.accentColor)
                    .animation(.interactiveSpring, value: [isConnected, isPending])
                }
                .adaptiveVerticalPreferred()
            }
        }
        .onAppear {
            Task { @MainActor in
                try? await manager.load()
                ensureWebIdentity()
            }
            // Register Darwin notification observer for tunnel errors
            darwinObserver = DarwinNotificationObserver(name: "\(APP_BUNDLE_ID).error") {
                // Read the latest error from shared App Group defaults
                let defaults = UserDefaults(suiteName: APP_GROUP_ID)
                if let msg = defaults?.string(forKey: "TunnelLastError") {
                    DispatchQueue.main.async {
                        dashboardLogger.error("core stopped: \(msg)")
                        self.errorMessage = .init(msg)
                    }
                }
            }
            webDarwinObserver = DarwinNotificationObserver(name: "\(APP_BUNDLE_ID).web-management") {
                DispatchQueue.main.async { self.refreshWebStatus() }
            }
        }
        .task(id: shouldPollWebStatus) {
            guard shouldPollWebStatus else {
                if connectionMode != .web || !isConnected {
                    webStatus = nil
                }
                return
            }
            while !Task.isCancelled {
                refreshWebStatus()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: scenePhase) { newPhase in
            guard [.inactive, .background].contains(newPhase) else { return }
            Task { @MainActor in
                autoSaveTask?.cancel()
                autoSaveTask = nil
                if connectionMode == .local {
                    await saveProfile()
                } else {
                    saveWebOptions()
                }
            }
        }
        .onChange(of: connectionModeRaw) { _ in
            // External changes (e.g. Shortcuts) already saved their own options.
            refreshWebStatus()
        }
        .task(id: profileSyncTrigger) {
            await synchronizeSelectedProfile()
        }
        .onChange(of: selectedSession.session) { session in
            currentProfile = session?.document.profile ?? NetworkProfile()
        }
        .onChange(of: currentProfile) { profile in
            guard let session = selectedSession.session,
                  session.document.profile != profile else { return }
            session.document.profile = profile
            scheduleAutoSave()
        }
        .onDisappear {
            // Release observer to remove registration
            darwinObserver = nil
            webDarwinObserver = nil
            autoSaveTask?.cancel()
            autoSaveTask = nil
            Task { @MainActor in
                if connectionMode == .local {
                    await saveProfile()
                } else {
                    saveWebOptions()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileDocumentConflictDetected)) { notification in
            let configName = notification.userInfo?["configName"] as? String
            Task { @MainActor in
                handleConflict(configName: configName ?? selectedSession.session?.name)
            }
        }
        .sheet(isPresented: $showManageSheet) {
            manageSheet
                .sheet(item: $editDraft) { draft in
                    ProfileTextEditor(text: draft.text) {
                        editDraft = nil
                    } onSave: { text in
                        saveEditInText(text)
                    }
                }
#if os(iOS)
                .sheet(item: $exportURL) { url in
                    ShareSheet(activityItems: [url.url])
                }
#endif
                .fileImporter(
                    isPresented: $showImportPicker,
                    allowedContentTypes: [
                        UTType(mimeType: "application/toml"),
                        UTType(filenameExtension: "toml"),
                        .plainText
                    ].compactMap { $0 },
                    allowsMultipleSelection: false
                ) { result in
                    switch result {
                    case .success(let urls):
                        guard let url = urls.first else { return }
                        importConfig(from: url)
                    case .failure(let error):
                        errorMessage = .init(error.localizedDescription)
                    }
                }
                .sheet(item: manageSheetMigrationNoticeBinding) { notice in
                    ConfigMigrationSheet(notice: notice)
                }
                .alert(
                    "common.error",
                    isPresented: Binding(
                        get: { errorMessage != nil },
                        set: { if !$0 { errorMessage = nil } }
                    ),
                    presenting: errorMessage
                ) { _ in
                } message: { msg in
                    Text(msg.text)
                }
        }
        .sheet(item: rootMigrationNoticeBinding) { notice in
            ConfigMigrationSheet(notice: notice)
        }
        .alert(
            "common.error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            ),
            presenting: errorMessage
        ) { _ in
        } message: { msg in
            Text(msg.text)
        }
        .onChange(of: errorMessage) { msg in
            if let msg {
                dashboardLogger.error("received error: \(String(describing: msg))")
            }
        }
        .alert("icloud_conflict_title", isPresented: $showConflictAlert) {
            Button("icloud_conflict_use_local") {
                resolveConflict(useLocal: true)
            }
            Button("icloud_conflict_use_remote") {
                resolveConflict(useLocal: false)
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            if conflictDetails.isEmpty {
                Text("icloud_conflict_message")
            } else {
                Text(conflictDetails)
            }
        }
    }
    
    private func importConfig(from url: URL) {
        Task { @MainActor in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let toml = try String(contentsOf: url, encoding: .utf8)
                let config = try TOMLDecoder().decode(NetworkConfig.self, from: toml)
                let migration = (try? TOMLDecoder().decode(LegacyConfigMigrationProbe.self, from: toml))?.report
                let rawName = url.deletingPathExtension().lastPathComponent
                guard let configName = availableConfigName(rawName) else { return }
                let profile = NetworkProfile(from: config)
                try ProfileStore.save(profile, named: configName)
                await loadProfile(configName)
                if let migration, !migration.isEmpty {
                    handleConfigMigration(configName: configName, report: migration)
                }
            } catch {
                dashboardLogger.error("import failed: \(error)")
                errorMessage = .init(error.localizedDescription)
            }
        }
    }

    private func exportSelectedProfile() {
        guard let session = selectedSession.session else {
            errorMessage = .init(String(localized: "no_network_selected"))
            return
        }
        let fileURL = try? ProfileStore.fileURL(forConfigName: session.name)
        guard let fileURL,
              FileManager.default.fileExists(atPath: fileURL.path) else {
            errorMessage = .init("Config file not found.")
            return
        }
        dashboardLogger.info("exporting to: \(fileURL)")
#if os(iOS)
        exportURL = .init(fileURL)
#elseif os(macOS)
        do {
            try saveExportedFileToDisk(fileURL)
        } catch {
            errorMessage = .init(error.localizedDescription)
        }
#endif
    }

    private func presentEditInText() {
        Task { @MainActor in
            guard hasSelectedProfile else {
                errorMessage = .init(String(localized: "no_network_selected"))
                return
            }
            do {
                currentProfile.normalizeForDraft()
                selectedSession.session?.document.profile = currentProfile
                let config = currentProfile.toConfig()
                let encoder = TOMLEncoder()
                encoder.outputFormatting = .sortedKeys
                let encoded = try encoder.encodeToString(config)
                editDraft = ProfileTextDraft(text: encoded)
            } catch {
                dashboardLogger.error("edit load failed: \(error)")
                errorMessage = .init(error.localizedDescription)
            }
        }
    }

    private func saveEditInText(_ text: String) {
        Task { @MainActor in
            let previousProfile = currentProfile
            do {
                let config = try TOMLDecoder().decode(NetworkConfig.self, from: text)
                var profile = NetworkProfile(from: config)
                profile.normalizeForDraft()
                currentProfile = profile
                selectedSession.session?.document.profile = profile
                guard await saveProfile() else {
                    currentProfile = previousProfile
                    selectedSession.session?.document.profile = previousProfile
                    return
                }
                editDraft = nil
            } catch {
                currentProfile = previousProfile
                selectedSession.session?.document.profile = previousProfile
                dashboardLogger.error("edit save failed: \(error)")
                errorMessage = .init(error.localizedDescription)
            }
        }
    }

    private func commitConfigNameEdit() {
        guard let editingProfileName else { return }
        let trimmed = editConfigNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty && trimmed != editingProfileName else { return }
        guard let sanitizedName = validatedConfigName(trimmed) else { return }
        Task { @MainActor in
            do {
                let renamingSelected = selectedSession.session?.name == editingProfileName
                if renamingSelected {
                    guard await closeSelectedSession() else { return }
                }
                try ProfileStore.renameProfileFile(from: editingProfileName, to: sanitizedName)
                if renamingSelected {
                    await loadProfile(sanitizedName)
                }
            } catch {
                dashboardLogger.error("rename failed: \(error)")
                errorMessage = .init(error.localizedDescription)
            }
        }
    }

    private func validatedConfigName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = .init("Config name cannot be empty.")
            return nil
        }
        let sanitized = ProfileStore.sanitizedFileName(trimmed, fallback: "")
        guard sanitized == trimmed else {
            errorMessage = .init("Config name contains invalid characters.")
            return nil
        }
        do {
            guard try ProfileStore.profileExists(named: sanitized) == false else {
                errorMessage = .init("Config name already exists.")
                return nil
            }
        } catch {
            dashboardLogger.error("validate config name failed: \(error)")
            errorMessage = .init(error.localizedDescription)
            return nil
        }
        return sanitized
    }

    private func availableConfigName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = .init("Config name cannot be empty.")
            return nil
        }
        let sanitized = ProfileStore.sanitizedFileName(trimmed, fallback: "")
        guard sanitized == trimmed else {
            errorMessage = .init("Config name contains invalid characters.")
            return nil
        }
        do {
            let existingNames = try ProfileStore.loadIndex()
            let normalizedNames = Set(existingNames.map { $0.lowercased() })
            if !normalizedNames.contains(sanitized.lowercased()) {
                return sanitized
            }
            var suffix = 2
            while suffix < 10_000 {
                let candidate = "\(sanitized) \(suffix)"
                if !normalizedNames.contains(candidate.lowercased()) {
                    return candidate
                }
                suffix += 1
            }
        } catch {
            dashboardLogger.error("find available config name failed: \(error)")
            errorMessage = .init(error.localizedDescription)
            return nil
        }
        errorMessage = .init("Config name already exists.")
        return nil
    }

    private func resolveConflict(useLocal: Bool) {
        Task { @MainActor in
            guard let conflictConfigName else { return }
            do {
                await closeSelectedSession(save: false)
                let url = try ProfileStore.fileURL(forConfigName: conflictConfigName)
                if useLocal {
                    try ProfileStore.resolveConflictUseLocal(at: url)
                } else {
                    try ProfileStore.resolveConflictUseRemote(at: url)
                }
                try await ProfileStore.waitForConflictResolved(at: url)
                await loadProfile(conflictConfigName)
            } catch {
                dashboardLogger.error("resolve conflict failed: \(error)")
                errorMessage = .init(error.localizedDescription)
            }
            self.conflictConfigName = nil
            self.conflictDetails = ""
        }
    }

    private var rootMigrationNoticeBinding: Binding<ConfigMigrationNotice?> {
        Binding(
            get: { showManageSheet ? nil : migrationNotice },
            set: { if $0 == nil { migrationNotice = nil } }
        )
    }

    private var manageSheetMigrationNoticeBinding: Binding<ConfigMigrationNotice?> {
        Binding(
            get: { showManageSheet ? migrationNotice : nil },
            set: { if $0 == nil { migrationNotice = nil } }
        )
    }

    @MainActor
    func handleConfigMigration(configName: String, report: ConfigMigrationReport) {
        guard !report.isEmpty else { return }
        migrationNotice = ConfigMigrationNotice(profileName: configName, report: report)
    }

    @MainActor
    func handleConflict(configName: String?) {
        guard let configName else { return }
        if showConflictAlert, conflictConfigName == configName {
            return
        }
        conflictConfigName = configName
        conflictDetails = conflictDetailsText(for: configName)
        showConflictAlert = true
    }

    private func conflictDetailsText(for configName: String) -> String {
        guard let url = try? ProfileStore.fileURL(forConfigName: configName) else {
            return String(localized: "icloud_conflict_message")
        }
        let infos = ProfileStore.conflictInfos(at: url)
        guard !infos.isEmpty else {
            return String(localized: "icloud_conflict_message")
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let lines = infos.map { info in
            let label = info.local ? String(localized: "local") : String(localized: "icloud")
            let time = info.modificationDate.map { formatter.string(from: $0) } ?? "-"
            let device = info.deviceName ?? "N/A"
            return "\(label): \(device) · \(time)"
        }
        return ([String(localized: "icloud_conflict_message")] + lines).joined(separator: "\n")
    }

    @MainActor
    private func scheduleAutoSave() {
        autoSaveTask?.cancel()
        guard selectedSession.session != nil else { return }
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: autoSaveInterval)
            guard !Task.isCancelled else { return }
            dashboardLogger.info("auto saving...")
            await saveProfile(saveOptions: true)
        }
    }

}

struct IdentifiableURL: Identifiable {
    var id: URL { self.url }
    var url: URL
    init(_ url: URL) {
        self.url = url
    }
}


#if DEBUG
#Preview("Dashboard") {
    let manager = MockNEManager()
    let selectedSession = SelectedProfileSession()
    DashboardView(manager: manager, selectedSession: selectedSession)
        .environmentObject(manager)
}
#endif
