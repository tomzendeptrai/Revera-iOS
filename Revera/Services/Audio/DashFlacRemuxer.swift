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
        public let timescale: UInt64
        public let segmentDurations: [UInt64]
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
        let timescale = firstMatch(in: xml, pattern: #"timescale="(\d+)""#).flatMap(UInt64.init) ?? 0
        let durations = segmentDurations(in: xml)
        guard !durations.isEmpty else { return nil }
        return ParsedMPD(
            initURL: htmlUnescape(initRaw),
            mediaTemplate: htmlUnescape(mediaRaw),
            startNumber: startNumber,
            segmentCount: durations.count,
            timescale: timescale,
            segmentDurations: durations
        )
    }

    public static func segmentCount(in mpd: String) -> Int {
        segmentDurations(in: mpd).count
    }

    public static func segmentDurations(in mpd: String) -> [UInt64] {
        guard let sRegex = try? NSRegularExpression(pattern: #"<S\b[^>]*/?>"#),
              let dRegex = try? NSRegularExpression(pattern: #"\bd="(\d+)""#),
              let rRegex = try? NSRegularExpression(pattern: #"\br="(\d+)""#) else { return [] }
        let ns = mpd as NSString
        var out: [UInt64] = []
        for m in sRegex.matches(in: mpd, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            let tagNS = tag as NSString
            let dur: UInt64
            if let dm = dRegex.firstMatch(in: tag, range: NSRange(location: 0, length: tagNS.length)) {
                dur = UInt64(tagNS.substring(with: dm.range(at: 1))) ?? 0
            } else {
                dur = 0
            }
            let repeatCount: Int
            if let rm = rRegex.firstMatch(in: tag, range: NSRange(location: 0, length: tagNS.length)) {
                repeatCount = Int(tagNS.substring(with: rm.range(at: 1))) ?? 0
            } else {
                repeatCount = 0
            }
            for _ in 0..<(1 + repeatCount) {
                out.append(dur)
            }
        }
        return out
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

    public struct FlacSeekPoint: Sendable {
        public let sampleNumber: UInt64
        public let streamOffset: UInt64
        public let frameSamples: UInt16
    }

    public static func parseStreamInfoMetrics(_ streamInfo: Data) -> (sampleRate: UInt64, minBlockSize: UInt16) {
        guard streamInfo.count >= 18 else { return (44_100, 4096) }
        let b = [UInt8](streamInfo)
        let minBlock = (UInt16(b[0]) << 8) | UInt16(b[1])
        let sr = (UInt64(b[10]) << 12) | (UInt64(b[11]) << 4) | (UInt64(b[12]) >> 4)
        return (sr > 0 ? sr : 44_100, minBlock > 0 ? minBlock : 4096)
    }

    public static func patchTotalSamples(_ streamInfo: Data, totalSamples: UInt64) -> Data {
        guard streamInfo.count >= 18, totalSamples > 0 else { return streamInfo }
        var bytes = [UInt8](streamInfo)
        // STREAMINFO bits: byte 13 low 4 bits + bytes 14..17 = 36-bit totalSamples.
        let clamped = totalSamples & 0x0F_FFFF_FFFF
        bytes[13] = (bytes[13] & 0xF0) | UInt8((clamped >> 32) & 0x0F)
        bytes[14] = UInt8((clamped >> 24) & 0xFF)
        bytes[15] = UInt8((clamped >> 16) & 0xFF)
        bytes[16] = UInt8((clamped >> 8) & 0xFF)
        bytes[17] = UInt8(clamped & 0xFF)
        return Data(bytes)
    }

    public static func encodeSeekTablePayload(_ points: [FlacSeekPoint]) -> Data {
        var payload = Data(capacity: points.count * 18)
        for p in points {
            var s = p.sampleNumber.bigEndian
            var o = p.streamOffset.bigEndian
            var f = p.frameSamples.bigEndian
            withUnsafeBytes(of: &s) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: &o) { payload.append(contentsOf: $0) }
            withUnsafeBytes(of: &f) { payload.append(contentsOf: $0) }
        }
        return payload
    }

    public static func buildFlacHeader(streamInfo: Data, seekPoints: [FlacSeekPoint] = []) -> Data {
        var header = Data([0x66, 0x4c, 0x61, 0x43]) // "fLaC"
        let hasSeek = !seekPoints.isEmpty
        header.append(hasSeek ? 0x00 : 0x80) // STREAMINFO(0), last flag only if no SEEKTABLE follows
        header.append(UInt8((streamInfo.count >> 16) & 0xFF))
        header.append(UInt8((streamInfo.count >> 8) & 0xFF))
        header.append(UInt8(streamInfo.count & 0xFF))
        header.append(streamInfo)
        if hasSeek {
            let seekPayload = encodeSeekTablePayload(seekPoints)
            header.append(0x83) // last-metadata-block flag | SEEKTABLE(3)
            header.append(UInt8((seekPayload.count >> 16) & 0xFF))
            header.append(UInt8((seekPayload.count >> 8) & 0xFF))
            header.append(UInt8(seekPayload.count & 0xFF))
            header.append(seekPayload)
        }
        return header
    }

    /// Downloads and remuxes a DASH-FLAC manifest into a native `.flac` file on disk for instant AVPlayer playback.
    public static func remuxToFile(
        manifestRaw: String,
        headers: [String: String],
        destinationURL: URL,
        session: URLSession = .shared
    ) async throws -> URL {
        try await remuxProgressive(
            manifestRaw: manifestRaw,
            headers: headers,
            initialSegmentCount: 0,
            previewURL: nil,
            destinationURL: destinationURL,
            session: session,
            onInitialReady: nil
        )
    }

    /// Progressive DASH-FLAC remux: downloads only the first `initialSegmentCount` segments (~12–16s) to produce a
    /// fast-start playable `.flac` preview via `onInitialReady`, then continues fetching remaining segments in the
    /// background into `destinationURL` for seamless handoff to the complete track.
    public static func remuxProgressive(
        manifestRaw: String,
        headers: [String: String],
        initialSegmentCount: Int = 4,
        previewURL: URL?,
        destinationURL: URL,
        session: URLSession = .shared,
        onInitialReady: (@Sendable (URL) async -> Void)? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path),
           let attrs = try? fm.attributesOfItem(atPath: destinationURL.path),
           let sz = attrs[.size] as? Int64, sz > 32_768,
           let head = try? FileHandle(forReadingFrom: destinationURL).read(upToCount: 5),
           head.count == 5, head[4] == 0x00 { // Ensure cached FLAC already includes SEEKTABLE metadata block.
            return destinationURL
        }

        guard let xml = decodeMPD(from: manifestRaw),
              let mpd = parseMPD(xml) else {
            throw DashFlacError.invalidManifest
        }
        let initData = try await fetchBytes(urlString: mpd.initURL, headers: headers, session: session)
        guard let streamInfo = extractFlacStreamInfo(from: initData) else {
            throw DashFlacError.missingStreamInfo
        }
        let metrics = parseStreamInfoMetrics(streamInfo)
        let effectiveTimescale = mpd.timescale > 0 ? mpd.timescale : metrics.sampleRate
        let placeholderSeekPoints = (0..<mpd.segmentCount).map { _ in
            FlacSeekPoint(sampleNumber: UInt64.max, streamOffset: 0, frameSamples: 0)
        }
        let initialHeader = buildFlacHeader(streamInfo: streamInfo, seekPoints: placeholderSeekPoints)

        let partURL = destinationURL.appendingPathExtension("part")
        try? fm.removeItem(at: partURL)
        fm.createFile(atPath: partURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: partURL)
        var finished = false
        defer {
            try? fh.close()
            if !finished { try? fm.removeItem(at: partURL) }
        }

        try fh.write(contentsOf: initialHeader)

        let numbers = Array(mpd.startNumber..<(mpd.startNumber + mpd.segmentCount))
        let canFastStart = initialSegmentCount > 0 && previewURL != nil && onInitialReady != nil && numbers.count > initialSegmentCount
        var idx = 0
        var audioByteOffset: UInt64 = 0
        var cumulativeSamples: UInt64 = 0
        var seekPoints: [FlacSeekPoint] = []
        seekPoints.reserveCapacity(mpd.segmentCount)

        func appendSegment(segIndex: Int, segData: Data) throws -> Data {
            let mdat = extractMdatPayloads(from: segData)
            let durUnits = segIndex < mpd.segmentDurations.count ? mpd.segmentDurations[segIndex] : 0
            let segSamples = durUnits > 0 ? (durUnits * metrics.sampleRate) / max(effectiveTimescale, 1) : 0
            if !mdat.isEmpty {
                seekPoints.append(FlacSeekPoint(
                    sampleNumber: cumulativeSamples,
                    streamOffset: audioByteOffset,
                    frameSamples: metrics.minBlockSize
                ))
                try fh.write(contentsOf: mdat)
                audioByteOffset += UInt64(mdat.count)
            } else {
                seekPoints.append(FlacSeekPoint(sampleNumber: UInt64.max, streamOffset: 0, frameSamples: 0))
            }
            cumulativeSamples += segSamples
            return mdat
        }

        if canFastStart, let previewURL, let onInitialReady {
            let firstCount = min(initialSegmentCount, numbers.count)
            let firstBatch = Array(numbers[0..<firstCount])
            let fetched = try await fetchSegmentBatch(firstBatch, template: mpd.mediaTemplate, headers: headers, session: session)
            var previewAudio = Data()
            for (offset, (_, segData)) in fetched.enumerated() {
                let mdat = try appendSegment(segIndex: offset, segData: segData)
                if !mdat.isEmpty { previewAudio.append(mdat) }
            }
            let previewStreamInfo = patchTotalSamples(streamInfo, totalSamples: cumulativeSamples)
            var previewFile = buildFlacHeader(streamInfo: previewStreamInfo, seekPoints: seekPoints)
            previewFile.append(previewAudio)
            try? fm.removeItem(at: previewURL)
            try previewFile.write(to: previewURL, options: .atomic)
            await onInitialReady(previewURL)
            idx = firstCount
        }

        // Fetch remaining segments in parallel batches of 6 and write strictly in order.
        let batchSize = 6
        while idx < numbers.count {
            try Task.checkCancellation()
            let batch = Array(numbers[idx..<min(idx + batchSize, numbers.count)])
            let fetched = try await fetchSegmentBatch(batch, template: mpd.mediaTemplate, headers: headers, session: session)
            for (offset, (_, segData)) in fetched.enumerated() {
                _ = try appendSegment(segIndex: idx + offset, segData: segData)
            }
            idx += batchSize
        }

        // Rewrite exact STREAMINFO (with totalSamples) + exact SEEKTABLE at file offset 0 for sample-accurate AVPlayer seeking!
        while seekPoints.count < mpd.segmentCount {
            seekPoints.append(FlacSeekPoint(sampleNumber: UInt64.max, streamOffset: 0, frameSamples: 0))
        }
        let finalStreamInfo = patchTotalSamples(streamInfo, totalSamples: cumulativeSamples)
        let finalHeader = buildFlacHeader(streamInfo: finalStreamInfo, seekPoints: seekPoints)
        if finalHeader.count == initialHeader.count {
            try fh.seek(toOffset: 0)
            try fh.write(contentsOf: finalHeader)
        }

        try fh.close()
        try? fm.removeItem(at: destinationURL)
        try fm.moveItem(at: partURL, to: destinationURL)
        finished = true
        if let previewURL { try? fm.removeItem(at: previewURL) }
        return destinationURL
    }

    private static func fetchSegmentBatch(
        _ batch: [Int],
        template: String,
        headers: [String: String],
        session: URLSession
    ) async throws -> [(Int, Data)] {
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for num in batch {
                let segURL = template.replacingOccurrences(of: "$Number$", with: String(num))
                group.addTask {
                    let d = try await fetchBytes(urlString: segURL, headers: headers, session: session)
                    return (num, d)
                }
            }
            var results: [(Int, Data)] = []
            for try await item in group { results.append(item) }
            return results.sorted { $0.0 < $1.0 }
        }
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
