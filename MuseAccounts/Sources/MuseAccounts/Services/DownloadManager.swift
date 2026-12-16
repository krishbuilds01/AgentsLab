import AppKit
import Combine
import Foundation

struct DownloadRecord: Identifiable, Codable {
    enum Status: Equatable, Codable {
        case downloading
        case completed
        case failed(String)
    }

    let id: UUID
    let filename: String
    let destinationURL: URL
    var status: Status
    let startedAt: Date
    var progress: Double
    var completedBytes: Int64
    var totalBytes: Int64

    init(
        id: UUID,
        filename: String,
        destinationURL: URL,
        status: Status,
        startedAt: Date,
        progress: Double = 0,
        completedBytes: Int64 = 0,
        totalBytes: Int64 = 0
    ) {
        self.id = id
        self.filename = filename
        self.destinationURL = destinationURL
        self.status = status
        self.startedAt = startedAt
        self.progress = progress
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }

    enum CodingKeys: String, CodingKey {
        case id, filename, destinationURL, status, startedAt, progress, completedBytes, totalBytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        filename = try c.decode(String.self, forKey: .filename)
        destinationURL = try c.decode(URL.self, forKey: .destinationURL)
        status = try c.decode(Status.self, forKey: .status)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? (status == .completed ? 1.0 : 0.0)
        completedBytes = try c.decodeIfPresent(Int64.self, forKey: .completedBytes) ?? 0
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published var downloads: [DownloadRecord] = []
    @Published var activeDownloadProgress: Double?
    @Published var currentDownloadDirectory: URL
    @Published var askWhereToSave: Bool {
        didSet {
            UserDefaults.standard.set(askWhereToSave, forKey: Self.askWhereToSaveKey)
        }
    }

    private let historyURL: URL
    private let ioQueue = DispatchQueue(label: "com.agentslab.downloads.io", qos: .utility)

    private static let customDirDefaultsKey = "com.agentslab.customDownloadDirectoryPath"
    private static let askWhereToSaveKey = "com.agentslab.askWhereToSave"

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MuseAccounts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.historyURL = dir.appendingPathComponent("downloads.json")

        let defaultDownloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        if let savedPath = UserDefaults.standard.string(forKey: Self.customDirDefaultsKey),
           !savedPath.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: savedPath, isDirectory: &isDir), isDir.boolValue {
                self.currentDownloadDirectory = URL(fileURLWithPath: savedPath, isDirectory: true)
            } else {
                self.currentDownloadDirectory = defaultDownloads
            }
        } else {
            self.currentDownloadDirectory = defaultDownloads
        }
        self.askWhereToSave = UserDefaults.standard.bool(forKey: Self.askWhereToSaveKey)

        loadHistory()
    }

    func setDownloadDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        UserDefaults.standard.set(url.path, forKey: Self.customDirDefaultsKey)
        currentDownloadDirectory = url
    }

    func resetDownloadDirectoryToDefault() {
        UserDefaults.standard.removeObject(forKey: Self.customDirDefaultsKey)
        currentDownloadDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
    }

    func chooseDownloadDirectory(relativeTo window: NSWindow? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Choose Download Folder"
        panel.prompt = "Select Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentDownloadDirectory

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            self?.setDownloadDirectory(url)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
    }

    func uniqueDestinationURL(for suggestedFilename: String) -> URL {
        let downloadsDir = currentDownloadDirectory
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let sanitized = suggestedFilename.isEmpty ? "MuseDownload" : suggestedFilename
        let baseURL = downloadsDir.appendingPathComponent(sanitized)

        if !FileManager.default.fileExists(atPath: baseURL.path) {
            return baseURL
        }

        let ext = baseURL.pathExtension
        let stem = baseURL.deletingPathExtension().lastPathComponent
        var counter = 1
        while true {
            let candidateName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let candidateURL = downloadsDir.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            counter += 1
        }
    }

    @discardableResult
    func registerDownload(filename: String, destinationURL: URL) -> UUID {
        let id = UUID()
        let record = DownloadRecord(
            id: id,
            filename: destinationURL.lastPathComponent,
            destinationURL: destinationURL,
            status: .downloading,
            startedAt: Date()
        )
        downloads.insert(record, at: 0)
        if downloads.count > 100 {
            downloads = Array(downloads.prefix(100))
        }
        recomputeActiveProgress()
        saveHistory()
        return id
    }

    func updateProgress(id: UUID, fractionCompleted: Double, completedBytes: Int64, totalBytes: Int64) {
        guard let idx = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[idx].progress = min(max(fractionCompleted, 0.0), 1.0)
        downloads[idx].completedBytes = completedBytes
        downloads[idx].totalBytes = totalBytes
        recomputeActiveProgress()
    }

    func markCompleted(id: UUID) {
        if let idx = downloads.firstIndex(where: { $0.id == id }) {
            downloads[idx].status = .completed
            downloads[idx].progress = 1.0
            recomputeActiveProgress()
            saveHistory()
        }
    }

    func markFailed(id: UUID, error: String) {
        if let idx = downloads.firstIndex(where: { $0.id == id }) {
            downloads[idx].status = .failed(error)
            recomputeActiveProgress()
            saveHistory()
        }
    }

    private func recomputeActiveProgress() {
        let active = downloads.filter { $0.status == .downloading }
        if active.isEmpty {
            activeDownloadProgress = nil
        } else {
            let sum = active.reduce(0.0) { $0 + $1.progress }
            activeDownloadProgress = sum / Double(active.count)
        }
    }

    func clearHistory() {
        downloads.removeAll { $0.status != .downloading }
        saveHistory()
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let items = try? JSONDecoder().decode([DownloadRecord].self, from: data) else { return }
        downloads = items.map { rec in
            var r = rec
            if r.status == .downloading {
                r.status = .failed("Interrupted")
            }
            return r
        }
    }

    private func saveHistory() {
        let snapshot = downloads
        let url = historyURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openDownloadsFolder() {
        NSWorkspace.shared.open(currentDownloadDirectory)
    }
}
