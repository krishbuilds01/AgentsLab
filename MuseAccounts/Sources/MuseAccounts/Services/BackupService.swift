import Foundation

enum BackupError: LocalizedError {
    case invalidArchive
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "The selected backup file does not contain valid Agents Lab session data."
        case .processFailed(let msg):
            return msg
        }
    }
}

@MainActor
enum BackupService {
    private static var webKitBundleDirURL: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let bundleID = Bundle.main.bundleIdentifier ?? "com.krishnapandey.AgentsLab"
        return library.appendingPathComponent("WebKit", isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
    }

    static func exportBackup(store: SessionStore, to destinationZipURL: URL) throws {
        store.saveNow()

        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("AgentsLabBackup-\(UUID().uuidString)", isDirectory: true)
        let payloadDir = stagingRoot.appendingPathComponent("AgentsLabBackup", isDirectory: true)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        if fm.fileExists(atPath: store.storageURL.path) {
            try fm.copyItem(at: store.storageURL, to: payloadDir.appendingPathComponent("sessions.json"))
        }

        let websiteDataSrc = webKitBundleDirURL.appendingPathComponent("WebsiteData", isDirectory: true)
        if fm.fileExists(atPath: websiteDataSrc.path) {
            let websiteDataDest = payloadDir.appendingPathComponent("WebsiteData", isDirectory: true)
            try fm.copyItem(at: websiteDataSrc, to: websiteDataDest)
        }

        if fm.fileExists(atPath: destinationZipURL.path) {
            try fm.removeItem(at: destinationZipURL)
        }

        try runDitto(args: ["-c", "-k", "--sequesterRsrc", "--keepParent", payloadDir.path, destinationZipURL.path])
    }

    static func importBackup(from zipURL: URL, into store: SessionStore) throws {
        let fm = FileManager.default
        let extractDir = fm.temporaryDirectory.appendingPathComponent("AgentsLabRestore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractDir) }

        try runDitto(args: ["-x", "-k", zipURL.path, extractDir.path])

        // Locate sessions.json either directly or inside AgentsLabBackup/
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
            try fm.createDirectory(at: webKitBundleDirURL, withIntermediateDirectories: true)
            let websiteDataDest = webKitBundleDirURL.appendingPathComponent("WebsiteData", isDirectory: true)
            if fm.fileExists(atPath: websiteDataDest.path) {
                try fm.removeItem(at: websiteDataDest)
            }
            try fm.copyItem(at: websiteDataSrc, to: websiteDataDest)
        }

        store.reloadFromDisk()
    }

    private static func runDitto(args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = args
        let pipe = Pipe()
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let err = String(data: data, encoding: .utf8) ?? "Backup archive operation failed."
            throw BackupError.processFailed(err)
        }
    }
}
