import Compression
import Foundation

enum ZipArchiveError: LocalizedError {
    case invalidZip
    case unsupportedCompression(UInt16)
    case ioError(String)

    var errorDescription: String? {
        switch self {
        case .invalidZip: return "Invalid or corrupted backup .zip archive."
        case .unsupportedCompression(let m): return "Unsupported ZIP compression method (\(m))."
        case .ioError(let msg): return msg
        }
    }
}

enum ZipArchive {
    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    static func createZip(fromDirectory rootDir: URL, rootFolderName: String, to destinationURL: URL) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: rootDir, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
            throw ZipArchiveError.ioError("Could not read directory for backup.")
        }

        var archive = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isDirectoryKey])
            let relPath = fileURL.path.replacingOccurrences(of: rootDir.path + "/", with: "")
            let zipPath = rootFolderName + "/" + relPath + (values.isDirectory == true ? "/" : "")
            guard let nameData = zipPath.data(using: .utf8) else { continue }

            let rawData: Data
            let compressedData: Data
            let method: UInt16
            let crc: UInt32

            if values.isDirectory == true {
                rawData = Data()
                compressedData = Data()
                method = 0
                crc = 0
            } else {
                rawData = try Data(contentsOf: fileURL)
                crc = crc32(rawData)
                if rawData.count > 64, let deflated = compressDeflate(rawData), deflated.count < rawData.count {
                    compressedData = deflated
                    method = 8
                } else {
                    compressedData = rawData
                    method = 0
                }
            }

            let localOffset = UInt32(archive.count)
            archive.appendUInt32(0x04034B50) // Local file header
            archive.appendUInt16(20) // version needed
            archive.appendUInt16(0x0800) // UTF-8 flag
            archive.appendUInt16(method)
            archive.appendUInt16(0) // mod time
            archive.appendUInt16(0) // mod date
            archive.appendUInt32(crc)
            archive.appendUInt32(UInt32(compressedData.count))
            archive.appendUInt32(UInt32(rawData.count))
            archive.appendUInt16(UInt16(nameData.count))
            archive.appendUInt16(0) // extra len
            archive.append(nameData)
            archive.append(compressedData)

            centralDirectory.appendUInt32(0x02014B50) // Central dir header
            centralDirectory.appendUInt16(20)
            centralDirectory.appendUInt16(20)
            centralDirectory.appendUInt16(0x0800)
            centralDirectory.appendUInt16(method)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt32(crc)
            centralDirectory.appendUInt32(UInt32(compressedData.count))
            centralDirectory.appendUInt32(UInt32(rawData.count))
            centralDirectory.appendUInt16(UInt16(nameData.count))
            centralDirectory.appendUInt16(0) // extra
            centralDirectory.appendUInt16(0) // comment
            centralDirectory.appendUInt16(0) // disk start
            centralDirectory.appendUInt16(0) // internal attrs
            centralDirectory.appendUInt32(values.isDirectory == true ? 0x10 : 0)
            centralDirectory.appendUInt32(localOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralDirectory)

        archive.appendUInt32(0x06054B50) // EOCD
        archive.appendUInt16(0)
        archive.appendUInt16(0)
        archive.appendUInt16(entryCount)
        archive.appendUInt16(entryCount)
        archive.appendUInt32(UInt32(centralDirectory.count))
        archive.appendUInt32(cdOffset)
        archive.appendUInt16(0)

        try archive.write(to: destinationURL, options: .atomic)
    }

    static func extractZip(at zipURL: URL, to destinationDir: URL) throws {
        let data = try Data(contentsOf: zipURL)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        // Find End of Central Directory (0x06054B50)
        guard data.count >= 22 else { throw ZipArchiveError.invalidZip }
        var eocdOffset: Int?
        let minOffset = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: minOffset, by: -1) {
            if data.readUInt32(at: i) == 0x06054B50 {
                eocdOffset = i
                break
            }
        }
        guard let eocd = eocdOffset else { throw ZipArchiveError.invalidZip }
        let totalEntries = Int(data.readUInt16(at: eocd + 10))
        var cursor = Int(data.readUInt32(at: eocd + 16))

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count, data.readUInt32(at: cursor) == 0x02014B50 else {
                throw ZipArchiveError.invalidZip
            }
            let method = data.readUInt16(at: cursor + 10)
            let compSize = Int(data.readUInt32(at: cursor + 20))
            let uncompSize = Int(data.readUInt32(at: cursor + 24))
            let nameLen = Int(data.readUInt16(at: cursor + 28))
            let extraLen = Int(data.readUInt16(at: cursor + 30))
            let commentLen = Int(data.readUInt16(at: cursor + 32))
            let localOffset = Int(data.readUInt32(at: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= data.count else { throw ZipArchiveError.invalidZip }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let entryName = String(data: nameData, encoding: .utf8) ?? ""
            cursor = nameStart + nameLen + extraLen + commentLen

            if entryName.isEmpty || entryName.contains("..") || entryName.hasPrefix("__MACOSX") {
                continue
            }

            let outURL = destinationDir.appendingPathComponent(entryName)
            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
                continue
            }

            guard localOffset + 30 <= data.count, data.readUInt32(at: localOffset) == 0x04034B50 else {
                throw ZipArchiveError.invalidZip
            }
            let localNameLen = Int(data.readUInt16(at: localOffset + 26))
            let localExtraLen = Int(data.readUInt16(at: localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLen + localExtraLen
            guard payloadStart + compSize <= data.count else { throw ZipArchiveError.invalidZip }
            let compData = data.subdata(in: payloadStart..<(payloadStart + compSize))

            try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            let outData: Data
            switch method {
            case 0:
                outData = compData
            case 8:
                outData = try decompressDeflate(compData, expectedSize: max(uncompSize, compData.count * 4))
            default:
                throw ZipArchiveError.unsupportedCompression(method)
            }
            try outData.write(to: outURL, options: .atomic)
        }
    }

    private static func compressDeflate(_ data: Data) -> Data? {
        if data.isEmpty { return Data() }
        let destCapacity = data.count + 512
        var dest = Data(count: destCapacity)
        let compressedSize = data.withUnsafeBytes { srcPtr -> Int in
            dest.withUnsafeMutableBytes { dstPtr -> Int in
                guard let src = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dst = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_encode_buffer(dst, destCapacity, src, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard compressedSize > 0 else { return nil }
        dest.count = compressedSize
        return dest
    }

    private static func decompressDeflate(_ data: Data, expectedSize: Int) throws -> Data {
        if data.isEmpty { return Data() }
        var capacity = max(expectedSize, 4096)
        for _ in 0..<5 {
            var dest = Data(count: capacity)
            let decodedSize = data.withUnsafeBytes { srcPtr -> Int in
                dest.withUnsafeMutableBytes { dstPtr -> Int in
                    guard let src = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let dst = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                    return compression_decode_buffer(dst, capacity, src, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if decodedSize > 0 && decodedSize < capacity {
                dest.count = decodedSize
                return dest
            }
            capacity *= 2
        }
        throw ZipArchiveError.invalidZip
    }
}

private extension Data {
    mutating func appendUInt16(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readUInt16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
