import SwiftUI
import WidgetKit
import os
import EasyTierShared

private let profileSelectionLogger = Logger(subsystem: APP_BUNDLE_ID, category: "profile.selection")

extension DashboardView {
    var isSynchronizingProfile: Bool { profileSynchronizationID != nil }

    var hasSelectedProfile: Bool {
        selectedSession.session != nil && selectedSession.session?.name == lastSelected
    }

    @MainActor
    func synchronizeSelectedProfile() async {
        guard connectionMode == .local else { return }
        await replaceSelectedProfile(named: lastSelected, updateConnection: false)
    }

    @MainActor
    func loadProfile(_ named: String) async {
        await replaceSelectedProfile(named: named)
    }

    // Manual selections and external changes share one operation token, captured
    // before saving the old editor. Keep it open until the replacement is ready.
    @MainActor
    @discardableResult
    private func replaceSelectedProfile(
        named name: String?,
        saveCurrent: Bool = true,
        updateConnection: Bool = true
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let previous = selectedSession.session
        if !updateConnection, previous?.name == name {
            // A delayed SwiftUI sync of the existing selection must not cancel
            // a manual replacement that is still opening or saving its editor.
            currentProfile = previous?.document.profile ?? NetworkProfile()
            return true
        }
        let operation = UUID()
        profileSynchronizationID = operation
        defer {
            if profileSynchronizationID == operation { profileSynchronizationID = nil }
        }
        let selection = lastSelected
        func isCurrentSelection() -> Bool {
            !Task.isCancelled && profileSynchronizationID == operation
                && lastSelected == selection && selectedSession.session === previous
        }
        autoSaveTask?.cancel()
        autoSaveTask = nil
        var candidate: ProfileSession?
        var errorProfileName = previous?.name
        do {
            if saveCurrent, let previous {
                try currentProfile.prepareForUse()
                previous.document.profile = currentProfile
                try await previous.save()
            }
            guard isCurrentSelection() else { return false }
            errorProfileName = name
            if let name { candidate = try await ProfileStore.openSession(named: name) }
            guard isCurrentSelection() else {
                await candidate?.close()
                return false
            }
            let pendingMigration = (candidate?.document.pendingMigration).flatMap { $0.isEmpty ? nil : $0 }
            let needsSaveForMigration = pendingMigration != nil
            var options: EasyTierOptions?
            var didMigrate = false
            var startupMigrationError: Error?
            if let candidate {
                if updateConnection {
                    try candidate.document.profile.prepareForUse()
                    if !candidate.document.profile.isConnectionConfigurationIncomplete {
                        options = try NetworkExtensionManager.generateOptions(&candidate.document.profile)
                    }
                    try await candidate.save()
                    if needsSaveForMigration {
                        candidate.document.pendingMigration = nil
                        didMigrate = true
                    }
                } else if needsSaveForMigration {
                    do {
                        try candidate.document.profile.prepareForUse()
                        if connectionMode == .local && !candidate.document.profile.isConnectionConfigurationIncomplete {
                            options = try NetworkExtensionManager.generateOptions(&candidate.document.profile)
                        }
                        try await candidate.save()
                        candidate.document.pendingMigration = nil
                        didMigrate = true
                    } catch {
                        options = nil
                        startupMigrationError = error
                    }
                }
            }
            guard isCurrentSelection() else {
                await candidate?.close()
                return false
            }
            await previous?.close()
            guard isCurrentSelection() else {
                await candidate?.close()
                return false
            }
            selectedSession.session = candidate
            currentProfile = candidate?.document.profile ?? NetworkProfile()
            if updateConnection {
                let selectionChanged = lastSelected != name
                lastSelected = name
                if connectionMode == .local {
                    if let options {
                        NetworkExtensionManager.saveOptions(options)
                        if selectionChanged {
                            WidgetCenter.shared.reloadTimelines(ofKind: "\(APP_BUNDLE_ID).widget")
                        }
                    } else {
                        clearConnectionOptions()
                    }
                }
            } else if didMigrate && connectionMode == .local {
                if let options {
                    NetworkExtensionManager.saveOptions(options)
                } else if candidate?.document.profile.isConnectionConfigurationIncomplete == true {
                    clearConnectionOptions()
                }
            }
            if didMigrate, let pendingMigration, let migratedName = candidate?.name {
                handleConfigMigration(configName: migratedName, report: pendingMigration)
            } else if let startupMigrationError {
                if let conflict = startupMigrationError as? ProfileStoreError, case .conflict = conflict {
                    handleConflict(configName: errorProfileName)
                } else {
                    errorMessage = .init(startupMigrationError.localizedDescription)
                }
                return false
            }
            return true
        } catch {
            await candidate?.close()
            guard isCurrentSelection() else { return false }
            if let conflict = error as? ProfileStoreError, case .conflict = conflict {
                handleConflict(configName: errorProfileName)
            } else {
                errorMessage = .init(error.localizedDescription)
            }
            return false
        }
    }

    @MainActor
    private func clearConnectionOptions() {
        connectionDefaults?.removeObject(forKey: "VPNConfig")
        connectionDefaults?.synchronize()
        WidgetCenter.shared.reloadTimelines(ofKind: "\(APP_BUNDLE_ID).widget")
    }

    // Prepare the saved connection before the picker publishes local mode.
    // With no usable editor, local mode must have no saved connection.
    @MainActor
    func prepareLocalConnection(onCommit: () -> Void = {}) async -> Bool {
        guard connectionMode == .web, !isTunnelActive else { return false }
        let selection = lastSelected
        let mode = connectionMode
        if hasSelectedProfile, let session = selectedSession.session {
            do {
                let pendingMigration = session.document.pendingMigration.flatMap { $0.isEmpty ? nil : $0 }
                try session.document.profile.prepareForUse()
                let options: EasyTierOptions?
                if session.document.profile.isConnectionConfigurationIncomplete {
                    options = nil
                } else {
                    options = try NetworkExtensionManager.generateOptions(&session.document.profile)
                }
                try await session.save()
                session.document.pendingMigration = nil
                guard !Task.isCancelled, !isTunnelActive, connectionMode == mode,
                      lastSelected == selection, selectedSession.session === session else { return false }
                currentProfile = session.document.profile
                if let options {
                    NetworkExtensionManager.saveOptions(options)
                } else {
                    clearConnectionOptions()
                }
                onCommit()
                if let pendingMigration {
                    handleConfigMigration(configName: session.name, report: pendingMigration)
                }
                return true
            } catch {
                guard !isTunnelActive, connectionMode == mode, lastSelected == selection,
                      selectedSession.session === session else { return false }
                if let conflict = error as? ProfileStoreError, case .conflict = conflict {
                    handleConflict(configName: session.name)
                } else {
                    errorMessage = .init(error.localizedDescription)
                }
                return false
            }
        }

        guard let name = selection, !name.isEmpty else {
            clearConnectionOptions()
            onCommit()
            return true
        }

        var opened: ProfileSession?
        do {
            let session = try await ProfileStore.openSession(named: name)
            opened = session
            guard !Task.isCancelled, !isTunnelActive, connectionMode == mode, lastSelected == selection else {
                await session.close()
                return false
            }
            let pendingMigration = session.document.pendingMigration.flatMap { $0.isEmpty ? nil : $0 }
            try session.document.profile.prepareForUse()
            let options: EasyTierOptions?
            if session.document.profile.isConnectionConfigurationIncomplete {
                options = nil
            } else {
                options = try NetworkExtensionManager.generateOptions(&session.document.profile)
            }
            try await session.save()
            session.document.pendingMigration = nil
            guard !Task.isCancelled, !isTunnelActive, connectionMode == mode, lastSelected == selection else {
                await session.close()
                return false
            }
            if let previous = selectedSession.session, previous !== session {
                selectedSession.session = nil
                await previous.close()
                guard !Task.isCancelled, !isTunnelActive, connectionMode == mode, lastSelected == selection else {
                    await session.close()
                    return false
                }
            }
            selectedSession.session = session
            currentProfile = session.document.profile
            if let options {
                NetworkExtensionManager.saveOptions(options)
            } else {
                clearConnectionOptions()
            }
            onCommit()
            if let pendingMigration {
                handleConfigMigration(configName: session.name, report: pendingMigration)
            }
            return true
        } catch {
            await opened?.close()
            guard !Task.isCancelled, !isTunnelActive, connectionMode == mode, lastSelected == selection else {
                return false
            }
            if let cocoaError = error as? CocoaError, cocoaError.code == .fileNoSuchFile {
                // Missing file: fall through to clear the stale selection.
            } else if let conflict = error as? ProfileStoreError, case .conflict = conflict {
                handleConflict(configName: name)
            } else {
                errorMessage = .init(error.localizedDescription)
            }
            if let previous = selectedSession.session {
                selectedSession.session = nil
                await previous.close()
                guard !Task.isCancelled, !isTunnelActive, connectionMode == mode, lastSelected == selection else {
                    return false
                }
            }
            lastSelected = nil
            currentProfile = NetworkProfile()
            clearConnectionOptions()
            onCommit()
            return true
        }
    }

    @MainActor
    @discardableResult
    func saveProfile(saveOptions: Bool = true) async -> Bool {
        if let session = selectedSession.session {
            do {
                try currentProfile.prepareForUse()
                session.document.profile = currentProfile
                let shouldSyncOptions = saveOptions && connectionMode == .local && lastSelected == session.name
                let options: EasyTierOptions?
                if shouldSyncOptions && !session.document.profile.isConnectionConfigurationIncomplete {
                    options = try NetworkExtensionManager.generateOptions(&session.document.profile)
                    currentProfile = session.document.profile
                } else {
                    options = nil
                }
                try await session.save()
                if shouldSyncOptions, connectionMode == .local,
                   lastSelected == session.name, selectedSession.session === session {
                    if let options {
                        NetworkExtensionManager.saveOptions(options)
                    } else {
                        clearConnectionOptions()
                    }
                }
            } catch {
                profileSelectionLogger.error("save failed: \(error)")
                if let conflict = error as? ProfileStoreError,
                   case .conflict = conflict {
                    handleConflict(configName: session.name)
                } else {
                    errorMessage = .init(error.localizedDescription)
                }
                return false
            }
        }
        return true
    }

    @MainActor
    @discardableResult
    func closeSelectedSession(save: Bool = true) async -> Bool {
        await replaceSelectedProfile(named: nil, saveCurrent: save)
    }
}
