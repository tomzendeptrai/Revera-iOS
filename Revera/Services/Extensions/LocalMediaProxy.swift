// SPDX-License-Identifier: GPL-3.0-only
// Loopback HTTP proxy for AVPlayer: forwards custom headers and decrypts blowfish-cbc-pattern on demand with Range seeking.

import Foundation
import Network

public final class LocalMediaProxy: @unchecked Sendable {
    public static let shared = LocalMediaProxy()

    private struct StreamEntry {
        let upstreamURL: URL
        let headers: [String: String]
        let mimeType: String?
        let transform: FileTransformSpec?
    }

    private let queue = DispatchQueue(label: "app.revera.mediaproxy", attributes: .concurrent)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var entries: [String: StreamEntry] = [:]
    private let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    private init() {}

    public func ensureStarted() -> UInt16 {
        lock.lock()
        if port != 0 && listener != nil {
            let p = port
            lock.unlock()
            return p
        }
        lock.unlock()

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let newListener = try? NWListener(using: params) else { return 0 }

        let ready = DispatchSemaphore(value: 0)
        newListener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                if let assigned = newListener.port?.rawValue {
                    self?.lock.lock()
                    self?.port = assigned
                    self?.lock.unlock()
                }
                ready.signal()
            } else if case .failed = state {
                ready.signal()
            }
        }
        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        newListener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2.0)

        lock.lock()
        self.listener = newListener
        let assigned = self.port
        lock.unlock()
        return assigned
    }

    /// Registers an upstream stream and returns a localhost URL with an appropriate file extension for AVPlayer.
    public func register(
        upstreamURL: URL,
        headers: [String: String],
        mimeType: String?,
        codec: String?,
        transform: FileTransformSpec?
    ) -> URL? {
        let listenPort = ensureStarted()
        guard listenPort != 0 else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let ext = Self.fileExtension(codec: codec, mimeType: mimeType, url: upstreamURL)
        lock.lock()
        // Keep map bounded to recent 32 streams.
        if entries.count > 32 { entries.removeAll() }
        entries[token] = StreamEntry(upstreamURL: upstreamURL, headers: headers, mimeType: mimeType, transform: transform)
        lock.unlock()
        return URL(string: "http://127.0.0.1:\(listenPort)/stream/\(token).\(ext)")
    }

    private static func fileExtension(codec: String?, mimeType: String?, url: URL) -> String {
        let c = (codec ?? "").lowercased()
        let m = (mimeType ?? "").lowercased()
        if c.contains("flac") || m.contains("flac") || url.pathExtension.lowercased() == "flac" { return "flac" }
        if c.contains("mp3") || m.contains("mpeg") || url.pathExtension.lowercased() == "mp3" { return "mp3" }
        if c.contains("wav") || m.contains("wav") { return "wav" }
        return "m4a"
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let reqText = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            self.processRequest(reqText, on: conn)
        }
    }

    private func processRequest(_ raw: String, on conn: NWConnection) {
        let lines = raw.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { conn.cancel(); return }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { conn.cancel(); return }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        guard path.hasPrefix("/stream/") else {
            sendSimple(conn, status: "404 Not Found", body: Data())
            return
        }
        let filename = String(path.dropFirst("/stream/".count))
        let token = filename.split(separator: ".").first.map(String.init) ?? filename

        lock.lock()
        let entry = entries[token]
        lock.unlock()
        guard let entry else {
            sendSimple(conn, status: "404 Not Found", body: Data())
            return
        }

        var rangeHeader: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            }
        }

        Task.detached { [weak self] in
            guard let self else { conn.cancel(); return }
            await self.proxyFetch(method: method, rangeHeader: rangeHeader, entry: entry, conn: conn)
        }
    }

    private func proxyFetch(method: String, rangeHeader: String?, entry: StreamEntry, conn: NWConnection) async {
        var req = URLRequest(url: entry.upstreamURL)
        req.httpMethod = method == "HEAD" ? "HEAD" : "GET"
        for (k, v) in entry.headers {
            let low = k.lowercased()
            if ["host", "content-length", "connection", "cookie", "transfer-encoding"].contains(low) { continue }
            req.setValue(v, forHTTPHeaderField: k)
        }

        // Parse incoming Range: bytes=start-end
        var reqStart: Int64 = 0
        var reqEnd: Int64? = nil
        var hasRange = false
        if let rh = rangeHeader, rh.lowercased().hasPrefix("bytes=") {
            let spec = String(rh.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2 {
                reqStart = Int64(bounds[0]) ?? 0
                reqEnd = bounds[1].isEmpty ? nil : Int64(bounds[1])
                hasRange = true
            }
        }

        // Align upstream range to Blowfish segment boundaries when transform is active.
        var alignedStart: Int64 = reqStart
        var prefixDrop: Int = 0
        if let tf = entry.transform, method != "HEAD" {
            let seg = Int64(tf.segmentBytes)
            alignedStart = (reqStart / seg) * seg
            prefixDrop = Int(reqStart - alignedStart)
            if let end = reqEnd {
                // Round end up to end of segment so Blowfish receives complete segments.
                let alignedEnd = ((end / seg) + 1) * seg - 1
                req.setValue("bytes=\(alignedStart)-\(alignedEnd)", forHTTPHeaderField: "Range")
            } else if hasRange {
                req.setValue("bytes=\(alignedStart)-", forHTTPHeaderField: "Range")
            }
        } else if let rh = rangeHeader {
            req.setValue(rh, forHTTPHeaderField: "Range")
        }

        do {
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                sendSimple(conn, status: "502 Bad Gateway", body: Data())
                return
            }
            let contentType = entry.mimeType ?? http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"

            if method == "HEAD" {
                let len = http.value(forHTTPHeaderField: "Content-Length")
                var hdr = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
                if let len { hdr += "Content-Length: \(len)\r\n" }
                hdr += "\r\n"
                sendRaw(conn, data: Data(hdr.utf8))
                return
            }

            var payload = data
            if let tf = entry.transform {
                let decrypted = try PatternedBlowfish.decryptAligned(data, spec: tf, alignedStreamOffset: alignedStart)
                let sliceStart = min(prefixDrop, decrypted.count)
                let sliceEnd: Int
                if let end = reqEnd {
                    let wanted = Int(end - reqStart + 1)
                    sliceEnd = min(sliceStart + wanted, decrypted.count)
                } else {
                    sliceEnd = decrypted.count
                }
                payload = decrypted.subdata(in: sliceStart..<sliceEnd)
            }

            let totalSize = Self.parseTotalLength(http) ?? Int64(payload.count)
            let isPartial = hasRange && (http.statusCode == 206 || entry.transform != nil)
            let statusLine = isPartial ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 \(http.statusCode) OK"
            var hdr = "\(statusLine)\r\nContent-Type: \(contentType)\r\nAccept-Ranges: bytes\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n"
            if isPartial && payload.count > 0 {
                let actualEnd = reqStart + Int64(payload.count) - 1
                hdr += "Content-Range: bytes \(reqStart)-\(actualEnd)/\(max(totalSize, actualEnd + 1))\r\n"
            }
            hdr += "\r\n"
            var full = Data(hdr.utf8)
            full.append(payload)
            sendRaw(conn, data: full)
        } catch {
            sendSimple(conn, status: "502 Bad Gateway", body: Data())
        }
    }

    private static func parseTotalLength(_ http: HTTPURLResponse) -> Int64? {
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/") {
            let tail = String(cr[cr.index(after: slash)...])
            if let total = Int64(tail) { return total }
        }
        if let cl = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(cl) {
            return n
        }
        return nil
    }

    private func sendSimple(_ conn: NWConnection, status: String, body: Data) {
        let hdr = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var d = Data(hdr.utf8)
        d.append(body)
        sendRaw(conn, data: d)
    }

    private func sendRaw(_ conn: NWConnection, data: Data) {
        conn.send(content: data, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}
