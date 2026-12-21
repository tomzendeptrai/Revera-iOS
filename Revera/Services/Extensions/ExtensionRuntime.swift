// SPDX-License-Identifier: GPL-3.0-only
// Native iOS JavaScriptCore runtime compatible with Revera / Myspoti API v1 extensions (including lossless audio-source, DASH-FLAC, blowfish transform, and sources.race).

import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto
import Network

public struct ExtensionLogEntry: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let extensionId: String
    public let message: String
}

/// Runs a single Revera extension inside a sandboxed JavaScriptCore JSContext on a background worker queue.
public final class ExtensionWorker: @unchecked Sendable {
    public let manifest: ExtensionManifest
    private let scriptSource: String
    private let storageFileURL: URL
    private let settingsProvider: @Sendable (String) -> Any?
    private let logger: @Sendable (String) -> Void
    private let queue: DispatchQueue
    private var context: JSContext?
    private var hooks: [String: JSValue] = [:]
    private var listeners: [String: [JSValue]] = [:]
    private var storageCache: [String: Any] = [:]
    private let storageLock = NSLock()
    private let httpSession: URLSession

    public init(
        manifest: ExtensionManifest,
        scriptSource: String,
        storageFileURL: URL,
        settingsProvider: @escaping @Sendable (String) -> Any?,
        logger: @escaping @Sendable (String) -> Void
    ) {
        self.manifest = manifest
        self.scriptSource = scriptSource
        self.storageFileURL = storageFileURL
        self.settingsProvider = settingsProvider
        self.logger = logger
        self.queue = DispatchQueue(label: "app.revera.ext.\(manifest.id)")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 18
        self.httpSession = URLSession(configuration: cfg, delegate: NoRedirectDelegate.shared, delegateQueue: nil)

        if let data = try? Data(contentsOf: storageFileURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            self.storageCache = obj
        }
    }

    public func boot() throws {
        try queue.sync {
            try self.setupContextLocked()
        }
    }

    public func callAudioSource(track: Track, ahead: Bool = false) async -> (AudioStreamDescriptor?, String?) {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: (nil, "stopped")); return }
                let result = self.invokeAudioHookLocked(hookName: "audio-source", track: track, ahead: ahead, laneSource: nil)
                cont.resume(returning: result)
            }
        }
    }

    public func callLyrics(track: Track) async -> Lyrics? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: nil); return }
                if self.context == nil { try? self.setupContextLocked() }
                guard let fn = self.hooks["lyrics"] else { cont.resume(returning: nil); return }
                let arg = self.trackObject(track)
                guard let val = fn.call(withArguments: [arg]), !val.isNull, !val.isUndefined,
                      let dict = val.toDictionary() as? [String: Any] else {
                    cont.resume(returning: nil)
                    return
                }
                let lyrics = Self.parseExtensionLyrics(dict, defaultProvider: self.manifest.name)
                cont.resume(returning: lyrics)
            }
        }
    }

    public func notifySettingChanged(key: String, pressed: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.context == nil { try? self.setupContextLocked() }
            let payload: [String: Any] = pressed ? ["key": key, "pressed": true] : ["key": key]
            for fn in self.listeners["setting"] ?? [] {
                _ = fn.call(withArguments: [payload])
            }
        }
    }

    // MARK: - Context Setup

    private func setupContextLocked() throws {
        guard let ctx = JSContext() else {
            throw NSError(domain: "ReveraExt", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create JSContext"])
        }
        ctx.exceptionHandler = { [weak self] _, ex in
            if let msg = ex?.toString() {
                self?.logger("JS error: \(msg)")
            }
        }

        injectHostAPI(into: ctx, laneMode: false)
        _ = ctx.evaluateScript(scriptSource, withSourceURL: URL(string: "revera://\(manifest.id)/\(manifest.resolvedMain)"))
        if let ex = ctx.exception {
            throw NSError(domain: "ReveraExt", code: 2, userInfo: [NSLocalizedDescriptionKey: ex.toString() ?? "Script load error"])
        }
        self.context = ctx
    }

    private func injectHostAPI(into ctx: JSContext, laneMode: Bool) {
        // Expose native bridges on __reveraHost, then assemble the exact `myspoti` global API in JS.
        let provideBlock: @convention(block) (String, JSValue) -> Void = { [weak self] name, fn in
            guard let self else { return }
            if laneMode {
                ctx.setObject(fn, forKeyedSubscript: "__laneHook_\(name)" as NSString)
            } else {
                self.hooks[name] = fn
            }
        }
        let onBlock: @convention(block) (String, JSValue) -> Void = { [weak self] name, fn in
            guard let self, !laneMode else { return }
            self.listeners[name, default: []].append(fn)
        }
        let logBlock: @convention(block) (String) -> Void = { [weak self] msg in
            self?.logger(String(msg.prefix(2000)))
        }
        let settingsGetBlock: @convention(block) (String) -> Any = { [weak self] key in
            guard let self else { return NSNull() }
            return self.settingsProvider(key) ?? NSNull()
        }
        let storageGetBlock: @convention(block) (String) -> String? = { [weak self] key in
            guard let self else { return nil }
            self.storageLock.lock()
            let val = self.storageCache[key]
            self.storageLock.unlock()
            guard let val else { return nil }
            if let data = try? JSONSerialization.data(withJSONObject: ["v": val]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return nil
        }
        let storageSetBlock: @convention(block) (String, String) -> Void = { [weak self] key, jsonWrapped in
            guard let self,
                  let data = jsonWrapped.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let val = obj["v"] else { return }
            self.storageLock.lock()
            self.storageCache[key] = val
            self.persistStorageLocked()
            self.storageLock.unlock()
        }
        let storageRemoveBlock: @convention(block) (String) -> Void = { [weak self] key in
            guard let self else { return }
            self.storageLock.lock()
            self.storageCache.removeValue(forKey: key)
            self.persistStorageLocked()
            self.storageLock.unlock()
        }
        let httpRequestBlock: @convention(block) (NSDictionary) -> NSDictionary = { [weak self] reqDict in
            guard let self else { return ["error": "worker gone"] }
            return self.performSyncHTTP(reqDict as? [String: Any] ?? [:]) as NSDictionary
        }
        let httpAllBlock: @convention(block) (NSArray) -> NSArray = { [weak self] arr in
            guard let self else { return [] }
            let reqs = (arr as? [[String: Any]]) ?? []
            if reqs.count > 4 { return [["error": "http.all: at most 4 requests at once"]] }
            var results = Array<[String: Any]>(repeating: [:], count: reqs.count)
            let group = DispatchGroup()
            let resLock = NSLock()
            for (i, r) in reqs.enumerated() {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let ans = self.performSyncHTTP(r)
                    resLock.lock()
                    results[i] = ans
                    resLock.unlock()
                    group.leave()
                }
            }
            group.wait()
            return results as NSArray
        }
        let raceBlock: @convention(block) (String, NSDictionary, NSArray) -> Any = { [weak self] hookName, queryDict, lanesArr in
            guard let self, !laneMode else { return NSNull() }
            let lanes = (lanesArr as? [String] ?? []).prefix(4)
            let baseQuery = (queryDict as? [String: Any]) ?? [:]
            return self.runSourcesRace(hookName: hookName, baseQuery: baseQuery, lanes: Array(lanes)) ?? NSNull()
        }
        let base64EncodeBlock: @convention(block) (String) -> String = { s in
            Data(s.utf8).base64EncodedString()
        }
        let base64DecodeBlock: @convention(block) (String) -> String = { s in
            let cleaned = s.components(separatedBy: .whitespacesAndNewlines).joined()
            guard let d = Data(base64Encoded: cleaned), let str = String(data: d, encoding: .utf8) else { return "" }
            return str
        }
        let hashBlock: @convention(block) (String, String) -> String = { algo, text in
            let data = Data(text.utf8)
            switch algo {
            case "md5": return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            case "sha1": return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
            default: return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
        }
        let hmacBlock: @convention(block) (String, String) -> String = { key, text in
            let symKey = SymmetricKey(data: Data(key.utf8))
            let mac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: symKey)
            return mac.map { String(format: "%02x", $0) }.joined()
        }
        let sleepBlock: @convention(block) (Int) -> Void = { ms in
            let clamped = max(0, min(ms, 2000))
            Thread.sleep(forTimeInterval: Double(clamped) / 1000.0)
        }
        let localeBlock: @convention(block) () -> String = {
            Locale.preferredLanguages.first ?? "en"
        }

        let hostVal = JSValue(newObjectIn: ctx)!
        hostVal.setObject(unsafeBitCast(provideBlock, to: AnyObject.self), forKeyedSubscript: "provide" as NSString)
        hostVal.setObject(unsafeBitCast(onBlock, to: AnyObject.self), forKeyedSubscript: "on" as NSString)
        hostVal.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "log" as NSString)
        hostVal.setObject(unsafeBitCast(settingsGetBlock, to: AnyObject.self), forKeyedSubscript: "settingsGet" as NSString)
        hostVal.setObject(unsafeBitCast(storageGetBlock, to: AnyObject.self), forKeyedSubscript: "storageGet" as NSString)
        hostVal.setObject(unsafeBitCast(storageSetBlock, to: AnyObject.self), forKeyedSubscript: "storageSet" as NSString)
        hostVal.setObject(unsafeBitCast(storageRemoveBlock, to: AnyObject.self), forKeyedSubscript: "storageRemove" as NSString)
        hostVal.setObject(unsafeBitCast(httpRequestBlock, to: AnyObject.self), forKeyedSubscript: "httpRequest" as NSString)
        hostVal.setObject(unsafeBitCast(httpAllBlock, to: AnyObject.self), forKeyedSubscript: "httpAll" as NSString)
        hostVal.setObject(unsafeBitCast(raceBlock, to: AnyObject.self), forKeyedSubscript: "race" as NSString)
        hostVal.setObject(unsafeBitCast(base64EncodeBlock, to: AnyObject.self), forKeyedSubscript: "b64Enc" as NSString)
        hostVal.setObject(unsafeBitCast(base64DecodeBlock, to: AnyObject.self), forKeyedSubscript: "b64Dec" as NSString)
        hostVal.setObject(unsafeBitCast(hashBlock, to: AnyObject.self), forKeyedSubscript: "hash" as NSString)
        hostVal.setObject(unsafeBitCast(hmacBlock, to: AnyObject.self), forKeyedSubscript: "hmacSha256" as NSString)
        hostVal.setObject(unsafeBitCast(sleepBlock, to: AnyObject.self), forKeyedSubscript: "sleep" as NSString)
        hostVal.setObject(unsafeBitCast(localeBlock, to: AnyObject.self), forKeyedSubscript: "locale" as NSString)
        ctx.setObject(hostVal, forKeyedSubscript: "__reveraHost" as NSString)
        _ = ctx.evaluateScript(Self.jsPrelude)
    }

    private func runSourcesRace(hookName: String, baseQuery: [String: Any], lanes: [String]) -> Any? {
        guard !lanes.isEmpty else { return nil }
        let winnerLock = NSLock()
        var winner: Any? = nil
        let done = DispatchSemaphore(value: 0)
        var remaining = lanes.count

        for lane in lanes {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                var laneResult: Any? = nil
                if let laneCtx = JSContext() {
                    self.injectHostAPI(into: laneCtx, laneMode: true)
                    _ = laneCtx.evaluateScript(self.scriptSource)
                    if let fn = laneCtx.objectForKeyedSubscript("__laneHook_\(hookName)"), !fn.isUndefined {
                        var q = baseQuery
                        q["source"] = lane
                        if let val = fn.call(withArguments: [q]), !val.isNull, !val.isUndefined {
                            if let dict = val.toDictionary() as? [String: Any],
                               (dict["url"] != nil || dict["manifest"] != nil || dict["files"] != nil) {
                                laneResult = dict
                            } else if let arr = val.toArray(), !arr.isEmpty {
                                laneResult = arr
                            }
                        }
                    }
                }
                winnerLock.lock()
                if winner == nil && laneResult != nil {
                    winner = laneResult
                    done.signal()
                }
                remaining -= 1
                if remaining == 0 { done.signal() }
                winnerLock.unlock()
            }
        }
        _ = done.wait(timeout: .now() + 18.0)
        winnerLock.lock()
        let out = winner
        winnerLock.unlock()
        return out
    }

    // MARK: - Audio Source Invocation

    private func invokeAudioHookLocked(hookName: String, track: Track, ahead: Bool, laneSource: String?) -> (AudioStreamDescriptor?, String?) {
        if context == nil {
            do { try setupContextLocked() }
            catch { return (nil, "boot error: \(error.localizedDescription)") }
        }
        guard let fn = hooks[hookName] else { return (nil, "no-hook") }
        var q = trackObject(track)
        q["ahead"] = ahead
        if let laneSource { q["source"] = laneSource }

        let val = fn.call(withArguments: [q])
        if let ex = context?.exception {
            let msg = ex.toString() ?? "JS exception"
            context?.exception = nil
            logger("audio-source error: \(msg)")
            return (nil, "error: \(msg)")
        }
        guard let val, !val.isNull, !val.isUndefined,
              let dict = val.toDictionary() as? [String: Any] else {
            return (nil, "not-found")
        }
        if let outcome = dict["outcome"] as? String {
            let detail = dict["detail"] as? String
            return (nil, detail != nil ? "\(outcome): \(detail!)" : outcome)
        }

        let headers = (dict["headers"] as? [String: Any])?.compactMapValues { "\($0)" } ?? [:]
        let mimeType = dict["mimeType"] as? String
        let codec = dict["codec"] as? String
        let bitDepth = (dict["bitDepth"] as? NSNumber)?.intValue
        let sampleRate = (dict["sampleRate"] as? NSNumber)?.intValue
        let sourceText = dict["source"] as? String
        let expiresInMs = (dict["expiresInMs"] as? NSNumber)?.doubleValue
        let expiresAt: Date? = {
            if let ms = expiresInMs {
                if ms <= 0 { return Date() }
                return Date().addingTimeInterval(min(ms, 600_000) / 1000.0)
            }
            return Date().addingTimeInterval(600)
        }()

        var transform: FileTransformSpec? = nil
        if let tf = dict["transform"] as? [String: Any],
           let algo = tf["algorithm"] as? String,
           let keyHex = tf["keyHex"] as? String,
           let ivHex = tf["ivHex"] as? String {
            transform = FileTransformSpec(
                algorithm: algo,
                keyHex: keyHex,
                ivHex: ivHex,
                segmentBytes: (tf["segmentBytes"] as? NSNumber)?.intValue ?? 2048,
                every: (tf["every"] as? NSNumber)?.intValue ?? 3,
                offset: (tf["offset"] as? NSNumber)?.intValue ?? 0
            )
            if (try? PatternedBlowfish.validate(transform!)) == nil {
                return (nil, "invalid-transform")
            }
        }

        if let manifestB64 = dict["manifest"] as? String, !manifestB64.isEmpty {
            let desc = AudioStreamDescriptor(
                url: nil,
                dashManifestBase64: manifestB64,
                headers: headers,
                mimeType: mimeType ?? "audio/flac",
                codec: codec ?? "flac",
                bitDepth: bitDepth,
                sampleRate: sampleRate,
                sourceText: sourceText,
                providerId: manifest.id,
                providerName: manifest.name,
                expiresAt: expiresAt,
                transform: nil
            )
            return (desc, "found")
        }

        guard let urlStr = dict["url"] as? String,
              let url = URL(string: urlStr),
              Self.isPublicHTTPURL(url) else {
            return (nil, "not-found")
        }

        let desc = AudioStreamDescriptor(
            url: url,
            dashManifestBase64: nil,
            headers: headers,
            mimeType: mimeType,
            codec: codec,
            bitDepth: bitDepth,
            sampleRate: sampleRate,
            sourceText: sourceText,
            providerId: manifest.id,
            providerName: manifest.name,
            expiresAt: expiresAt,
            transform: transform
        )
        return (desc, "found")
    }

    // MARK: - Sync HTTP Bridge

    private func performSyncHTTP(_ reqDict: [String: Any]) -> [String: Any] {
        guard let urlStr = reqDict["url"] as? String,
              let url = URL(string: urlStr),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return ["error": "http: invalid URL"]
        }
        guard !Self.isPrivateHost(host) else {
            return ["error": "http: refused local address \(host)"]
        }
        guard Self.isHostAllowed(host, scheme: scheme, allowedPatterns: manifest.allowedHosts) else {
            return ["error": "http: host \(host) not in manifest network hosts"]
        }

        let method = ((reqDict["method"] as? String) ?? "GET").uppercased()
        var req = URLRequest(url: url)
        req.httpMethod = method
        let timeoutMs = (reqDict["timeout"] as? NSNumber)?.doubleValue ?? 15_000
        req.timeoutInterval = max(1.0, min(timeoutMs / 1000.0, 20.0))
        req.setValue("Myspoti-Extension/1 (\(manifest.id))", forHTTPHeaderField: "User-Agent")

        let dropped = Set(["host", "content-length", "connection", "cookie", "transfer-encoding"])
        if let hdrs = reqDict["headers"] as? [String: Any] {
            for (k, v) in hdrs where !dropped.contains(k.lowercased()) {
                req.setValue("\(v)", forHTTPHeaderField: k)
            }
        }
        if let bodyStr = reqDict["body"] as? String {
            req.httpBody = Data(bodyStr.utf8)
        }

        let sem = DispatchSemaphore(value: 0)
        var result: [String: Any] = ["error": "http: timeout"]
        let task = httpSession.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err {
                result = ["error": "http: \(err.localizedDescription)"]
                return
            }
            guard let http = resp as? HTTPURLResponse else {
                result = ["error": "http: non-HTTP response"]
                return
            }
            if let d = data, d.count > 5 * 1024 * 1024 {
                result = ["error": "http: response exceeds 5 MB"]
                return
            }
            var lowerHeaders: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                lowerHeaders["\(k)".lowercased()] = "\(v)"
            }
            let bodyText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            result = [
                "status": http.statusCode,
                "headers": lowerHeaders,
                "body": bodyText,
                "ok": (200...299).contains(http.statusCode)
            ]
        }
        task.resume()
        _ = sem.wait(timeout: .now() + req.timeoutInterval + 1.0)
        return result
    }

    public static func isHostAllowed(_ host: String, scheme: String, allowedPatterns: [String]) -> Bool {
        for raw in allowedPatterns {
            let p = raw.lowercased()
            if p == "*" { return scheme == "https" }
            if p.hasPrefix("*.") {
                let domain = String(p.dropFirst(2))
                if (host == domain || host.hasSuffix("." + domain)) && scheme == "https" { return true }
            } else if host == p {
                return true
            }
        }
        return false
    }

    public static func isPublicHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let host = url.host?.lowercased(), !isPrivateHost(host) else { return false }
        return true
    }

    public static func isPrivateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h.contains(":") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            let (a, b) = (parts[0], parts[1])
            if a == 0 || a == 10 || a == 127 { return true }
            if a == 169 && b == 254 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 192 && b == 168 { return true }
        }
        return false
    }

    private func trackObject(_ track: Track) -> [String: Any] {
        var obj: [String: Any] = [
            "id": track.spotifyId,
            "uri": track.uri,
            "kind": "track",
            "title": track.name,
            "artist": track.primaryArtist,
            "artists": track.artists.map(\.name),
            "album": track.album?.name ?? "",
            "durationMs": track.durationMs
        ]
        if let isrc = track.isrc { obj["isrc"] = isrc }
        if let cover = track.coverURL?.absoluteString { obj["cover"] = cover }
        return obj
    }

    private func persistStorageLocked() {
        guard let data = try? JSONSerialization.data(withJSONObject: storageCache), data.count <= 512 * 1024 else { return }
        try? data.write(to: storageFileURL, options: .atomic)
    }

    private static func parseExtensionLyrics(_ dict: [String: Any], defaultProvider: String) -> Lyrics? {
        let provider = (dict["provider"] as? String)?.prefix(40).description ?? defaultProvider
        if let rawLines = dict["lines"] as? [[String: Any]], !rawLines.isEmpty {
            var lines: [LyricLine] = []
            for (idx, item) in rawLines.prefix(3000).enumerated() {
                guard let text = item["text"] as? String else { continue }
                let timeMs = (item["time"] as? NSNumber)?.int64Value ?? Int64(item["time"] as? String ?? "0") ?? 0
                let words = (item["words"] as? [[String: Any]])?.compactMap { w -> LyricWord? in
                    guard let wt = w["text"] as? String else { return nil }
                    let s = (w["time"] as? NSNumber)?.int64Value ?? timeMs
                    let e = (w["end"] as? NSNumber)?.int64Value ?? s
                    return LyricWord(startMs: s, endMs: e, text: wt)
                }
                lines.append(LyricLine(
                    timeMs: timeMs,
                    text: text,
                    words: (words?.isEmpty == false) ? words : nil,
                    translation: item["translation"] as? String,
                    romanization: item["romanization"] as? String,
                    voice: (item["voice"] as? NSNumber)?.intValue,
                    background: item["background"] as? String,
                    index: idx
                ))
            }
            guard !lines.isEmpty else { return nil }
            let hasTimedLine: Bool = lines.contains(where: { $0.timeMs > 0 })
            let synced: Bool = (dict["synced"] as? Bool) ?? hasTimedLine
            return Lyrics(lines: lines, synced: synced, language: nil, provider: provider, colors: nil, translationLanguage: dict["translationLanguage"] as? String)
        }
        if let plain = dict["plain"] as? String {
            let lines = plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.enumerated().map { LyricLine(timeMs: 0, text: $1, index: $0) }
            guard !lines.isEmpty else { return nil }
            return Lyrics(lines: lines, synced: false, language: nil, provider: provider, colors: nil, translationLanguage: nil)
        }
        return nil
    }

    private static let jsPrelude = """
    (function() {
      function wrapResp(r) {
        if (r && r.error) throw new Error(r.error);
        return {
          status: r.status,
          headers: r.headers || {},
          body: r.body || '',
          ok: !!r.ok,
          json: function() { return JSON.parse(this.body); }
        };
      }
      globalThis.myspoti = {
        features: [
          'audio.manifest', 'audio.ahead', 'audio.quality', 'audio.source',
          'audio.expires', 'audio.transform', 'download.transform',
          'sources.race', 'http.all', 'results', 'status', 'settings.section', 'util.sleep'
        ],
        get locale() { return __reveraHost.locale(); },
        provide: function(name, fn) { __reveraHost.provide(String(name), fn); },
        on: function(name, fn) { __reveraHost.on(String(name), fn); },
        log: function() {
          var parts = Array.prototype.slice.call(arguments).map(function(a) {
            return (typeof a === 'object' && a !== null) ? JSON.stringify(a) : String(a);
          });
          __reveraHost.log(parts.join(' '));
        },
        notify: function(text) { __reveraHost.log('[notify] ' + String(text)); },
        query: function(obj) {
          if (!obj || typeof obj !== 'object') return '';
          return Object.keys(obj).filter(function(k) { return obj[k] !== null && obj[k] !== undefined; })
            .map(function(k) { return encodeURIComponent(k) + '=' + encodeURIComponent(String(obj[k])); }).join('&');
        },
        settings: {
          get: function(key) {
            var v = __reveraHost.settingsGet(String(key));
            return v === null ? undefined : v;
          }
        },
        storage: {
          get: function(key) {
            var raw = __reveraHost.storageGet(String(key));
            if (!raw) return undefined;
            return JSON.parse(raw).v;
          },
          set: function(key, val) {
            __reveraHost.storageSet(String(key), JSON.stringify({ v: val }));
          },
          remove: function(key) { __reveraHost.storageRemove(String(key)); }
        },
        http: {
          request: function(opts) {
            var req = Object.assign({}, opts || {});
            if (req.body !== undefined && req.body !== null && typeof req.body !== 'string') {
              req.body = JSON.stringify(req.body);
              req.headers = Object.assign({ 'Content-Type': 'application/json' }, req.headers || {});
            }
            return wrapResp(__reveraHost.httpRequest(req));
          },
          get: function(url, opts) {
            return globalThis.myspoti.http.request(Object.assign({}, opts || {}, { url: url, method: 'GET' }));
          },
          post: function(url, body, opts) {
            return globalThis.myspoti.http.request(Object.assign({}, opts || {}, { url: url, method: 'POST', body: body }));
          },
          all: function(list) {
            var raw = __reveraHost.httpAll(list || []);
            return raw.map(function(r) {
              if (r && r.error) return { error: r.error };
              return wrapResp(r);
            });
          }
        },
        sources: {
          race: function(hook, query, lanes) {
            var res = __reveraHost.race(String(hook), query || {}, lanes || []);
            return res === null ? null : res;
          }
        },
        util: {
          base64Encode: function(s) { return __reveraHost.b64Enc(String(s)); },
          base64Decode: function(s) { return __reveraHost.b64Dec(String(s)); },
          md5: function(s) { return __reveraHost.hash('md5', String(s)); },
          sha1: function(s) { return __reveraHost.hash('sha1', String(s)); },
          sha256: function(s) { return __reveraHost.hash('sha256', String(s)); },
          hmacSha256: function(k, s) { return __reveraHost.hmacSha256(String(k), String(s)); },
          sleep: function(ms) { __reveraHost.sleep(Number(ms) || 0); }
        }
      };
      globalThis.console = {
        log: globalThis.myspoti.log,
        info: globalThis.myspoti.log,
        warn: globalThis.myspoti.log,
        error: globalThis.myspoti.log
      };
    })();
    """
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirectDelegate()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - Extension Manager (Store, Installation, Ordering, Settings, Worker Lifecycle)

@MainActor
public final class ExtensionManager: ObservableObject {
    @Published public private(set) var installed: [InstalledExtension] = []
    @Published public private(set) var repoURLs: [String] = []
    @Published public private(set) var storeRepos: [String: StoreRepositoryIndex] = [:]
    @Published public private(set) var logs: [ExtensionLogEntry] = []
    @Published public var isBusy: Bool = false
    @Published public var lastMessage: String?

    private var workers: [String: ExtensionWorker] = [:]
    private let monitor = NWPathMonitor()
    private var isCellular: Bool = false

    private let baseDir: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Revera/Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.isExpensive
            Task { @MainActor in self?.isCellular = cellular }
        }
        monitor.start(queue: DispatchQueue(label: "app.revera.netmon"))
        loadState()
        bootEnabledWorkers()
    }

    public var audioSourceExtensions: [InstalledExtension] {
        installed.filter { $0.enabled && $0.manifest.hasAudioSource }
    }

    public var lyricsExtensions: [InstalledExtension] {
        installed.filter { $0.enabled && $0.manifest.hasLyrics }
    }

    public func worker(for id: String) -> ExtensionWorker? {
        workers[id]
    }

    // MARK: - Store Repositories

    public func addRepository(urlString: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "https" else {
            throw NSError(domain: "ReveraStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Repository URL must be https://"])
        }
        isBusy = true
        defer { isBusy = false }
        let (data, _) = try await URLSession.shared.data(from: url)
        let idx = try JSONDecoder().decode(StoreRepositoryIndex.self, from: data)
        if !repoURLs.contains(trimmed) {
            repoURLs.append(trimmed)
            UserDefaults.standard.set(repoURLs, forKey: "revera.ext.repos")
        }
        storeRepos[trimmed] = idx
    }

    public func refreshRepositories() async {
        isBusy = true
        defer { isBusy = false }
        for urlStr in repoURLs {
            guard let url = URL(string: urlStr),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let idx = try? JSONDecoder().decode(StoreRepositoryIndex.self, from: data) else { continue }
            storeRepos[urlStr] = idx
        }
    }

    public func removeRepository(_ urlStr: String) {
        repoURLs.removeAll { $0 == urlStr }
        storeRepos.removeValue(forKey: urlStr)
        UserDefaults.standard.set(repoURLs, forKey: "revera.ext.repos")
    }

    // MARK: - Package Installation (.zip URL or local Data)

    public func installFromURL(_ zipURLString: String, expectedSha256: String? = nil, repoURL: String? = nil) async throws {
        guard let url = URL(string: zipURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw NSError(domain: "ReveraExt", code: 10, userInfo: [NSLocalizedDescriptionKey: "Invalid package URL"])
        }
        isBusy = true
        defer { isBusy = false }
        let (data, _) = try await URLSession.shared.data(from: url)
        try installZipData(data, expectedSha256: expectedSha256, repoURL: repoURL)
    }

    public func installZipData(_ zipData: Data, expectedSha256: String? = nil, repoURL: String? = nil) throws {
        let actualSha = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined()
        if let expected = expectedSha256?.lowercased(), !expected.isEmpty, expected != actualSha {
            throw NSError(domain: "ReveraExt", code: 11, userInfo: [NSLocalizedDescriptionKey: "SHA-256 checksum mismatch"])
        }
        let files = try ZipExtractor.extractFiles(from: zipData)
        guard let manifestData = files["manifest.json"] else {
            throw NSError(domain: "ReveraExt", code: 12, userInfo: [NSLocalizedDescriptionKey: "Package missing manifest.json"])
        }
        let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: manifestData)
        guard let scriptData = files[manifest.resolvedMain],
              let scriptSource = String(data: scriptData, encoding: .utf8) else {
            throw NSError(domain: "ReveraExt", code: 13, userInfo: [NSLocalizedDescriptionKey: "Package missing \(manifest.resolvedMain)"])
        }

        let extDir = baseDir.appendingPathComponent(manifest.id, isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try manifestData.write(to: extDir.appendingPathComponent("manifest.json"), options: .atomic)
        try scriptData.write(to: extDir.appendingPathComponent(manifest.resolvedMain), options: .atomic)
        let iconName = manifest.icon ?? "icon.png"
        if let iconData = files[iconName] {
            try iconData.write(to: extDir.appendingPathComponent("icon.png"), options: .atomic)
        }

        let record = InstalledExtension(
            manifest: manifest,
            enabled: true,
            sourceRepoURL: repoURL,
            sha256: actualSha,
            installedAt: Date(),
            lastError: nil
        )
        if let existingIdx = installed.firstIndex(where: { $0.id == manifest.id }) {
            installed[existingIdx] = record
        } else {
            // Newly installed extension goes first in order, matching Revera's GUIDE.md.
            installed.insert(record, at: 0)
        }
        persistInstalled()
        bootWorker(for: record, scriptSource: scriptSource)
        lastMessage = "Installed \(manifest.name) v\(manifest.version)"
    }

    public func toggleEnabled(_ id: String) {
        guard let idx = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[idx].enabled.toggle()
        persistInstalled()
        if installed[idx].enabled {
            bootWorkerFromDisk(installed[idx])
        } else {
            workers.removeValue(forKey: id)
        }
    }

    public func moveExtension(from source: IndexSet, to destination: Int) {
        let moving = source.sorted().map { installed[$0] }
        var remaining = installed.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let removedBefore = source.filter { $0 < destination }.count
        let target = max(0, min(destination - removedBefore, remaining.count))
        remaining.insert(contentsOf: moving, at: target)
        installed = remaining
        persistInstalled()
    }

    public func uninstall(_ id: String) {
        workers.removeValue(forKey: id)
        installed.removeAll { $0.id == id }
        persistInstalled()
        let extDir = baseDir.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.removeItem(at: extDir)
    }

    // MARK: - Per-Extension Settings

    public func settingValue(extId: String, spec: ExtensionSettingSpec, cellularOverride: Bool? = nil) -> Any? {
        let cellular = cellularOverride ?? isCellular
        let baseKey = "revera.ext.set.\(extId).\(spec.key)"
        if spec.perNetwork == true && cellular, let cellVal = UserDefaults.standard.object(forKey: baseKey + ".cellular") {
            return cellVal
        }
        if let val = UserDefaults.standard.object(forKey: baseKey) {
            return val
        }
        return spec.defaultValue?.asAny
    }

    public func setSettingValue(extId: String, key: String, value: Any, cellular: Bool = false) {
        let storageKey = "revera.ext.set.\(extId).\(key)" + (cellular ? ".cellular" : "")
        UserDefaults.standard.set(value, forKey: storageKey)
        objectWillChange.send()
        workers[extId]?.notifySettingChanged(key: key, pressed: false)
    }

    public func triggerSettingButton(extId: String, key: String) {
        workers[extId]?.notifySettingChanged(key: key, pressed: true)
    }

    // MARK: - Persistence & Boot

    private func loadState() {
        repoURLs = UserDefaults.standard.stringArray(forKey: "revera.ext.repos") ?? []
        let stateFile = baseDir.appendingPathComponent("installed.json")
        if let data = try? Data(contentsOf: stateFile),
           let list = try? JSONDecoder().decode([InstalledExtension].self, from: data) {
            installed = list
        }
    }

    private func persistInstalled() {
        let stateFile = baseDir.appendingPathComponent("installed.json")
        if let data = try? JSONEncoder().encode(installed) {
            try? data.write(to: stateFile, options: .atomic)
        }
    }

    private func bootEnabledWorkers() {
        for ext in installed where ext.enabled {
            bootWorkerFromDisk(ext)
        }
    }

    private func bootWorkerFromDisk(_ ext: InstalledExtension) {
        let scriptURL = baseDir.appendingPathComponent(ext.id).appendingPathComponent(ext.manifest.resolvedMain)
        guard let source = try? String(contentsOf: scriptURL, encoding: .utf8) else { return }
        bootWorker(for: ext, scriptSource: source)
    }

    private func bootWorker(for ext: InstalledExtension, scriptSource: String) {
        let storageURL = baseDir.appendingPathComponent(ext.id).appendingPathComponent("storage.json")
        let extId = ext.id
        let settingsSpecs = ext.manifest.settings ?? []

        let worker = ExtensionWorker(
            manifest: ext.manifest,
            scriptSource: scriptSource,
            storageFileURL: storageURL,
            settingsProvider: { key in
                guard let spec = settingsSpecs.first(where: { $0.key == key }) else {
                    return UserDefaults.standard.object(forKey: "revera.ext.set.\(extId).\(key)")
                }
                let baseKey = "revera.ext.set.\(extId).\(key)"
                if let val = UserDefaults.standard.object(forKey: baseKey) { return val }
                return spec.defaultValue?.asAny
            },
            logger: { [weak self] msg in
                Task { @MainActor in
                    guard let self else { return }
                    self.logs.insert(ExtensionLogEntry(timestamp: Date(), extensionId: extId, message: msg), at: 0)
                    if self.logs.count > 200 { self.logs.removeLast() }
                }
            }
        )
        do {
            try worker.boot()
            workers[ext.id] = worker
        } catch {
            if let idx = installed.firstIndex(where: { $0.id == ext.id }) {
                installed[idx].lastError = error.localizedDescription
            }
        }
    }
}
