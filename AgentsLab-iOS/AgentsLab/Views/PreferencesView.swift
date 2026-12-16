import SwiftUI
import UniformTypeIdentifiers

struct PreferencesView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var downloadManager = DownloadManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var proxyText = ""
    @State private var exportURL: URL?
    @State private var showShareSheet = false
    @State private var showImporter = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    var body: some View {
        NavigationStack {
            List {
                // 1. Export & Import (Mac <-> iPhone)
                Section {
                    Button {
                        exportBackup()
                    } label: {
                        Label("Export Backup (.zip) to Mac / AirDrop", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label("Import Backup (.zip) from Mac / Files", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("Sync & Backup (Mac ↔ iPhone)")
                } footer: {
                    Text("Export from Agents Lab on Mac, AirDrop or save the .zip to Files, and import here to transfer all tabs, categories, proxies, and logged-in sessions.")
                }

                // 2. Proxies
                Section {
                    TextEditor(text: $proxyText)
                        .frame(minHeight: 75)
                        .font(.system(.caption, design: .monospaced))
                        .overlay(alignment: .topLeading) {
                            if proxyText.isEmpty {
                                Text("Paste proxies (host:port or host:port:user:pass or socks5://...)")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }

                    HStack {
                        Button("Add Proxies") {
                            let added = store.importProxyList(from: proxyText)
                            if added > 0 {
                                proxyText = ""
                            } else {
                                alertTitle = "No New Proxies"
                                alertMessage = "No valid new proxy lines were found."
                                showAlert = true
                            }
                        }
                        .disabled(proxyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        Button("Clear All", role: .destructive) {
                            store.clearSavedProxies()
                        }
                        .disabled(store.savedProxies.isEmpty)
                    }

                    ForEach(store.savedProxies) { proxy in
                        HStack {
                            Circle()
                                .fill(proxyColor(proxy.health))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(proxy.label)
                                    .font(.caption.weight(.medium))
                                if let info = proxy.lastResolvedInfo {
                                    Text(info)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Saved Proxies (\(store.savedProxies.count))")
                }

                // 3. Downloads
                Section {
                    if downloadManager.downloads.isEmpty {
                        Text("No downloads yet. Saved files appear in the Files app under On My iPhone → Agents Lab → Downloads.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(downloadManager.downloads) { record in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.filename)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text(statusText(record.status))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if record.status == .completed {
                                    ShareLink(item: record.fileURL) {
                                        Image(systemName: "folder")
                                    }
                                }
                            }
                        }
                        Button("Clear Download History", role: .destructive) {
                            downloadManager.clearHistory()
                        }
                    }
                } header: {
                    Text("Downloads")
                }
            }
            .navigationTitle("Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let exportURL {
                    ActivityShareSheet(items: [exportURL])
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url):
                    do {
                        try BackupService.importBackup(from: url, into: store)
                        alertTitle = "Backup Imported"
                        alertMessage = "All tabs, categories, proxies, and sessions were restored."
                        showAlert = true
                    } catch {
                        alertTitle = "Import Failed"
                        alertMessage = error.localizedDescription
                        showAlert = true
                    }
                case .failure(let error):
                    alertTitle = "Import Failed"
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
            .alert(alertTitle, isPresented: $showAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }

    private func exportBackup() {
        do {
            exportURL = try BackupService.exportBackup(store: store)
            showShareSheet = true
        } catch {
            alertTitle = "Export Failed"
            alertMessage = error.localizedDescription
            showAlert = true
        }
    }

    private func proxyColor(_ health: ProxyHealth) -> Color {
        switch health {
        case .working: return .green
        case .failed: return .red
        case .unknown: return .gray
        }
    }

    private func statusText(_ status: DownloadRecord.Status) -> String {
        switch status {
        case .downloading: return "Downloading…"
        case .completed: return "Completed"
        case .failed(let msg): return "Failed: \(msg)"
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
