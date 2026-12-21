// SPDX-License-Identifier: GPL-3.0-only
// Minimal pure-Swift ZIP reader using Apple's built-in Compression framework (raw DEFLATE).

import Foundation
import Compression

public enum ZipError: LocalizedError {
    case invalidArchive(String)
    case tooLarge
    case tooManyFiles
    case unsafePath(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let m): return "Invalid ZIP archive: \(m)"
        case .tooLarge: return "Extension package exceeds 2 MB limit"
        case .tooManyFiles: return "Extension package exceeds 30-file limit"
        case .unsafePath(let p): return "Unsafe path in archive: \(p)"
        case .unsupportedCompression(let m): return "Unsupported ZIP compression method: \(m)"
        case .decompressionFailed(let f): return "Failed to decompress \(f)"
        }
    }
}

public enum ZipExtractor {
    public static let maxZipBytes = 2 * 1024 * 1024
    public static let maxEntryCount = 30
    public static let maxEntryUncompressedBytes = 4 * 1024 * 1024

    public static func extractFiles(from data: Data) throws -> [String: Data] {
        guard data.count <= maxZipBytes else { throw ZipError.tooLarge }
        guard data.count >= 22 else { throw ZipError.invalidArchive("too short") }

        let bytes = [UInt8](data)
        // Find End of Central Directory (EOCD) signature 0x06054b50 from the end.
        let minEocd = max(0, bytes.count - 65_557)
        var eocdOffset = -1
        for i in stride(from: bytes.count - 22, through: minEocd, by: -1) {
            if bytes[i] == 0x50 && bytes[i + 1] == 0x4b && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                eocdOffset = i
                break
            }
        }
        guard eocdOffset >= 0 else { throw ZipError.invalidArchive("missing EOCD") }

        let entryCount = Int(readU16(bytes, eocdOffset + 10))
        let cdOffset = Int(readU32(bytes, eocdOffset + 16))
        guard entryCount <= maxEntryCount else { throw ZipError.tooManyFiles }
        guard cdOffset >= 0, cdOffset < bytes.count else { throw ZipError.invalidArchive("bad central directory offset") }

        var result: [String: Data] = [:]
        var cursor = cdOffset

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count else { throw ZipError.invalidArchive("truncated central directory") }
            guard bytes[cursor] == 0x50 && bytes[cursor + 1] == 0x4b && bytes[cursor + 2] == 0x01 && bytes[cursor + 3] == 0x02 else {
                throw ZipError.invalidArchive("bad central directory header")
            }
            let method = readU16(bytes, cursor + 10)
            let compSize = Int(readU32(bytes, cursor + 20))
            let uncompSize = Int(readU32(bytes, cursor + 24))
            let nameLen = Int(readU16(bytes, cursor + 28))
            let extraLen = Int(readU16(bytes, cursor + 30))
            let commentLen = Int(readU16(bytes, cursor + 32))
            let localOffset = Int(readU32(bytes, cursor + 42))

            guard cursor + 46 + nameLen <= bytes.count else { throw ZipError.invalidArchive("truncated filename") }
            let nameData = Data(bytes[(cursor + 46)..<(cursor + 46 + nameLen)])
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                throw ZipError.invalidArchive("non-UTF8 entry name")
            }
            cursor += 46 + nameLen + extraLen + commentLen

            if rawName.hasSuffix("/") { continue }
            if rawName.hasPrefix("/") || rawName.contains("..") || rawName.contains("\\") {
                throw ZipError.unsafePath(rawName)
            }
            guard uncompSize >= 0, uncompSize <= maxEntryUncompressedBytes else {
                throw ZipError.tooLarge
            }

            // Read local file header to locate payload.
            guard localOffset + 30 <= bytes.count,
                  bytes[localOffset] == 0x50 && bytes[localOffset + 1] == 0x4b && bytes[localOffset + 2] == 0x03 && bytes[localOffset + 3] == 0x04 else {
                throw ZipError.invalidArchive("bad local header for \(rawName)")
            }
            let localNameLen = Int(readU16(bytes, localOffset + 26))
            let localExtraLen = Int(readU16(bytes, localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= bytes.count else {
                throw ZipError.invalidArchive("truncated payload for \(rawName)")
            }
            let payload = Data(bytes[dataStart..<(dataStart + compSize)])

            switch method {
            case 0:
                result[rawName] = payload
            case 8:
                result[rawName] = try inflateRaw(payload, expectedSize: uncompSize, name: rawName)
            default:
                throw ZipError.unsupportedCompression(method)
            }
        }
        return result
    }

    public static func inflateRaw(_ compressed: Data, expectedSize: Int, name: String = "stream") throws -> Data {
        if expectedSize == 0 { return Data() }
        let cap = max(expectedSize, 1024)
        var out = Data(count: cap)
        let decodedCount: Int = compressed.withUnsafeBytes { srcRaw in
            out.withUnsafeMutableBytes { dstRaw in
                guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                      let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstPtr, cap, srcPtr, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedCount > 0 else { throw ZipError.decompressionFailed(name) }
        out.count = decodedCount
        return out
    }

    /// Inflates a standard RFC 1950 zlib stream (2-byte header + raw deflate) as used by Kugou KRC.
    public static func inflateZlib(_ zlibData: Data) throws -> Data {
        guard zlibData.count > 6 else { throw ZipError.decompressionFailed("zlib") }
        let rawDeflate = zlibData.subdata(in: 2..<(zlibData.count - 4))
        var cap = max(rawDeflate.count * 8, 16_384)
        for _ in 0..<5 {
            var out = Data(count: cap)
            let decoded: Int = rawDeflate.withUnsafeBytes { srcRaw in
                out.withUnsafeMutableBytes { dstRaw in
                    guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(dstPtr, cap, srcPtr, rawDeflate.count, nil, COMPRESSION_ZLIB)
                }
            }
            if decoded > 0 && decoded < cap {
                out.count = decoded
                return out
            }
            cap *= 2
        }
        throw ZipError.decompressionFailed("zlib buffer overflow")
    }

    private static func readU16(_ b: [UInt8], _ off: Int) -> UInt16 {
        UInt16(b[off]) | (UInt16(b[off + 1]) << 8)
    }

    private static func readU32(_ b: [UInt8], _ off: Int) -> UInt32 {
        UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24)
    }
}
