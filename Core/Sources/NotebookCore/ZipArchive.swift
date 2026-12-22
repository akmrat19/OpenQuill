import Foundation

/// A small ZIP reader and writer for backups. Entries are stored uncompressed: ink, JPEG, PDF
/// and AAC data barely compress, and any desktop ZIP tool can still open the result.
public enum ZipArchive {
    public enum Failure: LocalizedError, Equatable {
        case notAnArchive, damaged(String), compressed, tooLarge, unsafePath(String)

        public var errorDescription: String? {
            switch self {
            case .notAnArchive: return "This file is not an OpenQuill backup."
            case .damaged(let name): return "The backup is damaged (\(name))."
            case .compressed:
                return "This backup was re-compressed by another program. Use the original file."
            case .tooLarge: return "Backups larger than 4 GB are not supported. Back up notebooks individually."
            case .unsafePath(let path): return "The backup contains an unsafe file path (\(path))."
            }
        }
    }

    public struct Source {
        let path: String
        let url: URL
        public init(path: String, url: URL) {
            self.path = path
            self.url = url
        }
    }

    // MARK: Writing

    public static func write(_ sources: [Source], to destination: URL) throws {
        guard sources.count < 0xFFFF else { throw Failure.tooLarge }
        try Data().write(to: destination)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        var directory = Data()
        var offset = 0
        for source in sources {
            let body = try Data(contentsOf: source.url, options: .mappedIfSafe)
            let name = Data(source.path.utf8)
            guard name.count < 0xFFFF, offset + body.count + name.count + 30 < 0xFFFF_FFFF else {
                throw Failure.tooLarge
            }

            var fields = Data()
            fields.append16(20)            // version needed
            fields.append16(0x0800)        // UTF-8 names
            fields.append16(0)             // stored
            fields.append16(0)             // time
            fields.append16(0x21)          // date: 1980-01-01
            fields.append32(crc32(body))
            fields.append32(body.count)
            fields.append32(body.count)
            fields.append16(name.count)
            fields.append16(0)             // extra length

            var local = Data()
            local.append32(0x0403_4B50)
            local.append(fields)
            local.append(name)
            try output.write(contentsOf: local)
            try output.write(contentsOf: body)

            directory.append32(0x0201_4B50)
            directory.append16(20)         // version made by
            directory.append(fields)
            directory.append16(0)          // comment length
            directory.append16(0)          // disk
            directory.append16(0)          // internal attributes
            directory.append32(0)          // external attributes
            directory.append32(offset)
            directory.append(name)
            offset += local.count + body.count
        }
        guard offset + directory.count < 0xFFFF_FFFF else { throw Failure.tooLarge }

        var end = Data()
        end.append32(0x0605_4B50)
        end.append16(0)
        end.append16(0)
        end.append16(sources.count)
        end.append16(sources.count)
        end.append32(directory.count)
        end.append32(offset)
        end.append16(0)
        try output.write(contentsOf: directory)
        try output.write(contentsOf: end)
    }

    // MARK: Reading

    /// Extracts every entry into `folder`, checking paths and checksums.
    public static func extract(_ archive: URL, to folder: URL) throws {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard data.count >= 22 else { throw Failure.notAnArchive }

        var end = data.count - 22
        let earliest = max(0, end - 0xFFFF)
        while try data.read32(end) != 0x0605_4B50 {
            end -= 1
            guard end >= earliest else { throw Failure.notAnArchive }
        }
        let count = try data.read16(end + 10)
        var cursor = try data.read32(end + 16)

        for _ in 0..<count {
            guard try data.read32(cursor) == 0x0201_4B50 else { throw Failure.damaged("file list") }
            let method = try data.read16(cursor + 10)
            let checksum = try data.read32(cursor + 16)
            let size = try data.read32(cursor + 24)
            let nameLength = try data.read16(cursor + 28)
            let skipped = try data.read16(cursor + 30) + data.read16(cursor + 32)
            let local = try data.read32(cursor + 42)
            let path = String(decoding: try data.slice(cursor + 46, nameLength), as: UTF8.self)
            cursor += 46 + nameLength + skipped

            if path.hasSuffix("/") { continue }
            guard isSafe(path) else { throw Failure.unsafePath(path) }
            guard method == 0 else { throw Failure.compressed }
            guard try data.read32(local) == 0x0403_4B50 else { throw Failure.damaged(path) }
            let start = try local + 30 + data.read16(local + 26) + data.read16(local + 28)
            let body = try data.slice(start, size)
            guard Int(crc32(body)) == checksum else { throw Failure.damaged(path) }

            let target = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: target)
        }
    }

    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in
            value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        crcTable.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in
                var crc: UInt32 = 0xFFFF_FFFF
                for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
                return crc ^ 0xFFFF_FFFF
            }
        }
    }
}

private extension Data {
    mutating func append16(_ value: Int) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }

    mutating func append32(_ value: Int) {
        append16(value & 0xFFFF)
        append16((value >> 16) & 0xFFFF)
    }

    mutating func append32(_ value: UInt32) { append32(Int(value)) }

    func slice(_ offset: Int, _ length: Int) throws -> Data {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
            throw ZipArchive.Failure.damaged("truncated")
        }
        return subdata(in: startIndex + offset ..< startIndex + offset + length)
    }

    func read16(_ offset: Int) throws -> Int {
        guard offset >= 0, offset + 2 <= count else { throw ZipArchive.Failure.damaged("truncated") }
        return Int(self[startIndex + offset]) | Int(self[startIndex + offset + 1]) << 8
    }

    func read32(_ offset: Int) throws -> Int {
        try read16(offset) | read16(offset + 2) << 16
    }
}
