import Foundation

enum BackupError: LocalizedError {
    case invalidArchive

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "The selected backup file does not contain valid Agents Lab session data."
        }
    }
}

@MainActor
enum BackupService {
    private static var webKitRootURL: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return library.appendingPathComponent("WebKit", isDirectory: true)
    }

    private static var websiteDataLocation: URL {
        let direct = webKitRootURL.appendingPathComponent("WebsiteData", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.krishnapandey.AgentsLab"
        let bundled = webKitRootURL.appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("WebsiteData", isDirectory: true)
        if FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        return direct
    }

    static func exportBackup(store: SessionStore) throws -> URL {
        store.saveNow()

        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("AgentsLabBackup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        if fm.fileExists(atPath: store.storageURL.path) {
            try fm.copyItem(at: store.storageURL, to: stagingRoot.appendingPathComponent("sessions.json"))
        }

        let websiteDataSrc = websiteDataLocation
        if fm.fileExists(atPath: websiteDataSrc.path) {
            try fm.copyItem(at: websiteDataSrc, to: stagingRoot.appendingPathComponent("WebsiteData", isDirectory: true))
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        let outURL = fm.temporaryDirectory.appendingPathComponent("AgentsLab-Backup-\(formatter.string(from: Date())).zip")
        if fm.fileExists(atPath: outURL.path) {
            try fm.removeItem(at: outURL)
        }
        try ZipArchive.createZip(fromDirectory: stagingRoot, rootFolderName: "AgentsLabBackup", to: outURL)
        return outURL
    }

    static func importBackup(from zipURL: URL, into store: SessionStore) throws {
        let accessing = zipURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { zipURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let extractDir = fm.temporaryDirectory.appendingPathComponent("AgentsLabRestore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractDir) }

        try ZipArchive.extractZip(at: zipURL, to: extractDir)

        let directSessions = extractDir.appendingPathComponent("sessions.json")
        let nestedDir = extractDir.appendingPathComponent("AgentsLabBackup", isDirectory: true)
        let nestedSessions = nestedDir.appendingPathComponent("sessions.json")

        let sourceRoot: URL
        if fm.fileExists(atPath: nestedSessions.path) {
            sourceRoot = nestedDir
        } else if fm.fileExists(atPath: directSessions.path) {
            sourceRoot = extractDir
        } else {
            throw BackupError.invalidArchive
        }

        store.teardownAllControllers()

        let sessionsSrc = sourceRoot.appendingPathComponent("sessions.json")
        if fm.fileExists(atPath: store.storageURL.path) {
            try fm.removeItem(at: store.storageURL)
        }
        try fm.copyItem(at: sessionsSrc, to: store.storageURL)

        let websiteDataSrc = sourceRoot.appendingPathComponent("WebsiteData", isDirectory: true)
        if fm.fileExists(atPath: websiteDataSrc.path) {
            let dest = websiteDataLocation
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: websiteDataSrc, to: dest)
        }

        store.reloadFromDisk()
    }
}
