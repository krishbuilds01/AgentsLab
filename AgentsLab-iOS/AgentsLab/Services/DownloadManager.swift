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
    let relativePath: String
    var status: Status
    let startedAt: Date

    var fileURL: URL {
        DownloadManager.downloadsDirectory.appendingPathComponent(relativePath)
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published var downloads: [DownloadRecord] = []
    private let historyURL: URL

    nonisolated static var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("AgentsLab", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.historyURL = dir.appendingPathComponent("downloads.json")
        loadHistory()
    }

    func uniqueDestinationURL(for suggestedFilename: String) -> URL {
        let dir = Self.downloadsDirectory
        let sanitized = suggestedFilename.isEmpty ? "MuseDownload" : suggestedFilename
        let baseURL = dir.appendingPathComponent(sanitized)
        if !FileManager.default.fileExists(atPath: baseURL.path) {
            return baseURL
        }
        let ext = baseURL.pathExtension
        let stem = baseURL.deletingPathExtension().lastPathComponent
        var counter = 1
        while true {
            let name = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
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
            relativePath: destinationURL.lastPathComponent,
            status: .downloading,
            startedAt: Date()
        )
        downloads.insert(record, at: 0)
        if downloads.count > 100 {
            downloads = Array(downloads.prefix(100))
        }
        saveHistory()
        return id
    }

    func markCompleted(id: UUID) {
        if let idx = downloads.firstIndex(where: { $0.id == id }) {
            downloads[idx].status = .completed
            saveHistory()
        }
    }

    func markFailed(id: UUID, error: String) {
        if let idx = downloads.firstIndex(where: { $0.id == id }) {
            downloads[idx].status = .failed(error)
            saveHistory()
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
        if let data = try? JSONEncoder().encode(downloads) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }
}
