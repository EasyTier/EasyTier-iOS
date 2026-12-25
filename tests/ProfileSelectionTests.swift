import Foundation
import NetworkExtension
import EasyTierShared

// Compile the production Dashboard profile workflows with in-memory documents
// and preferences so asynchronous saves can be paused without touching iCloud
// or the production App Group.
struct NetworkProfile: Equatable {
    var name = ""
    var isCredentialIncomplete = false
    var hasDerpValidationError = false
    var isConnectionConfigurationIncomplete: Bool {
        isCredentialIncomplete || hasDerpValidationError
    }
    var prepareError: Error? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name
            && lhs.isCredentialIncomplete == rhs.isCredentialIncomplete
            && lhs.hasDerpValidationError == rhs.hasDerpValidationError
    }

    mutating func normalizeForDraft() {}

    mutating func prepareForUse() throws {
        if let prepareError {
            throw prepareError
        }
    }
}

struct TextItem {
    let text: String
    init(_ text: String) { self.text = text }
}

enum ProfileStoreError: Error { case conflict }

@MainActor
final class ProfileSession {
    final class Document {
        var profile: NetworkProfile
        var pendingMigration: ConfigMigrationReport?
        init(_ name: String) { profile = NetworkProfile(name: name) }
    }
    let name: String
    let document: Document
    var onSave: (() async throws -> Void)?
    var closed = false

    init(_ name: String) {
        self.name = name
        document = Document(name)
    }
    func save() async throws { try await onSave?() }
    func close() async { closed = true }
}

@MainActor
enum ProfileStore {
    static var onOpen: ((String) async throws -> ProfileSession)?
    static func openSession(named name: String) async throws -> ProfileSession {
        if let onOpen { return try await onOpen(name) }
        return ProfileSession(name)
    }
}

@MainActor
enum NetworkExtensionManager {
    enum ValidationError: Error {
        case missingCredentialSecret
        case invalidDerpConfig
    }

    static var savedOptions = EasyTierOptions()
    static var hasSavedOptions = true
    static func generateOptions(_ profile: inout NetworkProfile) throws -> EasyTierOptions {
        try profile.prepareForUse()
        if profile.isCredentialIncomplete {
            throw ValidationError.missingCredentialSecret
        }
        if profile.hasDerpValidationError {
            throw ValidationError.invalidDerpConfig
        }
        var options = EasyTierOptions()
        options.config = profile.name
        return options
    }
    static func saveOptions(_ options: EasyTierOptions) {
        savedOptions = options
        hasSavedOptions = true
    }
}

@MainActor
final class MemoryDefaults {
    func removeObject(forKey key: String) {
        precondition(key == "VPNConfig")
        NetworkExtensionManager.hasSavedOptions = false
        NetworkExtensionManager.savedOptions = EasyTierOptions()
    }
    func synchronize() {}
}

@MainActor
final class DashboardView {
    final class Selection { var session: ProfileSession? }
    let selectedSession = Selection()
    var currentProfile = NetworkProfile()
    var profileSynchronizationID: UUID?
    var lastSelected: String?
    var connectionMode = EasyTierConnectionMode.local
    var isTunnelActive = false
    var errorMessage: TextItem?
    var migratedNotices: [(String, ConfigMigrationReport)] = []
    var autoSaveTask: Task<Void, Never>?
    var connectionDefaults: MemoryDefaults? = MemoryDefaults()
    func handleConflict(configName: String?) { errorMessage = TextItem(configName ?? "conflict") }
    func handleConfigMigration(configName: String, report: ConfigMigrationReport) {
        migratedNotices.append((configName, report))
    }

    init(_ name: String) {
        selectedSession.session = ProfileSession(name)
        currentProfile = NetworkProfile(name: name)
        lastSelected = name
        ProfileStore.onOpen = nil
        NetworkExtensionManager.savedOptions = EasyTierOptions()
        NetworkExtensionManager.savedOptions.config = name
        NetworkExtensionManager.hasSavedOptions = true
    }

    func shortcutSelect(_ name: String) {
        NetworkExtensionManager.savedOptions = EasyTierOptions()
        NetworkExtensionManager.savedOptions.config = name
        NetworkExtensionManager.hasSavedOptions = true
        connectionMode = .local
        lastSelected = name
    }
}

@MainActor
private final class SaveGate {
    var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func pause() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func waitUntilPaused() async {
        while !entered { await Task.yield() }
    }
    func resume() { continuation?.resume(); continuation = nil }
}

@main
private enum ProfileSelectionTests {
    @MainActor
    static func main() async {
        // A missing remembered profile in local mode must release the UI and
        // preserve saved connection options. The same selection can be retried.
        let missing = DashboardView("missing")
        missing.selectedSession.session = nil
        missing.connectionMode = .local
        NetworkExtensionManager.savedOptions.mode = .local
        let missingGate = SaveGate()
        ProfileStore.onOpen = { _ in
            await missingGate.pause()
            throw CocoaError(.fileNoSuchFile)
        }
        let loading = Task { await missing.synchronizeSelectedProfile() }
        await missingGate.waitUntilPaused()
        precondition(missing.isSynchronizingProfile)
        missingGate.resume()
        await loading.value
        precondition(!missing.isSynchronizingProfile)
        precondition(!missing.hasSelectedProfile && missing.errorMessage != nil)
        precondition(missing.lastSelected == "missing")
        precondition(NetworkExtensionManager.savedOptions.mode == .local)
        precondition(NetworkExtensionManager.savedOptions.config == "missing")

        ProfileStore.onOpen = nil
        await missing.synchronizeSelectedProfile()
        precondition(!missing.isSynchronizingProfile && missing.hasSelectedProfile)
        precondition(missing.currentProfile.name == "missing")

        // In Web mode, synchronizeSelectedProfile() must not open or check the
        // remembered local profile, and must preserve lastSelected and Web config.
        let webMissing = DashboardView("missing")
        webMissing.selectedSession.session = nil
        webMissing.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        NetworkExtensionManager.savedOptions.config = "web-control"
        var webOpenCalled = false
        ProfileStore.onOpen = { _ in
            webOpenCalled = true
            throw CocoaError(.fileNoSuchFile)
        }
        await webMissing.synchronizeSelectedProfile()
        precondition(!webOpenCalled)
        precondition(!webMissing.isSynchronizingProfile && webMissing.errorMessage == nil)
        precondition(webMissing.lastSelected == "missing")
        precondition(NetworkExtensionManager.savedOptions.mode == .web)
        precondition(NetworkExtensionManager.savedOptions.config == "web-control")
        ProfileStore.onOpen = nil

        // A failed open must also leave explicit selection of another profile
        // available, even when there is no editor to close.
        let recovery = DashboardView("missing")
        recovery.selectedSession.session = nil
        ProfileStore.onOpen = { _ in throw CocoaError(.fileReadCorruptFile) }
        await recovery.synchronizeSelectedProfile()
        precondition(!recovery.isSynchronizingProfile && !recovery.hasSelectedProfile)
        ProfileStore.onOpen = nil
        await recovery.loadProfile("replacement")
        precondition(recovery.hasSelectedProfile && recovery.lastSelected == "replacement")
        precondition(NetworkExtensionManager.savedOptions.config == "replacement")

        // Failure to save the old editor also releases pending, but must not
        // make that editor eligible to connect as the new external selection.
        let failedSave = DashboardView("A")
        failedSave.selectedSession.session?.onSave = { throw CocoaError(.fileWriteNoPermission) }
        failedSave.shortcutSelect("B")
        await failedSave.synchronizeSelectedProfile()
        precondition(!failedSave.isSynchronizingProfile && !failedSave.hasSelectedProfile)
        precondition(failedSave.selectedSession.session?.name == "A")
        precondition(NetworkExtensionManager.savedOptions.config == "B")
        failedSave.selectedSession.session?.onSave = nil
        await failedSave.synchronizeSelectedProfile()
        precondition(failedSave.hasSelectedProfile && !failedSave.isSynchronizingProfile)
        precondition(failedSave.selectedSession.session?.name == "B")

        // Reopening the Dashboard with an existing session restores its editor.
        let restored = DashboardView("A")
        restored.currentProfile = NetworkProfile()
        await restored.synchronizeSelectedProfile()
        precondition(restored.currentProfile.name == "A")

        // SwiftUI can synchronize the old selection while a manual replacement
        // is saving. Renaming also takes this path with an intermediate nil.
        for clearSelection in [false, true] {
            let selecting = DashboardView("A")
            if clearSelection {
                let closed = await selecting.closeSelectedSession()
                precondition(closed && selecting.lastSelected == nil)
                precondition(!NetworkExtensionManager.hasSavedOptions)
            }
            let candidate = ProfileSession("B")
            let candidateGate = SaveGate()
            candidate.onSave = { await candidateGate.pause() }
            ProfileStore.onOpen = { _ in candidate }
            let replacement = Task { await selecting.loadProfile("B") }
            await candidateGate.waitUntilPaused()
            let operation = selecting.profileSynchronizationID
            precondition(operation != nil)
            await selecting.synchronizeSelectedProfile()
            precondition(selecting.profileSynchronizationID == operation)
            precondition(selecting.isSynchronizingProfile && !candidate.closed)
            candidateGate.resume()
            await replacement.value
            precondition(selecting.selectedSession.session === candidate)
            precondition(selecting.lastSelected == "B" && selecting.hasSelectedProfile)
            precondition(!selecting.isSynchronizingProfile && !candidate.closed)
            precondition(NetworkExtensionManager.hasSavedOptions)
            precondition(NetworkExtensionManager.savedOptions.config == "B")
        }

        // An old automatic save must not replace the Shortcut's new VPNConfig.
        let saving = DashboardView("A")
        let gate = SaveGate()
        saving.selectedSession.session?.onSave = { await gate.pause() }
        let oldSave = Task { await saving.saveProfile() }
        await gate.waitUntilPaused()
        saving.shortcutSelect("B")
        gate.resume()
        let saved = await oldSave.value
        precondition(saved)
        precondition(NetworkExtensionManager.savedOptions.config == "B")

        // A same-name editor reopened during a save is a different session.
        let reopened = DashboardView("A")
        let reopenGate = SaveGate()
        reopened.selectedSession.session?.onSave = { await reopenGate.pause() }
        let obsoleteSave = Task { await reopened.saveProfile() }
        await reopenGate.waitUntilPaused()
        reopened.selectedSession.session = ProfileSession("A")
        NetworkExtensionManager.savedOptions.config = "new-A"
        reopenGate.resume()
        let reopenedSaved = await obsoleteSave.value
        precondition(reopenedSaved && NetworkExtensionManager.savedOptions.config == "new-A")

        // Reconcile an external selection without clearing its saved options.
        let view = DashboardView("A")
        let oldSession = view.selectedSession.session!
        view.connectionMode = .web
        view.shortcutSelect("B")
        await view.synchronizeSelectedProfile()
        precondition(oldSession.closed)
        precondition(view.selectedSession.session?.name == "B")
        precondition(view.currentProfile.name == "B" && view.lastSelected == "B")
        precondition(NetworkExtensionManager.savedOptions.config == "B")
        let backgroundSaved = await view.saveProfile()
        precondition(backgroundSaved && NetworkExtensionManager.savedOptions.config == "B")

        // If B finishes opening after C was selected, discard B's editor.
        let switching = DashboardView("A")
        let openGate = SaveGate()
        let obsolete = ProfileSession("B")
        ProfileStore.onOpen = { name in
            if name == "B" { await openGate.pause(); return obsolete }
            return ProfileSession(name)
        }
        switching.shortcutSelect("B")
        let openB = Task { await switching.synchronizeSelectedProfile() }
        await openGate.waitUntilPaused()
        switching.shortcutSelect("C")
        await switching.synchronizeSelectedProfile()
        openGate.resume()
        await openB.value
        precondition(obsolete.closed)
        precondition(switching.selectedSession.session?.name == "C")
        precondition(switching.lastSelected == "C" && NetworkExtensionManager.savedOptions.config == "C")

        // SwiftUI cancels the previous selection task without waiting for its
        // document operation to finish. Its cleanup must not unlock a newer one.
        let cancelled = DashboardView("A")
        let cancelledGate = SaveGate()
        let latestGate = SaveGate()
        let cancelledSession = ProfileSession("B")
        ProfileStore.onOpen = { name in
            if name == "B" { await cancelledGate.pause(); return cancelledSession }
            await latestGate.pause()
            return ProfileSession(name)
        }
        cancelled.shortcutSelect("B")
        let cancelledLoad = Task { await cancelled.synchronizeSelectedProfile() }
        await cancelledGate.waitUntilPaused()
        cancelledLoad.cancel()
        cancelled.shortcutSelect("C")
        let latestLoad = Task { await cancelled.synchronizeSelectedProfile() }
        await latestGate.waitUntilPaused()
        cancelledGate.resume()
        await cancelledLoad.value
        precondition(cancelledSession.closed)
        precondition(cancelled.isSynchronizingProfile && !cancelled.hasSelectedProfile)
        latestGate.resume()
        await latestLoad.value
        precondition(!cancelled.isSynchronizingProfile && cancelled.hasSelectedProfile)
        precondition(cancelled.lastSelected == "C")
        precondition(NetworkExtensionManager.savedOptions.config == "C")

        // Deselecting a local editor must preserve the saved Web connection.
        let web = DashboardView("A")
        web.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        NetworkExtensionManager.savedOptions.config = "web-control"
        let closedWeb = await web.closeSelectedSession()
        precondition(closedWeb && web.lastSelected == nil)
        precondition(NetworkExtensionManager.savedOptions.mode == .web)
        precondition(NetworkExtensionManager.savedOptions.config == "web-control")

        // A Shortcut may select B while the old editor is being closed.
        let closing = DashboardView("A")
        let closeGate = SaveGate()
        closing.selectedSession.session?.onSave = { await closeGate.pause() }
        let closeA = Task { await closing.closeSelectedSession() }
        await closeGate.waitUntilPaused()
        closing.shortcutSelect("B")
        closeGate.resume()
        let closed = await closeA.value
        precondition(!closed && closing.lastSelected == "B")
        precondition(NetworkExtensionManager.savedOptions.config == "B")
        closing.selectedSession.session?.onSave = nil
        await closing.synchronizeSelectedProfile()
        precondition(closing.selectedSession.session?.name == "B")

        // Also protect the save performed when explicitly activating an editor.
        let activating = DashboardView("A")
        let activateGate = SaveGate()
        let candidate = ProfileSession("B")
        candidate.onSave = { await activateGate.pause() }
        ProfileStore.onOpen = { _ in candidate }
        let activation = Task { await activating.loadProfile("B") }
        await activateGate.waitUntilPaused()
        activating.shortcutSelect("C")
        activateGate.resume()
        await activation.value
        precondition(candidate.closed && activating.lastSelected == "C")
        precondition(NetworkExtensionManager.savedOptions.config == "C")

        // The selection token must cover saving the previous editor as well
        // as opening and saving the replacement.
        let manual = DashboardView("A")
        let previousGate = SaveGate()
        manual.selectedSession.session?.onSave = { await previousGate.pause() }
        let oldManual = Task { await manual.loadProfile("B") }
        await previousGate.waitUntilPaused()
        precondition(manual.isSynchronizingProfile)
        manual.shortcutSelect("C")
        previousGate.resume()
        await oldManual.value
        precondition(manual.lastSelected == "C")
        precondition(NetworkExtensionManager.savedOptions.config == "C")
        precondition(!manual.isSynchronizingProfile)

        let conflicting = DashboardView("A")
        conflicting.selectedSession.session?.onSave = { throw ProfileStoreError.conflict }
        await conflicting.loadProfile("B")
        precondition(conflicting.errorMessage?.text == "A")
        precondition(conflicting.lastSelected == "A")

        // Superseded opens must neither commit their candidate nor clear the
        // newer editor when the old open eventually fails.
        for failOpen in [false, true] {
            let loading = DashboardView("A")
            let loadingGate = SaveGate()
            let oldCandidate = ProfileSession("B")
            ProfileStore.onOpen = { name in
                if name == "B" {
                    await loadingGate.pause()
                    if failOpen { throw CocoaError(.fileReadCorruptFile) }
                    return oldCandidate
                }
                return ProfileSession(name)
            }
            let obsoleteLoad = Task { await loading.loadProfile("B") }
            await loadingGate.waitUntilPaused()
            loading.shortcutSelect("C")
            await loading.synchronizeSelectedProfile()
            loadingGate.resume()
            await obsoleteLoad.value
            precondition(loading.selectedSession.session?.name == "C")
            precondition(loading.lastSelected == "C" && loading.errorMessage == nil)
            precondition(NetworkExtensionManager.savedOptions.config == "C")
            if !failOpen { precondition(oldCandidate.closed) }
        }

        // Two manual selections also share the token; the last request wins.
        let concurrent = DashboardView("A")
        let firstOpenGate = SaveGate()
        ProfileStore.onOpen = { name in
            if name == "B" { await firstOpenGate.pause() }
            return ProfileSession(name)
        }
        let firstSelection = Task { await concurrent.loadProfile("B") }
        await firstOpenGate.waitUntilPaused()
        await concurrent.loadProfile("C")
        firstOpenGate.resume()
        await firstSelection.value
        precondition(concurrent.lastSelected == "C" && concurrent.hasSelectedProfile)
        precondition(NetworkExtensionManager.savedOptions.config == "C")

        let noLocalProfile = DashboardView("A")
        noLocalProfile.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        _ = await noLocalProfile.closeSelectedSession()
        precondition(NetworkExtensionManager.savedOptions.mode == .web)
        let preparedEmpty = await noLocalProfile.prepareLocalConnection()
        precondition(preparedEmpty && !NetworkExtensionManager.hasSavedOptions)
        precondition(noLocalProfile.lastSelected == nil)

        let localMode = DashboardView("A")
        localMode.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        let preparedLocal = await localMode.prepareLocalConnection()
        precondition(preparedLocal && NetworkExtensionManager.savedOptions.mode == .local)
        precondition(NetworkExtensionManager.savedOptions.config == "A")
        // The picker publishes the new mode only after preparation succeeds.
        precondition(localMode.connectionMode == .web)

        let failedMode = DashboardView("A")
        failedMode.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        failedMode.selectedSession.session?.onSave = { throw CocoaError(.fileWriteNoPermission) }
        let preparedFailure = await failedMode.prepareLocalConnection()
        precondition(!preparedFailure && NetworkExtensionManager.savedOptions.mode == .web)
        precondition(failedMode.connectionMode == .web)

        let switchedExternally = DashboardView("A")
        switchedExternally.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        let modeGate = SaveGate()
        switchedExternally.selectedSession.session?.onSave = { await modeGate.pause() }
        let obsoleteModeSwitch = Task { await switchedExternally.prepareLocalConnection() }
        await modeGate.waitUntilPaused()
        switchedExternally.shortcutSelect("C")
        modeGate.resume()
        let preparedObsolete = await obsoleteModeSwitch.value
        precondition(!preparedObsolete && NetworkExtensionManager.savedOptions.config == "C")
        let preparedAfterShortcut = await switchedExternally.prepareLocalConnection()
        precondition(!preparedAfterShortcut && NetworkExtensionManager.savedOptions.config == "C")

        // Reentering Dashboard in Web mode leaves an existing session open while
        // currentProfile starts empty; switching back to local must restore from
        // the session rather than overwriting it with defaults.
        let reopenedWeb = DashboardView("A")
        reopenedWeb.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        reopenedWeb.currentProfile = NetworkProfile()
        let preparedReopened = await reopenedWeb.prepareLocalConnection()
        precondition(preparedReopened)
        precondition(reopenedWeb.selectedSession.session?.document.profile.name == "A")
        precondition(reopenedWeb.currentProfile.name == "A")
        precondition(NetworkExtensionManager.savedOptions.mode == .local)
        precondition(NetworkExtensionManager.savedOptions.config == "A")

        // Switching from Web to local with no open session loads lastSelected on demand.
        let lazyLocal = DashboardView("A")
        lazyLocal.selectedSession.session = nil
        lazyLocal.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        let preparedLazy = await lazyLocal.prepareLocalConnection()
        precondition(preparedLazy && lazyLocal.hasSelectedProfile)
        precondition(lazyLocal.currentProfile.name == "A")
        precondition(NetworkExtensionManager.savedOptions.config == "A")

        // Switching from Web to local when lastSelected no longer exists clears
        // the stale selection instead of trapping the user in Web mode.
        let deletedLocal = DashboardView("deleted")
        deletedLocal.selectedSession.session = nil
        deletedLocal.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        ProfileStore.onOpen = { _ in throw CocoaError(.fileNoSuchFile) }
        let preparedDeleted = await deletedLocal.prepareLocalConnection()
        ProfileStore.onOpen = nil
        precondition(preparedDeleted && deletedLocal.lastSelected == nil)
        precondition(!deletedLocal.hasSelectedProfile && deletedLocal.errorMessage == nil)
        precondition(!NetworkExtensionManager.hasSavedOptions)

        // Switching from Web to local when lastSelected exists on disk but is
        // corrupt must report the error and still enter unselected local mode.
        let corruptLocal = DashboardView("corrupt")
        corruptLocal.selectedSession.session = nil
        corruptLocal.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        ProfileStore.onOpen = { _ in throw CocoaError(.fileReadCorruptFile) }
        let preparedCorrupt = await corruptLocal.prepareLocalConnection()
        ProfileStore.onOpen = nil
        precondition(preparedCorrupt && corruptLocal.lastSelected == nil)
        precondition(!corruptLocal.hasSelectedProfile && corruptLocal.errorMessage != nil)
        precondition(!NetworkExtensionManager.hasSavedOptions)

        // If a Widget starts the Web tunnel while prepareLocalConnection() is
        // saving, the stale switch must abort and preserve the Web VPNConfig.
        let racingWebTunnel = DashboardView("A")
        racingWebTunnel.selectedSession.session = nil
        racingWebTunnel.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        NetworkExtensionManager.savedOptions.config = "web-control"
        let racingSession = ProfileSession("A")
        let racingSaveGate = SaveGate()
        racingSession.onSave = { await racingSaveGate.pause() }
        ProfileStore.onOpen = { _ in racingSession }
        var racingCommitted = false
        let racingTask = Task {
            await racingWebTunnel.prepareLocalConnection {
                racingCommitted = true
                racingWebTunnel.connectionMode = .local
            }
        }
        await racingSaveGate.waitUntilPaused()
        racingWebTunnel.isTunnelActive = true
        racingSaveGate.resume()
        let preparedWhileConnecting = await racingTask.value
        ProfileStore.onOpen = nil
        precondition(!preparedWhileConnecting && !racingCommitted && racingSession.closed)
        precondition(racingWebTunnel.connectionMode == .web)
        precondition(NetworkExtensionManager.savedOptions.mode == .web)
        precondition(NetworkExtensionManager.savedOptions.config == "web-control")

        // When preparation succeeds, onCommit publishes the mode synchronously
        // alongside VPNConfig without yielding back to the caller first.
        let atomicCommit = DashboardView("A")
        atomicCommit.selectedSession.session = nil
        atomicCommit.connectionMode = .web
        NetworkExtensionManager.savedOptions.mode = .web
        var atomicCommitted = false
        let preparedAtomic = await atomicCommit.prepareLocalConnection {
            atomicCommitted = true
            atomicCommit.connectionMode = .local
        }
        precondition(preparedAtomic && atomicCommitted)
        precondition(atomicCommit.connectionMode == .local)
        precondition(NetworkExtensionManager.savedOptions.mode == .local)
        precondition(NetworkExtensionManager.savedOptions.config == "A")

        // Dual-core version metadata and manager resolution.
        precondition(EasyTierCoreVersion.defaultVersion == .stable)
        precondition(EasyTierCoreVersion.stable.versionNumber == "2.7.2")
        precondition(EasyTierCoreVersion.oldStable.versionNumber == "2.6.4")
        precondition(EasyTierCoreVersion.stable.commitID == "2d5d1c9e")
        precondition(EasyTierCoreVersion.oldStable.commitID == "8428a89d")
        precondition(EasyTierCoreVersion.stable.detailedVersion == "2.7.2 (2d5d1c9e)")
        precondition(EasyTierCoreVersion.oldStable.detailedVersion == "2.6.4 (8428a89d)")
        precondition(EasyTierCoreVersion.stable.providerBundleIdentifier == "cn.easytier.tunnel")
        precondition(EasyTierCoreVersion.oldStable.providerBundleIdentifier == "cn.easytier.tunnel-alter")
        precondition(EasyTierCoreVersion(providerBundleIdentifier: "cn.easytier.tunnel") == .stable)
        precondition(EasyTierCoreVersion(providerBundleIdentifier: "cn.easytier.tunnel-alter") == .oldStable)
        precondition(EasyTierCoreVersion(providerBundleIdentifier: EasyTierCoreVersion.deprecatedPreviewProviderBundleIdentifier) == nil)
        precondition(EasyTierCoreVersion(providerBundleIdentifier: "cn.easytier.unknown") == nil)
        precondition(EasyTierCoreVersion(providerBundleIdentifier: nil) == nil)

        let suiteName = "easytier.test.\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: suiteName)!
        defer { testDefaults.removePersistentDomain(forName: suiteName) }
        precondition(EasyTierCoreVersion.current(defaults: testDefaults) == .stable)
        testDefaults.set(EasyTierCoreVersion.oldStable.rawValue, forKey: EasyTierCoreVersion.storageKey)
        precondition(EasyTierCoreVersion.current(defaults: testDefaults) == .oldStable)
        // Legacy "preview" preference must fall back to .stable (2.7.2), never .oldStable (2.6.4).
        testDefaults.set("preview", forKey: EasyTierCoreVersion.storageKey)
        precondition(EasyTierCoreVersion.current(defaults: testDefaults) == .stable)
        testDefaults.set("invalid-value", forKey: EasyTierCoreVersion.storageKey)
        precondition(EasyTierCoreVersion.current(defaults: testDefaults) == .stable)

        let stableManager = NETunnelProviderManager()
        let stableProto = NETunnelProviderProtocol()
        stableProto.providerBundleIdentifier = EasyTierCoreVersion.stable.providerBundleIdentifier
        stableManager.protocolConfiguration = stableProto

        let oldStableManager = NETunnelProviderManager()
        let oldStableProto = NETunnelProviderProtocol()
        oldStableProto.providerBundleIdentifier = EasyTierCoreVersion.oldStable.providerBundleIdentifier
        oldStableManager.protocolConfiguration = oldStableProto

        precondition(providerBundleIdentifier(of: stableManager) == "cn.easytier.tunnel")
        precondition(resolveTunnelManager(from: [stableManager, oldStableManager], preferredVersion: .stable) === stableManager)
        precondition(resolveTunnelManager(from: [stableManager, oldStableManager], preferredVersion: .oldStable) === oldStableManager)
        precondition(resolveTunnelManager(from: [stableManager], preferredVersion: .oldStable) == nil)

        final class MockVPNConnection: NEVPNConnection {
            private let mockStatus: NEVPNStatus
            init(status: NEVPNStatus) {
                self.mockStatus = status
                super.init()
            }
            override var status: NEVPNStatus { mockStatus }
        }

        final class MockTunnelManager: NETunnelProviderManager {
            private let mockConnection: NEVPNConnection
            init(bundleID: String?, status: NEVPNStatus) {
                self.mockConnection = MockVPNConnection(status: status)
                super.init()
                if let bundleID {
                    let proto = NETunnelProviderProtocol()
                    proto.providerBundleIdentifier = bundleID
                    self.protocolConfiguration = proto
                }
            }
            override var connection: NEVPNConnection { mockConnection }
        }

        let disconnectedDup = MockTunnelManager(bundleID: EasyTierCoreVersion.stable.providerBundleIdentifier, status: .disconnected)
        let connectedDup = MockTunnelManager(bundleID: EasyTierCoreVersion.stable.providerBundleIdentifier, status: .connected)
        let oldStableDisconnected = MockTunnelManager(bundleID: EasyTierCoreVersion.oldStable.providerBundleIdentifier, status: .disconnected)
        let oldStableDisconnected2 = MockTunnelManager(bundleID: EasyTierCoreVersion.oldStable.providerBundleIdentifier, status: .disconnected)
        let deprecatedPreviewProfile = MockTunnelManager(bundleID: EasyTierCoreVersion.deprecatedPreviewProviderBundleIdentifier, status: .disconnected)
        let unknownProfile = MockTunnelManager(bundleID: "cn.easytier.unknown", status: .connected)

        let dedupResult = deduplicateTunnelManagers([
            disconnectedDup,
            connectedDup,
            oldStableDisconnected,
            oldStableDisconnected2,
            deprecatedPreviewProfile,
            unknownProfile,
        ])
        precondition(dedupResult.kept.count == 2)
        precondition(dedupResult.kept[0] === connectedDup)
        precondition(dedupResult.kept[1] === oldStableDisconnected)
        precondition(dedupResult.toRemove.count == 4)
        precondition(dedupResult.toRemove.contains(where: { $0 === disconnectedDup }))
        precondition(dedupResult.toRemove.contains(where: { $0 === oldStableDisconnected2 }))
        precondition(dedupResult.toRemove.contains(where: { $0 === deprecatedPreviewProfile }))
        precondition(dedupResult.toRemove.contains(where: { $0 === unknownProfile }))
        precondition(resolveTunnelManager(from: dedupResult.kept, preferredVersion: .oldStable) === connectedDup)

        // Saving an incomplete credential draft saves the profile while clearing saved VPN options.
        let incompleteSave = DashboardView("cred-draft")
        incompleteSave.currentProfile.isCredentialIncomplete = true
        var incompleteSavedDoc = false
        incompleteSave.selectedSession.session?.onSave = { incompleteSavedDoc = true }
        let incompleteSavedResult = await incompleteSave.saveProfile(saveOptions: true)
        precondition(incompleteSavedResult && incompleteSavedDoc)
        precondition(!NetworkExtensionManager.hasSavedOptions)

        // Saving a DERP draft that fails connection validation (e.g. secure mode off) must also
        // save cleanly without surfacing an error alert, while clearing saved VPN options.
        NetworkExtensionManager.hasSavedOptions = true
        let derpDraftSave = DashboardView("derp-draft")
        derpDraftSave.currentProfile.hasDerpValidationError = true
        var derpDraftSavedDoc = false
        derpDraftSave.selectedSession.session?.onSave = { derpDraftSavedDoc = true }
        let derpDraftSavedResult = await derpDraftSave.saveProfile(saveOptions: true)
        precondition(derpDraftSavedResult && derpDraftSavedDoc)
        precondition(derpDraftSave.errorMessage == nil)
        precondition(!NetworkExtensionManager.hasSavedOptions)

        // Same-session autosave race: if currentProfile mutates while session.save() is suspended,
        // stale options from the earlier snapshot must not be published.
        let raceSave = DashboardView("race-profile")
        NetworkExtensionManager.savedOptions.config = "before-race"
        NetworkExtensionManager.hasSavedOptions = true
        let raceGate = SaveGate()
        raceSave.selectedSession.session?.onSave = {
            await raceGate.pause()
        }
        let raceTask = Task { await raceSave.saveProfile(saveOptions: true) }
        await raceGate.waitUntilPaused()
        raceSave.currentProfile.hasDerpValidationError = true
        raceGate.resume()
        let raceSaved = await raceTask.value
        precondition(raceSaved)
        precondition(NetworkExtensionManager.savedOptions.config == "before-race")

        // Startup sync of an invalid non-migrating profile clears stale VPNConfig.
        let invalidStartup = DashboardView("invalid-startup")
        invalidStartup.selectedSession.session = nil
        NetworkExtensionManager.savedOptions.config = "stale-valid"
        NetworkExtensionManager.hasSavedOptions = true
        let invalidStartupSession = ProfileSession("invalid-startup")
        invalidStartupSession.document.profile.hasDerpValidationError = true
        ProfileStore.onOpen = { _ in invalidStartupSession }
        await invalidStartup.synchronizeSelectedProfile()
        precondition(invalidStartup.hasSelectedProfile)
        precondition(invalidStartup.errorMessage == nil)
        precondition(!NetworkExtensionManager.hasSavedOptions)
        ProfileStore.onOpen = nil

        // Shared connection readiness guard (EasyTierShared.hasReadyConnectionOptions).
        let readySuite = "easytier.ready.\(UUID().uuidString)"
        let readyDefaults = UserDefaults(suiteName: readySuite)!
        defer { readyDefaults.removePersistentDomain(forName: readySuite) }
        precondition(!hasReadyConnectionOptions(defaults: readyDefaults))

        var emptyLocal = EasyTierOptions()
        emptyLocal.mode = .local
        emptyLocal.config = "   "
        readyDefaults.set(try! JSONEncoder().encode(emptyLocal), forKey: "VPNConfig")
        precondition(!hasReadyConnectionOptions(defaults: readyDefaults))

        var validLocal = EasyTierOptions()
        validLocal.mode = .local
        validLocal.config = "instance_name = \"ok\""
        readyDefaults.set(try! JSONEncoder().encode(validLocal), forKey: "VPNConfig")
        precondition(hasReadyConnectionOptions(defaults: readyDefaults))

        var emptyWeb = EasyTierOptions()
        emptyWeb.mode = .web
        emptyWeb.webManagement = WebManagementOptions(server: "  ")
        readyDefaults.set(try! JSONEncoder().encode(emptyWeb), forKey: "VPNConfig")
        precondition(!hasReadyConnectionOptions(defaults: readyDefaults))

        var validWeb = EasyTierOptions()
        validWeb.mode = .web
        validWeb.webManagement = WebManagementOptions(server: "udp://config-server.easytier.cn:22020/token")
        readyDefaults.set(try! JSONEncoder().encode(validWeb), forKey: "VPNConfig")
        precondition(hasReadyConnectionOptions(defaults: readyDefaults))

        // A stale incomplete draft save must not clear another profile's Shortcut VPNConfig.
        let staleIncomplete = DashboardView("cred-draft")
        staleIncomplete.currentProfile.isCredentialIncomplete = true
        let staleGate = SaveGate()
        staleIncomplete.selectedSession.session?.onSave = { await staleGate.pause() }
        let staleTask = Task { await staleIncomplete.saveProfile(saveOptions: true) }
        await staleGate.waitUntilPaused()
        staleIncomplete.shortcutSelect("shortcut-valid")
        staleGate.resume()
        let staleResult = await staleTask.value
        precondition(staleResult)
        precondition(NetworkExtensionManager.hasSavedOptions)
        precondition(NetworkExtensionManager.savedOptions.config == "shortcut-valid")

        // Selecting or entering local mode with an incomplete credential draft clears VPNConfig cleanly.
        let switchView = DashboardView("valid")
        let incompleteCandidate = ProfileSession("cred-draft")
        incompleteCandidate.document.profile.isCredentialIncomplete = true
        ProfileStore.onOpen = { _ in incompleteCandidate }
        await switchView.loadProfile("cred-draft")
        precondition(switchView.errorMessage == nil && switchView.hasSelectedProfile)
        precondition(switchView.lastSelected == "cred-draft")
        precondition(!NetworkExtensionManager.hasSavedOptions)

        switchView.connectionMode = .web
        switchView.selectedSession.session = nil
        NetworkExtensionManager.savedOptions.mode = .web
        NetworkExtensionManager.savedOptions.config = "web-mode"
        NetworkExtensionManager.hasSavedOptions = true
        var committedLocal = false
        let preparedIncomplete = await switchView.prepareLocalConnection { committedLocal = true }
        precondition(preparedIncomplete && committedLocal)
        precondition(!NetworkExtensionManager.hasSavedOptions)
        ProfileStore.onOpen = nil

        // Startup synchronization automatically saves and clears pending migration, refreshes VPNConfig, and notifies once.
        let migrationReport = ConfigMigrationReport(
            changes: [.compressionAlgorithm, .vpnPortalLegacyCIDR],
            legacyVPNPortalCIDR: "10.14.14.0/24"
        )
        let startupMigrated = DashboardView("legacy")
        startupMigrated.selectedSession.session = nil
        NetworkExtensionManager.savedOptions.config = "stale-legacy"
        let legacySession = ProfileSession("legacy")
        legacySession.document.pendingMigration = migrationReport
        var savedLegacyDoc = 0
        legacySession.onSave = { savedLegacyDoc += 1 }
        ProfileStore.onOpen = { _ in legacySession }
        await startupMigrated.synchronizeSelectedProfile()
        precondition(savedLegacyDoc == 1)
        precondition(legacySession.document.pendingMigration == nil)
        precondition(NetworkExtensionManager.savedOptions.config == "legacy")
        precondition(startupMigrated.migratedNotices.count == 1)
        precondition(startupMigrated.migratedNotices[0].0 == "legacy" && startupMigrated.migratedNotices[0].1 == migrationReport)

        // Failed migration save preserves pendingMigration and keeps editor accessible for repair.
        let failedMigration = DashboardView("legacy-fail")
        failedMigration.selectedSession.session = nil
        NetworkExtensionManager.savedOptions.config = "previous-options"
        let failedSession = ProfileSession("legacy-fail")
        failedSession.document.pendingMigration = migrationReport
        failedSession.onSave = { throw CocoaError(.fileWriteNoPermission) }
        ProfileStore.onOpen = { _ in failedSession }
        await failedMigration.synchronizeSelectedProfile()
        precondition(failedMigration.errorMessage != nil)
        precondition(failedMigration.hasSelectedProfile)
        precondition(failedMigration.selectedSession.session === failedSession)
        precondition(failedMigration.currentProfile.name == "legacy-fail")
        precondition(failedSession.document.pendingMigration == migrationReport)
        precondition(failedMigration.migratedNotices.isEmpty)
        precondition(NetworkExtensionManager.savedOptions.config == "previous-options")

        // Startup migration prepareForUse() failure also keeps editor accessible so invalid fields can be repaired.
        let invalidLegacy = DashboardView("legacy-invalid-key")
        invalidLegacy.selectedSession.session = nil
        NetworkExtensionManager.savedOptions.config = "previous-valid"
        let invalidLegacySession = ProfileSession("legacy-invalid-key")
        invalidLegacySession.document.profile.prepareError = NetworkExtensionManager.ValidationError.missingCredentialSecret
        invalidLegacySession.document.pendingMigration = migrationReport
        ProfileStore.onOpen = { _ in invalidLegacySession }
        await invalidLegacy.synchronizeSelectedProfile()
        precondition(invalidLegacy.errorMessage != nil)
        precondition(invalidLegacy.hasSelectedProfile)
        precondition(invalidLegacy.selectedSession.session === invalidLegacySession)
        precondition(invalidLegacy.currentProfile.name == "legacy-invalid-key")
        precondition(invalidLegacySession.document.pendingMigration == migrationReport)
        precondition(invalidLegacy.migratedNotices.isEmpty)
        precondition(NetworkExtensionManager.savedOptions.config == "previous-valid")

        // Manual profile load migrates and reports notice.
        let manualMigration = DashboardView("valid")
        let manualLegacy = ProfileSession("legacy-manual")
        manualLegacy.document.pendingMigration = migrationReport
        var savedManualCount = 0
        manualLegacy.onSave = { savedManualCount += 1 }
        ProfileStore.onOpen = { _ in manualLegacy }
        await manualMigration.loadProfile("legacy-manual")
        precondition(savedManualCount == 1)
        precondition(manualLegacy.document.pendingMigration == nil)
        precondition(manualMigration.migratedNotices.count == 1)
        precondition(manualMigration.migratedNotices[0].0 == "legacy-manual")

        // Switching from Web mode to a legacy profile migrates and reports notice.
        let webToLocalMigration = DashboardView("legacy-web")
        webToLocalMigration.connectionMode = .web
        webToLocalMigration.selectedSession.session = nil
        let webLegacySession = ProfileSession("legacy-web")
        webLegacySession.document.pendingMigration = migrationReport
        var savedWebLegacyCount = 0
        webLegacySession.onSave = { savedWebLegacyCount += 1 }
        ProfileStore.onOpen = { _ in webLegacySession }
        var committedWebLegacy = false
        let webPrepared = await webToLocalMigration.prepareLocalConnection { committedWebLegacy = true }
        precondition(webPrepared && committedWebLegacy)
        precondition(savedWebLegacyCount == 1)
        precondition(webLegacySession.document.pendingMigration == nil)
        precondition(webToLocalMigration.migratedNotices.count == 1)
        precondition(webToLocalMigration.migratedNotices[0].0 == "legacy-web")

        // Superseded open does not emit a migration notice for the cancelled selection.
        let supersededMigration = DashboardView("initial")
        let slowLegacy = ProfileSession("slow-legacy")
        slowLegacy.document.pendingMigration = migrationReport
        let slowGate = SaveGate()
        ProfileStore.onOpen = { name in
            if name == "slow-legacy" {
                await slowGate.pause()
                return slowLegacy
            }
            return ProfileSession(name)
        }
        let firstLoad = Task { await supersededMigration.loadProfile("slow-legacy") }
        await slowGate.waitUntilPaused()
        await supersededMigration.loadProfile("winner")
        slowGate.resume()
        _ = await firstLoad.value
        precondition(supersededMigration.lastSelected == "winner")
        precondition(supersededMigration.migratedNotices.isEmpty)
        ProfileStore.onOpen = nil

        // NetworkExtension preference helpers ignore duplicate completion callbacks.
        struct DuplicateCallbackError: Error, Equatable {
            let code: Int
        }

        final class CountingVPNConnection: NEVPNConnection {
            var startCount = 0
            override func startVPNTunnel() throws {
                startCount += 1
            }
        }

        final class DuplicateCallbackTunnelManager: NETunnelProviderManager {
            nonisolated(unsafe) static var loadAllHandler: (([NETunnelProviderManager]?, (any Error)?) -> Void) -> Void = { completion in
                completion([], nil)
            }

            let countingConnection = CountingVPNConnection()
            var saveResults: [Error?] = [nil, DuplicateCallbackError(code: 2)]
            var removeResults: [Error?] = [nil, DuplicateCallbackError(code: 3)]
            var loadResults: [Error?] = [nil, DuplicateCallbackError(code: 4)]

            override var connection: NEVPNConnection { countingConnection }

            override func saveToPreferences(completionHandler: ((Error?) -> Void)? = nil) {
                for result in saveResults {
                    completionHandler?(result)
                }
            }

            override func removeFromPreferences(completionHandler: ((Error?) -> Void)? = nil) {
                for result in removeResults {
                    completionHandler?(result)
                }
            }

            override func loadFromPreferences(completionHandler: ((Error?) -> Void)? = nil) {
                for result in loadResults {
                    completionHandler?(result)
                }
            }

            override class func loadAllFromPreferences(completionHandler: @escaping ([NETunnelProviderManager]?, (any Error)?) -> Void) {
                loadAllHandler(completionHandler)
            }
        }

        let dupManager = DuplicateCallbackTunnelManager()
        do {
            try await dupManager.saveToPreferencesSafely()
            try await dupManager.removeFromPreferencesSafely()
            try await dupManager.loadFromPreferencesSafely()
        } catch {
            preconditionFailure("Unexpected error in one-shot preference helpers: \(error)")
        }

        dupManager.saveResults = [DuplicateCallbackError(code: 11), nil]
        var caughtSaveError: DuplicateCallbackError?
        do {
            try await dupManager.saveToPreferencesSafely()
        } catch let error as DuplicateCallbackError {
            caughtSaveError = error
        } catch {
            preconditionFailure("Unexpected error type: \(error)")
        }
        precondition(caughtSaveError == DuplicateCallbackError(code: 11))

        let returnedManager = DuplicateCallbackTunnelManager()
        DuplicateCallbackTunnelManager.loadAllHandler = { completion in
            completion([returnedManager], nil)
            completion(nil, DuplicateCallbackError(code: 99))
        }
        do {
            let loadedManagers = try await DuplicateCallbackTunnelManager.loadAllFromPreferencesSafely()
            precondition(loadedManagers.count == 1 && loadedManagers[0] === returnedManager)

            DuplicateCallbackTunnelManager.loadAllHandler = { completion in
                completion(nil, nil)
                completion([returnedManager], nil)
            }
            let nilManagers = try await DuplicateCallbackTunnelManager.loadAllFromPreferencesSafely()
            precondition(nilManagers.isEmpty)

            dupManager.saveResults = [nil, nil]
            try await connectWithManager(dupManager)
            precondition(dupManager.countingConnection.startCount == 1)
        } catch {
            preconditionFailure("Unexpected error in loadAll/connectWithManager: \(error)")
        }

        final class CallbackRecorder: @unchecked Sendable {
            var count = 0
            var lastError: Error?
        }
        let callbackManager = DuplicateCallbackTunnelManager()
        callbackManager.saveResults = [nil, DuplicateCallbackError(code: 55)]
        let recorder = CallbackRecorder()
        connectWithManager(callbackManager) { error in
            recorder.count += 1
            recorder.lastError = error
        }
        precondition(recorder.count == 1)
        precondition(recorder.lastError == nil)
        precondition(callbackManager.countingConnection.startCount == 1)

        print("PASS: profile load/save failure recovery, retry and reselection, cancelled sync ownership, no-op sync during manual selection/rename, stale saves, external selection sync, superseded opens, Web config preservation, close/activate races, manual selection ownership, local mode preparation, dual-core resolution, one-shot preference callbacks")
    }
}
