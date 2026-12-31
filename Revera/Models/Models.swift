// SPDX-License-Identifier: GPL-3.0-only
// Derived from Myspoti (https://github.com/kota-zo/myspoti) and Revera (https://github.com/caruno-git/Revera).

import Foundation

public struct ImageAsset: Codable, Hashable, Sendable {
    public let url: String
    public let width: Int?
    public let height: Int?

    public init(url: String, width: Int? = nil, height: Int? = nil) {
        self.url = url
        self.width = width
        self.height = height
    }
}

public struct ArtistRef: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let name: String
    public var id: String { uri }

    public init(uri: String, name: String) {
        self.uri = uri
        self.name = name
    }
}

public struct AlbumRef: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let name: String
    public let images: [ImageAsset]
    public var id: String { uri }

    public init(uri: String, name: String, images: [ImageAsset] = []) {
        self.uri = uri
        self.name = name
        self.images = images
    }

    public var coverURL: URL? {
        guard let str = images.sorted(by: { ($0.width ?? 0) > ($1.width ?? 0) }).first?.url ?? images.first?.url else {
            return nil
        }
        return URL(string: str)
    }
}

public struct Track: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let name: String
    public let durationMs: Int64
    public let artists: [ArtistRef]
    public let album: AlbumRef?
    public let explicit: Bool
    public let playable: Bool
    public let uid: String?
    public var isrc: String?

    public var id: String { spotifyId }

    public var spotifyId: String {
        uri.split(separator: ":").last.map(String.init) ?? uri
    }

    public var primaryArtist: String {
        artists.first?.name ?? ""
    }

    public var artistDisplay: String {
        artists.map(\.name).joined(separator: ", ")
    }

    public var coverURL: URL? {
        album?.coverURL
    }

    public var durationSeconds: TimeInterval {
        TimeInterval(durationMs) / 1000.0
    }

    public init(
        uri: String,
        name: String,
        durationMs: Int64,
        artists: [ArtistRef],
        album: AlbumRef? = nil,
        explicit: Bool = false,
        playable: Bool = true,
        uid: String? = nil,
        isrc: String? = nil
    ) {
        self.uri = uri
        self.name = name
        self.durationMs = durationMs
        self.artists = artists
        self.album = album
        self.explicit = explicit
        self.playable = playable
        self.uid = uid
        self.isrc = isrc
    }
}

public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let name: String
    public let description: String?
    public let owner: String?
    public let images: [ImageAsset]
    public let trackCount: Int
    public let editable: Bool

    public var id: String { uri }
    public var coverURL: URL? {
        images.sorted(by: { ($0.width ?? 0) > ($1.width ?? 0) }).first.flatMap { URL(string: $0.url) }
    }
}

public struct Album: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let name: String
    public let artists: [ArtistRef]
    public let images: [ImageAsset]
    public let type: String
    public let releaseDate: String?
    public let trackCount: Int

    public var id: String { uri }
    public var artistDisplay: String { artists.map(\.name).joined(separator: ", ") }
    public var coverURL: URL? {
        images.sorted(by: { ($0.width ?? 0) > ($1.width ?? 0) }).first.flatMap { URL(string: $0.url) }
    }
}

public struct Artist: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let name: String
    public let images: [ImageAsset]
    public let followers: Int64?
    public let monthlyListeners: Int64?
    public let verified: Bool

    public var id: String { uri }
    public var imageURL: URL? {
        images.sorted(by: { ($0.width ?? 0) > ($1.width ?? 0) }).first.flatMap { URL(string: $0.url) }
    }
}

public struct ArtistPageData: Sendable {
    public let artist: Artist
    public let headerImageURL: URL?
    public let topTracks: [Track]
    public let popularReleases: [Album]
}

public enum MediaKind: String, Codable, Hashable, Sendable {
    case track, album, playlist, artist, likedSongs, podcast, audiobook, folder, unknown

    public static func of(_ uri: String) -> MediaKind {
        if uri.contains(":collection") || uri == "spotify:liked" { return .likedSongs }
        if uri.contains(":track:") { return .track }
        if uri.contains(":album:") { return .album }
        if uri.contains(":playlist:") { return .playlist }
        if uri.contains(":artist:") { return .artist }
        if uri.contains(":show:") || uri.contains(":episode:") { return .podcast }
        if uri.contains(":folder:") { return .folder }
        return .unknown
    }
}

public struct MediaCard: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let kind: MediaKind
    public let title: String
    public let subtitle: String?
    public let images: [ImageAsset]

    public var id: String { uri }
    public var coverURL: URL? {
        images.sorted(by: { ($0.width ?? 0) > ($1.width ?? 0) }).first.flatMap { URL(string: $0.url) }
    }
}

public struct LibraryItem: Codable, Hashable, Identifiable, Sendable {
    public let uri: String
    public let kind: MediaKind
    public let name: String
    public let subtitle: String?
    public let images: [ImageAsset]
    public let pinned: Bool
    public let count: Int?

    public var id: String { uri }
    public var coverURL: URL? {
        images.sorted(by: { ($0.width ?? 0) > ($1.width ?? 0) }).first.flatMap { URL(string: $0.url) }
    }
}

public struct HomeChip: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String
}

public struct HomeShelf: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let items: [MediaCard]
    public let isShortcuts: Bool
}

public struct HomeFeed: Codable, Sendable {
    public let greeting: String
    public let chips: [HomeChip]
    public let shortcuts: [MediaCard]
    public let shelves: [HomeShelf]
}

public struct SearchResults: Sendable {
    public let tracks: [Track]
    public let playlists: [Playlist]
    public let albums: [Album]
    public let artists: [Artist]
}

public struct UserProfile: Codable, Sendable {
    public let username: String
    public let displayName: String
    public let avatarURL: String?
}

public struct CanvasMedia: Codable, Hashable, Sendable {
    public let trackUri: String
    public let videoURL: URL
    public let source: String // "Spotify Canvas" or "Apple Music"
    public let isSquare: Bool
}

// MARK: - Lyrics Models

public struct LyricWord: Codable, Hashable, Sendable {
    public let startMs: Int64
    public let endMs: Int64
    public let text: String
}

public struct LyricLine: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let timeMs: Int64
    public let text: String
    public let words: [LyricWord]?
    public let translation: String?
    public let romanization: String?
    public let voice: Int?
    public let background: String?
    public let backgroundWords: [LyricWord]?

    public init(
        timeMs: Int64,
        text: String,
        words: [LyricWord]? = nil,
        translation: String? = nil,
        romanization: String? = nil,
        voice: Int? = nil,
        background: String? = nil,
        backgroundWords: [LyricWord]? = nil,
        index: Int = 0
    ) {
        self.id = "\(index)-\(timeMs)-\(text.prefix(12))"
        self.timeMs = timeMs
        self.text = text
        self.words = words
        self.translation = translation
        self.romanization = romanization
        self.voice = voice
        self.background = background
        self.backgroundWords = backgroundWords
    }
}

public struct LyricsColors: Codable, Hashable, Sendable {
    public let background: Int
    public let text: Int
    public let highlight: Int
}

public struct Lyrics: Codable, Hashable, Sendable {
    public let lines: [LyricLine]
    public let synced: Bool
    public let language: String?
    public let provider: String?
    public let colors: LyricsColors?
    public let translationLanguage: String?

    public var wordSynced: Bool {
        synced && lines.contains { !($0.words?.isEmpty ?? true) }
    }
    public var isEmpty: Bool { lines.isEmpty }
}

// MARK: - Audio Stream Models

public struct AudioStreamDescriptor: Sendable {
    public let url: URL?
    public let dashManifestBase64: String?
    public let headers: [String: String]
    public let mimeType: String?
    public let codec: String?
    public let bitDepth: Int?
    public let sampleRate: Int?
    public let sourceText: String?
    public let providerId: String?
    public let providerName: String
    public let expiresAt: Date?

    public var isLossless: Bool {
        let c = (codec ?? "").lowercased()
        let m = (mimeType ?? "").lowercased()
        return c.contains("flac") || c.contains("alac") || m.contains("flac") || (bitDepth ?? 0) >= 16
    }

    public var isHiRes: Bool {
        (bitDepth ?? 0) > 16 || (sampleRate ?? 0) > 48_000
    }

    /// Higher score = higher audio fidelity (24-bit/192kHz FLAC > 24-bit/96kHz > 24-bit/44.1kHz > 16-bit/44.1kHz FLAC > 320kbps > HLS > adaptive AAC).
    public var qualityRankScore: Int {
        if isLossless {
            let depth = bitDepth ?? 16
            let rate = sampleRate ?? 44_100
            let directBonus = (dashManifestBase64 == nil) ? 15 : 0
            return 10_000 + depth * 200 + (rate / 100) + directBonus
        }
        let mime = (mimeType ?? "").lowercased()
        let src = (sourceText ?? "").lowercased()
        if mime.contains("mpegurl") {
            return src.contains("full track") ? 2_400 : 2_200
        }
        if (codec ?? "").lowercased() == "mp3" {
            return 2_800
        }
        return 1_600 + ((sampleRate ?? 44_100) / 1_000)
    }

    public var qualityLine: String {
        var parts: [String] = []
        if let codec = codec?.uppercased(), !codec.isEmpty { parts.append(codec) }
        if let bitDepth = bitDepth, bitDepth >= 8, bitDepth <= 32 { parts.append("\(bitDepth)-bit") }
        if let sr = sampleRate, sr >= 8000, sr <= 768000 {
            let khz = Double(sr) / 1000.0
            let formatted = khz.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f kHz", khz) : String(format: "%.1f kHz", khz)
            parts.append(formatted)
        }
        if !parts.isEmpty {
            return "\(providerName) · \(parts.joined(separator: " · "))"
        }
        if let sourceText, !sourceText.isEmpty {
            return "\(providerName) · \(sourceText)"
        }
        return providerName
    }
}

public struct SourceAttemptLog: Identifiable, Sendable {
    public let id = UUID()
    public let sourceName: String
    public let outcome: String
    public let elapsedMs: Int
    public let detail: String?
}
