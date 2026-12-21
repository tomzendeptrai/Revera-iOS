// SPDX-License-Identifier: GPL-3.0-only
// Fetches animated covers: Priority 1 = Spotify Canvas (GraphQL `canvas` query), Priority 2 = Apple Music editorialVideo HLS animated square cover.

import Foundation

public actor AnimatedCoverService {
    private let spotify: SpotifyClient
    private let session: URLSession
    private var cache: [String: CanvasMedia?] = [:]

    public init(spotify: SpotifyClient, session: URLSession = .shared) {
        self.spotify = spotify
        self.session = session
    }

    public func fetchAnimatedCover(for track: Track) async -> CanvasMedia? {
        if let entry = cache[track.uri] { return entry }

        // 1. Official Spotify Canvas looping video (exact same GraphQL operation as Revera Android).
        if track.uri.hasPrefix("spotify:track:"),
           let canvasURL = await spotify.canvasURL(forTrackUri: track.uri) {
            let media = CanvasMedia(trackUri: track.uri, videoURL: canvasURL, source: "Spotify Canvas", isSquare: false)
            cache[track.uri] = media
            return media
        }

        // 2. Fallback: Apple Music animated square album artwork (.m3u8 editorialVideo).
        if let albumName = track.album?.name, !albumName.isEmpty,
           let amVideo = await fetchAppleMusicAnimatedCover(album: albumName, artist: track.primaryArtist) {
            let media = CanvasMedia(trackUri: track.uri, videoURL: amVideo, source: "Apple Music Motion", isSquare: true)
            cache[track.uri] = media
            return media
        }

        cache[track.uri] = nil
        return nil
    }

    private func fetchAppleMusicAnimatedCover(album: String, artist: String) async -> URL? {
        let term = "\(album) \(artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let searchURL = URL(string: "https://itunes.apple.com/search?term=\(term)&entity=album&limit=3"),
              let (data, resp) = try? await session.data(from: searchURL),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return nil }

        let targetAlbum = Self.norm(album)
        let targetArtist = Self.norm(artist)
        guard let match = results.first(where: { r in
            let name = Self.norm(r["collectionName"] as? String ?? "")
            let art = Self.norm(r["artistName"] as? String ?? "")
            return (name.contains(targetAlbum) || targetAlbum.contains(name)) &&
                   (art.contains(targetArtist) || targetArtist.contains(art))
        }),
        let pageURLStr = match["collectionViewUrl"] as? String,
        let pageURL = URL(string: pageURLStr) else { return nil }

        var req = URLRequest(url: pageURL)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (htmlData, htmlResp) = try? await session.data(for: req),
              (htmlResp as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: htmlData, encoding: .utf8) else { return nil }

        // Look for Apple Music editorialVideo square HLS playlist URL embedded in the album page's JSON.
        let pattern = #"https://mvod\.itunes\.apple\.com/[^"\\]+?\.m3u8"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = html as NSString
        let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            let raw = ns.substring(with: m.range).replacingOccurrences(of: "\\/", with: "/")
            if let u = URL(string: raw) { return u }
        }
        return nil
    }

    private static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }
}
