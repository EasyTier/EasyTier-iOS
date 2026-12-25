import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct DerpMapSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var peers: [NetworkProfile.PeerSetting]

    @State private var source = ""
    @State private var isLoading = false
    @State private var importError: DerpMapImportError?
    @State private var importResult: (added: Int, skipped: Int)?
    @State private var copiedPublicURL = false
    @State private var activeTask: Task<Void, Never>?

    private var trimmedSource: String {
        source.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var inputError: DerpMapImportError? {
        DerpMapImporter.validateSource(source)
    }

    private var displayedError: DerpMapImportError? {
        inputError ?? importError
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "derp_map.source",
                        text: $source,
                        prompt: Text("derp_map.source"),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .font(.body.monospaced())
                    .lineLimit(4...8)
                    .adaptiveNoTextInputAutocapitalization()
                    .autocorrectionDisabled()
                    .disabled(isLoading)
                    .onChange(of: source) { _ in
                        importError = nil
                        importResult = nil
                    }
                } header: {
                    Text("derp_map.source")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let displayedError, let message = displayedError.errorDescription {
                            Text(message)
                                .foregroundStyle(.red)
                        }
                        if let importResult {
                            Text(
                                String(
                                    format: String(localized: "derp_map.success"),
                                    Int64(importResult.added),
                                    Int64(importResult.skipped)
                                )
                            )
                            .foregroundStyle(.tint)
                        }
                        Text("derp_map.help")
                    }
                }

                Section {
                    HStack(spacing: 12) {
                        Text(verbatim: DerpMapImporter.publicMapURL)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button(action: copyPublicURL) {
                            Label(
                                copiedPublicURL ? "derp_map.copied" : "derp_map.copy",
                                systemImage: copiedPublicURL ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("derp_map.example")
                } footer: {
                    Text("derp_map.tailcat")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("derp_map.add")
            .adaptiveNavigationBarTitleInline()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") {
                        activeTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isLoading {
                        ProgressView()
                    } else {
                        Button("derp_map.confirm") {
                            startImport()
                        }
                        .disabled(trimmedSource.isEmpty || inputError != nil)
                    }
                }
            }
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    private func copyPublicURL() {
#if os(iOS)
        UIPasteboard.general.string = DerpMapImporter.publicMapURL
#elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(DerpMapImporter.publicMapURL, forType: .string)
#endif
        copiedPublicURL = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            copiedPublicURL = false
        }
    }

    private func startImport() {
        guard !isLoading, !trimmedSource.isEmpty, inputError == nil else { return }
        let input = trimmedSource
        importError = nil
        importResult = nil
        isLoading = true

        activeTask?.cancel()
        activeTask = Task {
            do {
                let imported = try await DerpMapImporter.importPeers(from: input)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    importResult = DerpMapImporter.mergePeers(imported: imported, into: &peers)
                    isLoading = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    isLoading = false
                }
            } catch let error as DerpMapImportError {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    importError = error
                    isLoading = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    importError = .fetchFailed
                    isLoading = false
                }
            }
        }
    }
}
