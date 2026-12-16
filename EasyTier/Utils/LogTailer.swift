import Foundation
import SwiftUI
import Combine

import EasyTierShared

struct LogLine: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

@MainActor
class LogTailer: ObservableObject {
    @Published var logContent: [LogLine] = []
    @Published var errorMessage: TextItem?
    @Published var isWatching: Bool = false
    
    @AppStorage("logPreservedLines") var logPreservedLines: Int = 1000
    
    private var fileHandle: FileHandle?
    private var source: DispatchSourceFileSystemObject?
    private var lastOffset: UInt64 = 0
    
    /// Starts watching a specific file in an App Group
    func startWatching(appGroupID: String, filename: String, fromStart: Bool) {
        stop()
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            self.errorMessage = .init("Invalid App Group ID.")
            return
        }
        
        let fileURL = containerURL.appendingPathComponent(filename)
        
        // Ensure file exists to avoid crash when opening; create if missing
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? "".write(to: fileURL, atomically: true, encoding: .utf8)
        }
        
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            self.fileHandle = handle
            
            // Initial Read
            if fromStart {
                let data = try handle.readToEnd() ?? Data()
                lastOffset = try handle.offset()
                let str = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                updateLog(str, replaceAll: true)
            } else {
                lastOffset = try handle.seekToEnd()
            }
            
            // Setup DispatchSource to watch for writes
            let fileDescriptor = handle.fileDescriptor
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fileDescriptor,
                eventMask: .write,
                queue: DispatchQueue.main
            )
            
            source.setEventHandler { [weak self] in
                self?.readNewData()
            }
            
            source.setCancelHandler {
                try? handle.close()
            }
            
            source.resume()
            self.source = source
            self.isWatching = true
            
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = .init("Could not open file: \(error.localizedDescription)")
            }
        }
    }
    
    private func readNewData() {
        guard let handle = fileHandle else { return }

        do {
            let fileSize = try handle.seekToEnd()
            if fileSize < lastOffset {
                try handle.seek(toOffset: 0)
                let data = try handle.readToEnd() ?? Data()
                lastOffset = try handle.offset()
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                updateLog(text, replaceAll: true)
            } else {
                try handle.seek(toOffset: lastOffset)
                let data = try handle.readToEnd() ?? Data()
                lastOffset = try handle.offset()
                if !data.isEmpty {
                    let newString = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    if !newString.isEmpty {
                        updateLog(newString)
                    }
                }
            }
        } catch {
            errorMessage = .init("Could not read log file: \(error.localizedDescription)")
        }
    }

    private func updateLog(_ logs: String, replaceAll: Bool = false) {
        let maxLines = max(1, logPreservedLines)
        let newLines = logs
            .split(separator: "\n")
            .suffix(maxLines)
            .map { LogLine(text: String($0)) }
        let lines =
            (replaceAll ? [] : self.logContent).suffix(
                max(0, maxLines - newLines.count)
            ) + newLines

        if Thread.isMainThread {
            self.logContent = lines
        } else {
            DispatchQueue.main.async {
                self.logContent = lines
            }
        }
    }
    
    func stop() {
        source?.cancel()
        source = nil
        fileHandle = nil
        lastOffset = 0
        isWatching = false
    }

    func clear(
        appGroupID: String,
        filename: String,
        providerClear: (() async throws -> Void)? = nil
    ) async {
        let wasWatching = isWatching
        stop()

        do {
            if let providerClear {
                try await providerClear()
            } else {
                try clearLogFile(appGroupID: appGroupID, filename: filename)
            }

            logContent = []
        } catch {
            errorMessage = .init("Could not clear log: \(error.localizedDescription)")
        }

        if wasWatching {
            startWatching(appGroupID: appGroupID, filename: filename, fromStart: true)
        }
    }

    private func clearLogFile(appGroupID: String, filename: String) throws {
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            throw CocoaError(.fileNoSuchFile)
        }

        let fileURL = containerURL.appendingPathComponent(filename)

        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }

        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.truncate(atOffset: 0)
        try handle.close()
    }
    
    @MainActor
    deinit {
        source?.cancel()
        source = nil
        fileHandle = nil
        lastOffset = 0
    }
}
