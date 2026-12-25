// SPDX-License-Identifier: GPL-3.0-only
// Exact Swift port of Revera's DashFlacRemux.kt: remuxes MPEG-DASH fMP4-FLAC into a native seekable .flac file.

import Foundation

public enum DashFlacError: LocalizedError {
    case invalidManifest
    case missingStreamInfo
    case segmentDownloadFailed(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidManifest: return "Invalid DASH-FLAC manifest"
        case .missingStreamInfo: return "Init segment missing dfLa STREAMINFO box"
        case .segmentDownloadFailed(let n): return "DASH segment \(n) download failed"
        }
    }
}

public enum DashFlacRemuxer {
    public struct ParsedMPD: Sendable {
        public let initURL: String
        public let mediaTemplate: String
        public let startNumber: Int
        public let segmentCount: Int
    }

    public static func decodeMPD(from raw: String) -> String? {
        if raw.contains("<MPD") { return raw }
        let b64: String
        if let idx = raw.range(of: "base64,") {
            b64 = String(raw[idx.upperBound...])
        } else {
            b64 = raw
        }
        let cleaned = b64.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let data = Data(base64Encoded: cleaned),
              let xml = String(data: data, encoding: .utf8),
              xml.contains("<MPD") else { return nil }
        return xml
    }

    public static func parseMPD(_ xml: String) -> ParsedMPD? {
        guard let initRaw = firstMatch(in: xml, pattern: #"initialization="([^"]+)""#),
              let mediaRaw = firstMatch(in: xml, pattern: #"media="([^"]+)""#) else { return nil }
        let startNumber = firstMatch(in: xml, pattern: #"startNumber="(\d+)""#).flatMap(Int.init) ?? 1
        let count = segmentCount(in: xml)
        guard count > 0 else { return nil }
        return ParsedMPD(
            initURL: htmlUnescape(initRaw),
            mediaTemplate: htmlUnescape(mediaRaw),
            startNumber: startNumber,
            segmentCount: count
        )
    }

    public static func segmentCount(in mpd: String) -> Int {
        guard let sRegex = try? NSRegularExpression(pattern: #"<S\b[^>]*/?>"#),
              let rRegex = try? NSRegularExpression(pattern: #"\br="(\d+)""#) else { return 0 }
        let ns = mpd as NSString
        var total = 0
        for m in sRegex.matches(in: mpd, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            let tagNS = tag as NSString
            let repeatCount: Int
            if let rm = rRegex.firstMatch(in: tag, range: NSRange(location: 0, length: tagNS.length)) {
                repeatCount = Int(tagNS.substring(with: rm.range(at: 1))) ?? 0
            } else {
                repeatCount = 0
            }
            total += 1 + repeatCount
        }
        return total
    }

    /// Pulls STREAMINFO metadata block bytes out of an fMP4 init segment's `dfLa` box.
    public static func extractFlacStreamInfo(from initData: Data) -> Data? {
        let bytes = [UInt8](initData)
        let tag: [UInt8] = [0x64, 0x66, 0x4c, 0x61] // "dfLa"
        guard let k = indexOf(bytes, needle: tag), k + 12 <= bytes.count else { return nil }
        // dfLa(4) + FullBox version/flags(4) + metadata block header(4) -> STREAMINFO
        let len = (Int(bytes[k + 9]) << 16) | (Int(bytes[k + 10]) << 8) | Int(bytes[k + 11])
        guard len > 0, k + 12 + len <= bytes.count else { return nil }
        return Data(bytes[(k + 12)..<(k + 12 + len)])
    }

    /// Extracts all `mdat` box payloads (raw FLAC frames) from an fMP4 media segment.
    public static func extractMdatPayloads(from segment: Data) -> Data {
        let bytes = [UInt8](segment)
        var out = Data()
        var i = 0
        while i + 8 <= bytes.count {
            var size: UInt64 = (UInt64(bytes[i]) << 24) | (UInt64(bytes[i + 1]) << 16) |
                (UInt64(bytes[i + 2]) << 8) | UInt64(bytes[i + 3])
            var hdr = 8
            if size == 1 {
                guard i + 16 <= bytes.count else { break }
                size = 0
                for b in 0..<8 { size = (size << 8) | UInt64(bytes[i + 8 + b]) }
                hdr = 16
            } else if size == 0 {
                size = UInt64(bytes.count - i)
            }
            guard size >= UInt64(hdr), i + Int(size) <= bytes.count else { break }
            if bytes[i + 4] == 0x6D && bytes[i + 5] == 0x64 && bytes[i + 6] == 0x61 && bytes[i + 7] == 0x74 {
                out.append(contentsOf: bytes[(i + hdr)..<(i + Int(size))])
            }
            i += Int(size)
        }
        return out
    }

    public static func buildFlacHeader(streamInfo: Data) -> Data {
        var header = Data([0x66, 0x4c, 0x61, 0x43]) // "fLaC"
        header.append(0x80) // last-metadata-block flag | STREAMINFO(0)
        header.append(UInt8((streamInfo.count >> 16) & 0xFF))
        header.append(UInt8((streamInfo.count >> 8) & 0xFF))
        header.append(UInt8(streamInfo.count & 0xFF))
        header.append(streamInfo)
        return header
    }

    /// Downloads and remuxes a DASH-FLAC manifest into a native `.flac` file on disk for instant AVPlayer playback.
    public static func remuxToFile(
        manifestRaw: String,
        headers: [String: String],
        destinationURL: URL,
        session: URLSession = .shared
    ) async throws -> URL {
        guard let xml = decodeMPD(from: manifestRaw),
              let mpd = parseMPD(xml) else {
            throw DashFlacError.invalidManifest
        }
        let initData = try await fetchBytes(urlString: mpd.initURL, headers: headers, session: session)
        guard let streamInfo = extractFlacStreamInfo(from: initData) else {
            throw DashFlacError.missingStreamInfo
        }

        let fm = FileManager.default
        try? fm.removeItem(at: destinationURL)
        fm.createFile(atPath: destinationURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: destinationURL)
        defer { try? fh.close() }

        try fh.write(contentsOf: buildFlacHeader(streamInfo: streamInfo))

        // Fetch segments in batches of 6 in parallel and write strictly in order.
        let numbers = Array(mpd.startNumber..<(mpd.startNumber + mpd.segmentCount))
        let batchSize = 6
        var idx = 0
        while idx < numbers.count {
            let batch = Array(numbers[idx..<min(idx + batchSize, numbers.count)])
            let fetched: [(Int, Data)] = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                for num in batch {
                    let segURL = mpd.mediaTemplate.replacingOccurrences(of: "$Number$", with: String(num))
                    group.addTask {
                        let d = try await fetchBytes(urlString: segURL, headers: headers, session: session)
                        return (num, d)
                    }
                }
                var results: [(Int, Data)] = []
                for try await item in group { results.append(item) }
                return results.sorted { $0.0 < $1.0 }
            }
            for (_, segData) in fetched {
                let mdat = extractMdatPayloads(from: segData)
                if !mdat.isEmpty { try fh.write(contentsOf: mdat) }
            }
            idx += batchSize
        }
        return destinationURL
    }

    private static func fetchBytes(urlString: String, headers: [String: String], session: URLSession) async throws -> Data {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw DashFlacError.invalidManifest
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        for (k, v) in headers {
            let low = k.lowercased()
            if ["host", "content-length", "connection", "cookie", "transfer-encoding"].contains(low) { continue }
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw DashFlacError.segmentDownloadFailed(code) }
        return data
    }

    private static func htmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func indexOf(_ haystack: [UInt8], needle: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) {
            var matched = true
            for j in 0..<needle.count {
                if haystack[i + j] != needle[j] { matched = false; break }
            }
            if matched { return i }
        }
        return nil
    }
}
