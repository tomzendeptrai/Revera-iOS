// SPDX-License-Identifier: GPL-3.0-only
// Exact Swift port of Revera's LyricsApi.kt multi-source resolver:
// Spotify Color-Lyrics, AMLL TTML DB, BetterLyrics, LyricsPlus, lrc.red, Kugou, NetEase, LRCLIB, Genius, and Lyrics Extensions.

import Foundation

public struct LyricsSourceInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let wordSyncedCapable: Bool
}

public actor LyricsService {
    private static let userAgent = "Revera (https://github.com/caruno-git/Revera)"
    private static let amllBase = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main"
    private static let lyricsPlusBases = ["https://lyricsplus.binimum.org", "https://lyricsplus.prjktla.my.id"]
    private static let lyricsPlusOrder = "apple,lyricsplus,musixmatch-word,qq,deezer,musixmatch"

    private let spotify: SpotifyClient
    private let session: URLSession
    private var memoryCache: [String: Lyrics] = [:]

    public init(spotify: SpotifyClient, session: URLSession = .shared) {
        self.spotify = spotify
        self.session = session
    }

    public func clearCache() {
        memoryCache.removeAll()
        let dir = lyricsCacheDir()
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func lyricsCacheDir() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ReveraLyricsCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func offlineLyricsDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Downloads/.lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func safeKey(for track: Track) -> String {
        let raw = track.spotifyId.isEmpty ? track.uri : track.spotifyId
        return raw.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
    }

    private func loadCachedLyrics(for track: Track) -> Lyrics? {
        if let mem = memoryCache[track.uri] { return mem }
        let key = safeKey(for: track)
        for dir in [offlineLyricsDir(), lyricsCacheDir()] {
            let file = dir.appendingPathComponent("\(key).json")
            if let data = try? Data(contentsOf: file),
               let decoded = try? JSONDecoder().decode(Lyrics.self, from: data),
               !decoded.isEmpty {
                memoryCache[track.uri] = decoded
                return decoded
            }
        }
        return nil
    }

    private func storeCachedLyrics(_ lyrics: Lyrics, for track: Track, permanent: Bool = false) {
        memoryCache[track.uri] = lyrics
        let key = safeKey(for: track)
        let dir = permanent ? offlineLyricsDir() : lyricsCacheDir()
        let file = dir.appendingPathComponent("\(key).json")
        if let data = try? JSONEncoder().encode(lyrics) {
            try? data.write(to: file, options: .atomic)
        }
    }

    public func saveLyricsForOffline(
        track: Track,
        wordSyncFirst: Bool,
        extraSources: Bool,
        geniusEnabled: Bool
    ) async {
        if let best = await fetchBest(
            for: track,
            wordSyncFirst: wordSyncFirst,
            extraSources: extraSources,
            geniusEnabled: geniusEnabled
        ) {
            storeCachedLyrics(best, for: track, permanent: true)
        }
    }

    public func deleteOfflineLyrics(forTrackId trackId: String) {
        let key = trackId.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
        try? FileManager.default.removeItem(at: offlineLyricsDir().appendingPathComponent("\(key).json"))
    }

    public func availableSources(for track: Track, geniusEnabled: Bool) async -> [LyricsSourceInfo] {
        var list: [LyricsSourceInfo] = []
        if !track.spotifyId.isEmpty {
            list.append(LyricsSourceInfo(id: "spotify", name: "Spotify", wordSyncedCapable: true))
            list.append(LyricsSourceInfo(id: "amll", name: "AMLL TTML DB", wordSyncedCapable: true))
        }
        list.append(LyricsSourceInfo(id: "betterlyrics", name: "BetterLyrics", wordSyncedCapable: true))
        list.append(LyricsSourceInfo(id: "lyricsplus", name: "LyricsPlus", wordSyncedCapable: true))
        list.append(LyricsSourceInfo(id: "lrcred", name: "lrc.red", wordSyncedCapable: true))
        list.append(LyricsSourceInfo(id: "kugou", name: "Kugou", wordSyncedCapable: true))
        list.append(LyricsSourceInfo(id: "lrclib", name: "LRCLIB", wordSyncedCapable: false))
        list.append(LyricsSourceInfo(id: "netease", name: "NetEase Cloud Music", wordSyncedCapable: true))
        if geniusEnabled {
            list.append(LyricsSourceInfo(id: "genius", name: "Genius", wordSyncedCapable: false))
        }
        return list
    }

    /// Automatic best-lyrics lookup matching Revera's wordFirst -> lineFallbacks pipeline.
    public func fetchBest(
        for track: Track,
        wordSyncFirst: Bool,
        extraSources: Bool,
        geniusEnabled: Bool
    ) async -> Lyrics? {
        if let cached = loadCachedLyrics(for: track) { return cached }

        let asked = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = LyricsParsers.cleanTitle(track.name)
        let artist = track.primaryArtist
        let durationMs = track.durationMs

        if wordSyncFirst {
            async let spTask = spotify.spotifyColorLyrics(trackId: track.spotifyId)
            async let amllTask = fromAmll(id: track.spotifyId, folder: "spotify-lyrics")
            async let betterTask = fromBetterLyrics(asked: asked, artist: artist, durationMs: durationMs)
            async let plusTask = fromLyricsPlus(asked: asked, title: clean, artist: artist, durationMs: durationMs)
            async let redTask = fromLrcRed(asked: asked, title: clean, artist: artist, durationMs: durationMs)
            async let kugouTask = fromKugou(title: clean, artist: artist, durationMs: durationMs)
            async let neWordsTask = fromNetEaseWords(title: clean, artist: artist, durationMs: durationMs)

            let sp = await spTask
            if let sp, sp.wordSynced {
                storeCachedLyrics(sp, for: track)
                return sp
            }

            let wordCandidates: [Lyrics?] = await [amllTask, betterTask, plusTask, redTask, neWordsTask, kugouTask]
            if let bestWord = wordCandidates.compactMap({ $0 }).first(where: { $0.wordSynced }) {
                let aligned = LyricsParsers.alignToSpotify(words: bestWord, spotify: sp) ?? sp ?? bestWord
                storeCachedLyrics(aligned, for: track)
                return aligned
            }
            if let sp {
                storeCachedLyrics(sp, for: track)
                return sp
            }
        } else {
            if let sp = await spotify.spotifyColorLyrics(trackId: track.spotifyId) {
                storeCachedLyrics(sp, for: track)
                return sp
            }
        }

        if let fallback = await lineFallbacks(track: track, extraSources: extraSources, geniusEnabled: geniusEnabled) {
            storeCachedLyrics(fallback, for: track)
            return fallback
        }
        return nil
    }

    public func fetchFrom(sourceId: String, track: Track) async -> Lyrics? {
        let asked = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = LyricsParsers.cleanTitle(track.name)
        let artist = track.primaryArtist
        let durationMs = track.durationMs
        let durationSec = Int(durationMs / 1000)

        let found: Lyrics?
        switch sourceId {
        case "spotify": found = await spotify.spotifyColorLyrics(trackId: track.spotifyId)
        case "amll": found = await fromAmll(id: track.spotifyId, folder: "spotify-lyrics")
        case "betterlyrics": found = await fromBetterLyrics(asked: asked, artist: artist, durationMs: durationMs)
        case "lyricsplus": found = await fromLyricsPlus(asked: asked, title: clean, artist: artist, durationMs: durationMs)
        case "lrcred": found = await fromLrcRed(asked: asked, title: clean, artist: artist, durationMs: durationMs)
        case "kugou": found = await fromKugou(title: clean, artist: artist, durationMs: durationMs)
        case "lrclib": found = await fromLrcLib(title: clean, artist: artist, album: track.album?.name ?? "", durationSec: durationSec)
        case "netease":
            if let w = await fromNetEaseWords(title: clean, artist: artist, durationMs: durationMs) { found = w }
            else { found = await fromNetEaseLine(title: clean, artist: artist, durationSec: durationSec) }
        case "genius": found = await fromGenius(title: clean, artist: artist)
        default: found = nil
        }
        if let found { memoryCache[track.uri] = found }
        return found
    }

    // MARK: - Line Fallbacks

    private func lineFallbacks(track: Track, extraSources: Bool, geniusEnabled: Bool) async -> Lyrics? {
        let clean = LyricsParsers.cleanTitle(track.name)
        let artist = track.primaryArtist
        let durationSec = Int(track.durationMs / 1000)

        async let lrcTask = fromLrcLib(title: clean, artist: artist, album: track.album?.name ?? "", durationSec: durationSec)
        async let neTask: Lyrics? = extraSources ? fromNetEaseLine(title: clean, artist: artist, durationSec: durationSec) : nil
        async let genTask: Lyrics? = (extraSources && geniusEnabled) ? fromGenius(title: clean, artist: artist) : nil

        let lrc = await lrcTask
        if let lrc, lrc.synced { return lrc }
        if let ne = await neTask, ne.synced { return ne }
        if let kg = await fromKugou(title: clean, artist: artist, durationMs: track.durationMs) { return kg }
        if let lrc { return lrc }
        if let ne = await neTask { return ne }
        return await genTask
    }

    // MARK: - Individual Providers (Exact Revera Endpoints)

    private func fromAmll(id: String, folder: String) async -> Lyrics? {
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        guard let ttml = await httpGet("\(Self.amllBase)/\(folder)/\(id).ttml", timeout: 5) else { return nil }
        return LyricsParsers.parseTtml(ttml, provider: "AMLL TTML DB")
    }

    private func fromBetterLyrics(asked: String, artist: String, durationMs: Int64) async -> Lyrics? {
        let dur = Int(durationMs / 1000)
        var url = "https://lyrics-api.boidu.dev/getLyrics?s=\(enc(asked))"
        if !artist.isEmpty { url += "&a=\(enc(artist))" }
        if dur > 0 { url += "&d=\(dur)" }
        guard let body = await httpGet(url, timeout: 5),
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ttml = json["ttml"] as? String, !ttml.isEmpty else { return nil }
        return LyricsParsers.parseTtml(ttml, provider: "BetterLyrics")
    }

    private func fromLyricsPlus(asked: String, title: String, artist: String, durationMs: Int64) async -> Lyrics? {
        var q = "title=\(enc(asked))&artist=\(enc(artist))&source=\(Self.lyricsPlusOrder)"
        if durationMs > 0 { q += "&duration=\(durationMs / 1000)" }
        for base in Self.lyricsPlusBases {
            guard let body = await httpGet("\(base)/v2/lyrics/get?\(q)", timeout: 5),
                  let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let meta = json["metadata"] as? [String: Any] {
                let d = max(0, LyricsParsers.parseClockMs(meta["totalDuration"] as? String))
                if !LyricsParsers.sameSong(
                    candTitle: (meta["title"] as? String) ?? "",
                    candArtist: (meta["artist"] as? String) ?? "",
                    candDurationMs: d,
                    title: title, artist: artist, durationMs: durationMs
                ) { return nil }
            }
            if let parsed = LyricsParsers.parseLyricsPlus(json) { return parsed }
        }
        return nil
    }

    private func fromLrcRed(asked: String, title: String, artist: String, durationMs: Int64) async -> Lyrics? {
        guard let body = await httpGet("https://lrc.red/search.json?q=\(enc("\(asked) \(artist)"))", timeout: 5),
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = json["hits"] as? [[String: Any]] else { return nil }
        guard let hit = hits.first(where: { h in
            let d = Int64(((h["duration"] as? NSNumber)?.doubleValue ?? 0) * 1000)
            return LyricsParsers.sameSong(
                candTitle: (h["title"] as? String) ?? "",
                candArtist: (h["artist"] as? String) ?? "",
                candDurationMs: d,
                title: title, artist: artist, durationMs: durationMs
            )
        }),
        let isrc = hit["isrc"] as? String, !isrc.isEmpty else { return nil }
        guard let ttml = await httpGet("https://lrc.red/s/\(enc(isrc)).ttml", timeout: 6) else { return nil }
        return LyricsParsers.parseTtml(ttml, provider: "Apple Music · lrc.red")
    }

    private func fromKugou(title: String, artist: String, durationMs: Int64) async -> Lyrics? {
        var url = "https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&keyword=\(enc("\(artist) - \(title)"))"
        if durationMs > 0 { url += "&duration=\(durationMs)" }
        guard let body = await httpGet(url, timeout: 5),
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cands = json["candidates"] as? [[String: Any]] else { return nil }
        guard let cand = cands.first(where: { c in
            LyricsParsers.sameSong(
                candTitle: (c["song"] as? String) ?? "",
                candArtist: (c["singer"] as? String) ?? "",
                candDurationMs: (c["duration"] as? NSNumber)?.int64Value ?? 0,
                title: title, artist: artist, durationMs: durationMs
            )
        }),
        let id = cand["id"] as? String,
        let key = cand["accesskey"] as? String else { return nil }

        guard let dlBody = await httpGet("https://lyrics.kugou.com/download?ver=1&client=pc&id=\(id)&accesskey=\(key)&fmt=krc&charset=utf8", timeout: 5),
              let dlData = dlBody.data(using: .utf8),
              let dlJson = try? JSONSerialization.jsonObject(with: dlData) as? [String: Any],
              let content = dlJson["content"] as? String,
              let krc = LyricsParsers.decodeKrcBase64(content) else { return nil }

        let lines = LyricsParsers.parseKrc(krc)
        guard lines.count >= 3 else { return nil }
        return Lyrics(lines: lines, synced: true, language: nil, provider: "Kugou", colors: nil, translationLanguage: nil)
    }

    private func fromNetEaseWords(title: String, artist: String, durationMs: Int64) async -> Lyrics? {
        guard let body = await httpGet("https://music.163.com/api/search/get?s=\(enc("\(title) \(artist)"))&type=1&limit=6", timeout: 6),
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = (json["result"] as? [String: Any])?["songs"] as? [[String: Any]] else { return nil }
        for song in songs {
            let sArtist = ((song["artists"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
            let dur = (song["duration"] as? NSNumber)?.int64Value ?? 0
            guard LyricsParsers.isPlausibleMatch(
                candTitle: (song["name"] as? String) ?? "",
                candArtist: sArtist,
                candDurationSec: Int(dur / 1000),
                title: title, artist: artist, durationSec: Int(durationMs / 1000)
            ) else { continue }
            guard let id = (song["id"] as? NSNumber)?.int64Value else { continue }
            if let lBody = await httpGet("https://music.163.com/api/song/lyric/v1?id=\(id)&lv=-1&yv=-1&tv=-1&rv=-1", timeout: 6),
               let lData = lBody.data(using: .utf8),
               let lJson = try? JSONSerialization.jsonObject(with: lData) as? [String: Any],
               let yrc = (lJson["yrc"] as? [String: Any])?["lyric"] as? String {
                let lines = LyricsParsers.parseYrc(yrc)
                if !lines.isEmpty {
                    return Lyrics(lines: lines, synced: true, language: nil, provider: "NetEase Cloud Music", colors: nil, translationLanguage: nil)
                }
            }
            return await fromAmll(id: String(id), folder: "ncm-lyrics")
        }
        return nil
    }

    private func fromNetEaseLine(title: String, artist: String, durationSec: Int) async -> Lyrics? {
        guard let body = await httpGet("https://music.163.com/api/search/get?s=\(enc("\(title) \(artist)"))&type=1&limit=6", timeout: 6),
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = (json["result"] as? [String: Any])?["songs"] as? [[String: Any]] else { return nil }
        for song in songs {
            let sArtist = ((song["artists"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
            let dur = Int(((song["duration"] as? NSNumber)?.int64Value ?? 0) / 1000)
            guard LyricsParsers.isPlausibleMatch(
                candTitle: (song["name"] as? String) ?? "",
                candArtist: sArtist,
                candDurationSec: dur,
                title: title, artist: artist, durationSec: durationSec
            ) else { continue }
            guard let id = (song["id"] as? NSNumber)?.int64Value,
                  let lBody = await httpGet("https://music.163.com/api/song/lyric?id=\(id)&lv=1&kv=1&tv=-1&rv=-1", timeout: 6),
                  let lData = lBody.data(using: .utf8),
                  let lJson = try? JSONSerialization.jsonObject(with: lData) as? [String: Any],
                  let lrc = (lJson["lrc"] as? [String: Any])?["lyric"] as? String else { continue }
            let lines = LyricsParsers.parseLrc(lrc).filter { !$0.text.contains(" : ") }
            if !lines.isEmpty {
                return Lyrics(lines: lines, synced: lines.contains { $0.timeMs > 0 }, language: nil, provider: "NetEase Cloud Music", colors: nil, translationLanguage: nil)
            }
        }
        return nil
    }

    private func fromLrcLib(title: String, artist: String, album: String, durationSec: Int) async -> Lyrics? {
        var exactURL = "https://lrclib.net/api/get?track_name=\(enc(title))&artist_name=\(enc(artist))"
        if !album.isEmpty { exactURL += "&album_name=\(enc(album))" }
        if durationSec > 0 { exactURL += "&duration=\(durationSec)" }
        if let body = await httpGet(exactURL, timeout: 6),
           let data = body.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           LyricsParsers.isPlausibleMatch(
               candTitle: (obj["trackName"] as? String) ?? "",
               candArtist: (obj["artistName"] as? String) ?? "",
               candDurationSec: (obj["duration"] as? NSNumber)?.intValue ?? 0,
               title: title, artist: artist, durationSec: durationSec
           ),
           let parsed = parseLrcLibObject(obj) {
            return parsed
        }
        let searchURL = "https://lrclib.net/api/search?track_name=\(enc(title))&artist_name=\(enc(artist))"
        guard let body = await httpGet(searchURL, timeout: 6),
              let data = body.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let matched = arr.filter { obj in
            LyricsParsers.isPlausibleMatch(
                candTitle: (obj["trackName"] as? String) ?? "",
                candArtist: (obj["artistName"] as? String) ?? "",
                candDurationSec: (obj["duration"] as? NSNumber)?.intValue ?? 0,
                title: title, artist: artist, durationSec: durationSec
            )
        }.sorted { a, b in
            let sa = !((a["syncedLyrics"] as? String) ?? "").isEmpty
            let sb = !((b["syncedLyrics"] as? String) ?? "").isEmpty
            if sa != sb { return sa }
            let da = abs(((a["duration"] as? NSNumber)?.intValue ?? 0) - durationSec)
            let db = abs(((b["duration"] as? NSNumber)?.intValue ?? 0) - durationSec)
            return da < db
        }
        return matched.first.flatMap(parseLrcLibObject)
    }

    private func parseLrcLibObject(_ obj: [String: Any]) -> Lyrics? {
        if let synced = obj["syncedLyrics"] as? String, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = LyricsParsers.parseLrc(synced)
            if !lines.isEmpty { return Lyrics(lines: lines, synced: true, language: nil, provider: "LRCLIB", colors: nil, translationLanguage: nil) }
        }
        if let plain = obj["plainLyrics"] as? String, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = plain.components(separatedBy: .newlines).enumerated().map { LyricLine(timeMs: 0, text: $1, index: $0) }
            return Lyrics(lines: lines, synced: false, language: nil, provider: "LRCLIB", colors: nil, translationLanguage: nil)
        }
        return nil
    }

    private func fromGenius(title: String, artist: String) async -> Lyrics? {
        guard let body = await httpGet("https://genius.com/api/search/song?per_page=8&q=\(enc("\(title) \(artist)"))", timeout: 6),
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = (json["response"] as? [String: Any])?["sections"] as? [[String: Any]],
              let hits = sections.first?["hits"] as? [[String: Any]] else { return nil }
        for h in hits {
            guard let r = h["result"] as? [String: Any],
                  let rTitle = r["title"] as? String,
                  let rUrl = r["url"] as? String else { continue }
            let primary = ((r["primary_artist"] as? [String: Any])?["name"] as? String) ?? ""
            guard LyricsParsers.sameArtist(primary, artist),
                  LyricsParsers.matchKey(LyricsParsers.cleanTitle(rTitle)) == LyricsParsers.matchKey(title) else { continue }
            guard let html = await httpGet(rUrl, timeout: 8),
                  let text = Self.extractGeniusPlainText(from: html) else { continue }
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !($0.hasPrefix("[") && $0.hasSuffix("]")) }
                .enumerated().map { LyricLine(timeMs: 0, text: $1, index: $0) }
            if !lines.isEmpty {
                return Lyrics(lines: lines, synced: false, language: nil, provider: "Genius", colors: nil, translationLanguage: nil)
            }
        }
        return nil
    }

    private static func extractGeniusPlainText(from html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"<div[^>]*data-lyrics-container="true"[^>]*>(.*?)</div>"#, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return nil }
        let ns = html as NSString
        let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        let joined = matches.map { ns.substring(with: $0.range(at: 1)) }.joined(separator: "\n")
        let withBreaks = joined.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        let stripped = withBreaks.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    // MARK: - HTTP Helper

    private func httpGet(_ urlString: String, timeout: TimeInterval) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/html;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }
}
