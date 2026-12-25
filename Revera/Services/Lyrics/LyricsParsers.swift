// SPDX-License-Identifier: GPL-3.0-only
// Exact Swift port of Revera's LyricsApi.kt parsers (TTML, YRC, KRC, LRC, LyricsPlus, alignTo, matching).

import Foundation
import Compression

public enum LyricsParsers {
    private static let krcKey: [UInt8] = [64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105]

    // MARK: - Clock Parsing ("01:02.345", "62.345s", "1:02:03.4" -> ms)

    public static func parseClockMs(_ raw: String?) -> Int64 {
        guard let raw else { return -1 }
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return -1 }
        if s.hasSuffix("s") { s.removeLast() }
        let parts = s.split(separator: ":")
        var acc = 0.0
        for p in parts {
            guard let v = Double(p) else { return -1 }
            acc = acc * 60.0 + v
        }
        return Int64(acc * 1000.0)
    }

    // MARK: - Matching & Title Normalization

    public static func cleanTitle(_ title: String) -> String {
        var s = title.components(separatedBy: " - ").first ?? title
        if let re1 = try? NSRegularExpression(pattern: #"\s*[(\[][^)\]]*(feat\.?|ft\.?|with )[^)\]]*[)\]]"#, options: .caseInsensitive) {
            s = re1.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        }
        if let re2 = try? NSRegularExpression(pattern: #"\s*[(\[][^)\]]*(remaster|remastered|live|version|edit|mono|stereo|deluxe|bonus)[^)\]]*[)\]]"#, options: .caseInsensitive) {
            s = re2.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func matchKey(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    public static func sameArtist(_ a: String, _ b: String) -> Bool {
        let ka = matchKey(a)
        let kb = matchKey(b)
        guard !ka.isEmpty, !kb.isEmpty else { return false }
        return ka == kb || ka.contains(kb) || kb.contains(ka)
    }

    public static func sameSong(
        candTitle: String, candArtist: String, candDurationMs: Int64,
        title: String, artist: String, durationMs: Int64
    ) -> Bool {
        guard !matchKey(artist).isEmpty else { return false }
        let artistParts = candArtist.components(separatedBy: CharacterSet(charactersIn: ",&、/")) + [candArtist]
        guard artistParts.contains(where: { sameArtist($0, artist) }) else { return false }
        let t = matchKey(title)
        let ct = matchKey(cleanTitle(candTitle))
        guard !t.isEmpty, (ct == t || ct.hasPrefix(t) || t.hasPrefix(ct)) else { return false }
        return durationMs <= 0 || candDurationMs <= 0 || abs(candDurationMs - durationMs) <= 4_000
    }

    public static func isPlausibleMatch(
        candTitle: String, candArtist: String, candDurationSec: Int,
        title: String, artist: String, durationSec: Int
    ) -> Bool {
        guard sameArtist(candArtist, artist) else { return false }
        let a = matchKey(cleanTitle(candTitle))
        let b = matchKey(title)
        guard !a.isEmpty, a == b else { return false }
        return durationSec <= 0 || candDurationSec <= 0 || abs(candDurationSec - durationSec) <= 3
    }

    // MARK: - LRC Parser

    public static func parseLrc(_ lrc: String) -> [LyricLine] {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]"#) else { return [] }
        var raw: [(Int64, String)] = []
        for row in lrc.components(separatedBy: .newlines) {
            let ns = row as NSString
            let matches = re.matches(in: row, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let textStart = last.range.location + last.range.length
            let textRaw = ns.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            let text = textRaw.isEmpty ? "♪" : textRaw
            for m in matches {
                let minVal = Int64(ns.substring(with: m.range(at: 1))) ?? 0
                let secVal = Int64(ns.substring(with: m.range(at: 2))) ?? 0
                var ms: Int64 = 0
                if m.range(at: 3).location != NSNotFound {
                    let frac = ns.substring(with: m.range(at: 3))
                    switch frac.count {
                    case 1: ms = (Int64(frac) ?? 0) * 100
                    case 2: ms = (Int64(frac) ?? 0) * 10
                    default: ms = Int64(frac.prefix(3)) ?? 0
                    }
                }
                raw.append((minVal * 60_000 + secVal * 1_000 + ms, text))
            }
        }
        let sorted = raw.sorted { $0.0 < $1.0 }
        var out: [LyricLine] = []
        for (i, entry) in sorted.enumerated() {
            if entry.1 == "♪" && i > 0 && sorted[i - 1].1 == "♪" { continue }
            out.append(LyricLine(timeMs: entry.0, text: entry.1, index: out.count))
        }
        return out
    }

    // MARK: - NetEase YRC Parser (`[start,len](wordStart,wordLen,0)word`)

    public static func parseYrc(_ yrc: String) -> [LyricLine] {
        guard let lineRe = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#),
              let wordRe = try? NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)([^(]*)"#) else { return [] }
        var out: [LyricLine] = []
        for row in yrc.components(separatedBy: .newlines) {
            let ns = row as NSString
            guard let head = lineRe.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)) else { continue }
            let lineStart = Int64(ns.substring(with: head.range(at: 1))) ?? 0
            let bodyStart = head.range.location + head.range.length
            let wordMatches = wordRe.matches(in: row, range: NSRange(location: bodyStart, length: ns.length - bodyStart))
            var words: [LyricWord] = []
            for wm in wordMatches {
                let s = Int64(ns.substring(with: wm.range(at: 1))) ?? lineStart
                let d = Int64(ns.substring(with: wm.range(at: 2))) ?? 0
                let wText = ns.substring(with: wm.range(at: 3))
                if !wText.isEmpty { words.append(LyricWord(startMs: s, endMs: s + d, text: wText)) }
            }
            let text = words.map(\.text).joined().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.contains(" : ") { continue }
            out.append(LyricLine(timeMs: lineStart, text: text, words: words, index: out.count))
        }
        return out
    }

    // MARK: - Kugou KRC Decoder & Parser

    public static func decodeKrcBase64(_ base64: String) -> String? {
        let cleaned = base64.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let raw = Data(base64Encoded: cleaned), raw.count > 4 else { return nil }
        var xored = Data(count: raw.count - 4)
        for i in 0..<(raw.count - 4) {
            xored[i] = raw[i + 4] ^ krcKey[i % krcKey.count]
        }
        guard let inflated = inflateZlib(xored) else { return nil }
        return String(data: inflated, encoding: .utf8)
    }

    private static func inflateZlib(_ zlibData: Data) -> Data? {
        guard zlibData.count > 6 else { return nil }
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
        return nil
    }

    public static func parseKrc(_ krc: String) -> [LyricLine] {
        guard let lineRe = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#),
              let wordRe = try? NSRegularExpression(pattern: #"<(\d+),(\d+),\d+>([^<]*)"#) else { return [] }
        var out: [LyricLine] = []
        for rawRow in krc.components(separatedBy: .newlines) {
            let row = rawRow.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = row as NSString
            guard let m = lineRe.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)) else { continue }
            let start = Int64(ns.substring(with: m.range(at: 1))) ?? 0
            let body = ns.substring(with: m.range(at: 3))
            let bodyNS = body as NSString
            var words: [LyricWord] = []
            for wm in wordRe.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                let s = start + (Int64(bodyNS.substring(with: wm.range(at: 1))) ?? 0)
                let d = Int64(bodyNS.substring(with: wm.range(at: 2))) ?? 0
                let wText = bodyNS.substring(with: wm.range(at: 3))
                words.append(LyricWord(startMs: s, endMs: s + d, text: wText))
            }
            let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.contains("：") { continue }
            out.append(LyricLine(timeMs: start, text: text, words: words.isEmpty ? nil : words, index: out.count))
        }
        return out
    }

    // MARK: - TTML Parser (Apple Music / AMLL / BetterLyrics / lrc.red)

    public static func parseTtml(_ xml: String, provider: String? = nil) -> Lyrics? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let delegate = TtmlXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.lines.isEmpty else { return nil }
        return Lyrics(
            lines: delegate.lines,
            synced: true,
            language: nil,
            provider: provider,
            colors: nil,
            translationLanguage: delegate.lines.contains(where: { $0.translation != nil }) ? delegate.translationLanguage : nil
        )
    }

    // MARK: - LyricsPlus JSON Parser

    public static func parseLyricsPlus(_ root: [String: Any]) -> Lyrics? {
        let meta = root["metadata"] as? [String: Any]
        guard let arr = root["lyrics"] as? [[String: Any]] else { return nil }
        var lines: [LyricLine] = []
        var transLang: String? = nil

        for l in arr {
            let syls = (l["syllabus"] as? [[String: Any]]) ?? []
            func makeWord(_ w: [String: Any]) -> LyricWord {
                let t = (w["time"] as? NSNumber)?.int64Value ?? 0
                let d = (w["duration"] as? NSNumber)?.int64Value ?? 0
                return LyricWord(startMs: t, endMs: t + d, text: (w["text"] as? String) ?? "")
            }
            var fg = syls.filter { !isTruthy($0["isBackground"]) }.map(makeWord)
            var bg = syls.filter { isTruthy($0["isBackground"]) }.map(makeWord)
            if fg.isEmpty && !bg.isEmpty { fg = bg; bg = [] }

            let text = (fg.isEmpty ? ((l["text"] as? String) ?? "") : fg.map(\.text).joined())
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }

            let trObj = l["translation"]
            let trText = extractText(trObj).flatMap { matchKey($0) != matchKey(text) ? $0 : nil }
            if trText != nil && transLang == nil {
                transLang = (trObj as? [String: Any])?["lang"] as? String
            }
            let roman = extractText(l["transliteration"]).flatMap { matchKey($0) != matchKey(text) ? $0 : nil }
            let singer = (l["element"] as? [String: Any])?["singer"] as? String
            let bgText = bg.isEmpty ? nil : bg.map(\.text).joined()
                .trimmingCharacters(in: CharacterSet(charactersIn: "() \t\n"))
            let lineTime = (l["time"] as? NSNumber)?.int64Value ?? fg.first?.startMs ?? 0

            lines.append(LyricLine(
                timeMs: lineTime,
                text: text,
                words: fg.isEmpty ? nil : fg,
                translation: trText,
                romanization: roman,
                voice: voiceOf(singer),
                background: (bgText?.isEmpty == false) ? bgText : nil,
                backgroundWords: bg.isEmpty ? nil : bg,
                index: lines.count
            ))
        }
        guard !lines.isEmpty else { return nil }
        let src = (meta?["source"] as? String) ?? ""
        let provider = src.localizedCaseInsensitiveContains("apple") ? "Apple Music · LyricsPlus" : "LyricsPlus"
        return Lyrics(
            lines: lines,
            synced: true,
            language: meta?["language"] as? String,
            provider: provider,
            colors: nil,
            translationLanguage: lines.contains(where: { $0.translation != nil }) ? transLang : nil
        )
    }

    // MARK: - Align Word-Synced Lyrics to Spotify Timing (exact port of LyricsApi.alignTo)

    public static func alignToSpotify(words: Lyrics, spotify: Lyrics?) -> Lyrics? {
        guard let spotify, spotify.synced else { return words }
        func uniqueKeys(_ lines: [LyricLine]) -> Set<String> {
            var counts: [String: Int] = [:]
            for l in lines {
                let k = matchKey(l.text)
                if k.count >= 6 { counts[k, default: 0] += 1 }
            }
            return Set(counts.filter { $0.value == 1 }.keys)
        }
        let theirs = spotify.lines.filter { $0.timeMs > 0 && matchKey($0.text).count >= 6 }
        let shared = uniqueKeys(theirs).intersection(uniqueKeys(words.lines))
        var theirAt: [String: LyricLine] = [:]
        for l in theirs { theirAt[matchKey(l.text)] = l }

        var gaps: [Int64] = []
        for l in words.lines {
            let k = matchKey(l.text)
            if shared.contains(k), let spLine = theirAt[k] {
                gaps.append(spLine.timeMs - l.timeMs)
            }
        }
        if gaps.count < 3 {
            return gaps.isEmpty ? words : nil
        }
        let sorted = gaps.sorted()
        let shift = sorted[sorted.count / 2]
        let agreeing = gaps.filter { abs($0 - shift) <= 1_500 }.count
        if agreeing < max(3, Int(Double(gaps.count) * 0.6)) || abs(shift) > 20_000 {
            return nil
        }
        if abs(shift) < 60 { return words }
        let shiftedLines = words.lines.enumerated().map { idx, l in
            LyricLine(
                timeMs: max(0, l.timeMs + shift),
                text: l.text,
                words: l.words?.map { w in
                    LyricWord(
                        startMs: max(0, w.startMs + shift),
                        endMs: w.endMs > 0 ? max(0, w.endMs + shift) : 0,
                        text: w.text
                    )
                },
                translation: l.translation,
                romanization: l.romanization,
                voice: l.voice,
                background: l.background,
                backgroundWords: l.backgroundWords?.map { w in
                    LyricWord(
                        startMs: max(0, w.startMs + shift),
                        endMs: w.endMs > 0 ? max(0, w.endMs + shift) : 0,
                        text: w.text
                    )
                },
                index: idx
            )
        }
        return Lyrics(
            lines: shiftedLines,
            synced: words.synced,
            language: words.language,
            provider: words.provider,
            colors: spotify.colors ?? words.colors,
            translationLanguage: words.translationLanguage
        )
    }

    public static func voiceOf(_ agent: String?) -> Int? {
        guard var s = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("v") { s.removeFirst() }
        guard let n = Int(s), n >= 0 else { return nil }
        return n >= 1000 ? 0 : n
    }

    private static func isTruthy(_ val: Any?) -> Bool {
        if let b = val as? Bool { return b }
        if let s = val as? String { return s.lowercased() == "true" }
        if let n = val as? NSNumber { return n.boolValue }
        return false
    }

    private static func extractText(_ v: Any?) -> String? {
        let raw: String?
        if let s = v as? String { raw = s }
        else if let d = v as? [String: Any] { raw = d["text"] as? String }
        else { raw = nil }
        let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }
}

// MARK: - XMLParser Delegate for TTML

private final class TtmlXMLDelegate: NSObject, XMLParserDelegate {
    var lines: [LyricLine] = []
    var translationLanguage: String?

    private var inBody = false
    private var inP = false
    private var lineStart: Int64 = -1
    private var lineVoice: Int?
    private var lineWords: [LyricWord] = []
    private var linePlain = ""
    private var inSpan = false
    private var wordStart: Int64 = -1
    private var wordEnd: Int64 = 0
    private var wordBuf = ""

    private var role: String?
    private var roleDepth = 0
    private var bgWords: [LyricWord] = []
    private var bgPlain = ""
    private var bgStart: Int64 = -1
    private var bgEnd: Int64 = 0
    private var bgBuf = ""
    private var trBuf = ""
    private var roBuf = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "body" { inBody = true; return }
        guard inBody else { return }

        if role != nil {
            roleDepth += 1
            if role == "x-bg" && elementName == "span" && roleDepth == 2 {
                bgStart = LyricsParsers.parseClockMs(attributeDict["begin"])
                bgEnd = LyricsParsers.parseClockMs(attributeDict["end"])
                bgBuf = ""
            }
            return
        }

        if let r = attributeDict["ttm:role"], r.hasPrefix("x-") {
            role = r
            roleDepth = 1
            if r == "x-translation" && translationLanguage == nil {
                translationLanguage = attributeDict["xml:lang"]
            }
            return
        }

        if elementName == "p" {
            inP = true
            lineStart = LyricsParsers.parseClockMs(attributeDict["begin"])
            lineVoice = LyricsParsers.voiceOf(attributeDict["ttm:agent"])
            lineWords = []
            linePlain = ""
            bgWords = []
            bgPlain = ""
            trBuf = ""
            roBuf = ""
        } else if elementName == "span" && inP {
            inSpan = true
            wordStart = LyricsParsers.parseClockMs(attributeDict["begin"])
            wordEnd = LyricsParsers.parseClockMs(attributeDict["end"])
            wordBuf = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inBody && inP else { return }
        switch role {
        case nil:
            if inSpan && wordStart >= 0 {
                wordBuf += string
            } else if !lineWords.isEmpty {
                let last = lineWords[lineWords.count - 1]
                lineWords[lineWords.count - 1] = LyricWord(startMs: last.startMs, endMs: last.endMs, text: last.text + string)
            }
            linePlain += string
        case "x-bg":
            bgPlain += string
            if bgStart >= 0 { bgBuf += string }
            else if !bgWords.isEmpty {
                let last = bgWords[bgWords.count - 1]
                bgWords[bgWords.count - 1] = LyricWord(startMs: last.startMs, endMs: last.endMs, text: last.text + string)
            }
        case "x-translation":
            trBuf += string
        case "x-roman":
            roBuf += string
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard inBody else { return }
        if role != nil {
            if role == "x-bg" && roleDepth == 2 && elementName == "span" && bgStart >= 0 {
                bgWords.append(LyricWord(startMs: bgStart, endMs: bgEnd, text: bgBuf))
                bgStart = -1
            }
            roleDepth -= 1
            if roleDepth == 0 { role = nil }
            return
        }
        if elementName == "span" && inSpan {
            if wordStart >= 0 {
                lineWords.append(LyricWord(startMs: wordStart, endMs: wordEnd, text: wordBuf))
            }
            inSpan = false
            wordStart = -1
        } else if elementName == "p" && inP {
            var text = linePlain.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            var fg: [LyricWord]? = lineWords.isEmpty ? nil : lineWords
            var bg: [LyricWord]? = bgWords.isEmpty ? nil : bgWords
            var bgText: String? = bgPlain.trimmingCharacters(in: CharacterSet(charactersIn: "() \t\n"))
            if bgText?.isEmpty == true { bgText = nil }
            if text.isEmpty, let bt = bgText {
                text = bt; fg = bg; bg = nil; bgText = nil
            }
            if !text.isEmpty && lineStart >= 0 {
                let tr = trBuf.trimmingCharacters(in: .whitespacesAndNewlines)
                let ro = roBuf.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(LyricLine(
                    timeMs: lineStart,
                    text: text,
                    words: fg,
                    translation: tr.isEmpty ? nil : tr,
                    romanization: ro.isEmpty ? nil : ro,
                    voice: lineVoice,
                    background: bgText,
                    backgroundWords: bg,
                    index: lines.count
                ))
            }
            inP = false
        }
    }
}
