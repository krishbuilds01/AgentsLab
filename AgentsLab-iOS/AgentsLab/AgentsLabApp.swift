import SwiftUI

@main
struct AgentsLabApp: App {
    @StateObject private var store = SessionStore()
    @State private var importError: String?
    @State private var showImportSuccess = false

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .onOpenURL { url in
                    guard url.pathExtension.lowercased() == "zip" else { return }
                    do {
                        try BackupService.importBackup(from: url, into: store)
                        showImportSuccess = true
                    } catch {
                        importError = error.localizedDescription
                    }
                }
                .alert("Backup Imported", isPresented: $showImportSuccess) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("All tabs, categories, proxies, and sessions were restored.")
                }
                .alert("Import Failed", isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(importError ?? "")
                }
        }
    }
}
