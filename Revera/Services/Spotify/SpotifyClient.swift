// SPDX-License-Identifier: GPL-3.0-only
// Derived from Myspoti / Revera base/api-spotify with automatic Spotify Web API v1 fallbacks
// so playlists, tracks, albums, artists, search, and ISRCs load reliably even if Pathfinder hashes rotate.

import Foundation

public enum SpotifyClientError: LocalizedError {
    case notSignedIn
    case unknownOperation(String)
    case httpError(Int, String)
    case graphqlError(String, String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Please sign in to Spotify."
        case .unknownOperation(let op): return "Unknown Spotify operation: \(op)"
        case .httpError(let code, let body): return "Spotify HTTP \(code): \(body)"
        case .graphqlError(let op, let msg): return "Spotify \(op): \(msg)"
        case .invalidResponse(let detail): return "Invalid Spotify response: \(detail)"
        }
    }
}

private struct StoredClientToken: Codable {
    let token: String
    let expiresAtMs: Int64
    let clientId: String
}

public actor SpotifyClient {
    private let auth: SpotifyAuthManager
    private let session: URLSession
    private let deviceId: String
    private let gqlHashes: [String: String]
    private var cachedClientToken: StoredClientToken?
    private var inFlightClientTokenTask: Task<StoredClientToken, Error>?
    private var failedGqlOps: Set<String> = []
    private var isrcCache: [String: String] = [:]
    private var playlistCache: [String: (fetchedAt: Date, playlist: Playlist, tracks: [Track], total: Int)] = [:]
    private var albumCache: [String: (fetchedAt: Date, album: Album, tracks: [Track])] = [:]
    private var artistCache: [String: (fetchedAt: Date, page: ArtistPageData)] = [:]
    private let memoryCacheTTL: TimeInterval = 300

    public init(auth: SpotifyAuthManager, session: URLSession? = nil) {
        self.auth = auth
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.httpMaximumConnectionsPerHost = 8
            cfg.timeoutIntervalForRequest = 8
            cfg.timeoutIntervalForResource = 20
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)
        }
        if let saved = UserDefaults.standard.string(forKey: "revera.spotify.deviceId") {
            self.deviceId = saved
        } else {
            let fresh = UUID().uuidString.lowercased()
            UserDefaults.standard.set(fresh, forKey: "revera.spotify.deviceId")
            self.deviceId = fresh
        }
        if let data = UserDefaults.standard.data(forKey: "revera.spotify.clientToken"),
           let stored = try? JSONDecoder().decode(StoredClientToken.self, from: data) {
            self.cachedClientToken = stored
        }
        self.gqlHashes = Self.loadBundledGqlOps()
    }

    private static func loadBundledGqlOps() -> [String: String] {
        guard let url = Bundle.main.url(forResource: "gql-ops", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ops = root["operations"] as? [String: [String: Any]] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (name, def) in ops {
            if let hash = def["hash"] as? String {
                out[name] = hash
            }
        }
        return out
    }

    public func invalidateCaches() {
        cachedClientToken = nil
        inFlightClientTokenTask?.cancel()
        inFlightClientTokenTask = nil
        failedGqlOps.removeAll()
        isrcCache.removeAll()
        playlistCache.removeAll()
        albumCache.removeAll()
        artistCache.removeAll()
        UserDefaults.standard.removeObject(forKey: "revera.spotify.clientToken")
        URLCache.shared.removeAllCachedResponses()
    }

    // MARK: - Tokens & HTTP Transport

    private func credentials(forceRefresh: Bool = false) async throws -> (SpotifyWebToken, String) {
        let web = try await auth.validToken(forceRefresh: forceRefresh)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if !forceRefresh,
           let c = cachedClientToken,
           c.expiresAtMs - nowMs > 3_600_000,
           c.clientId.isEmpty || c.clientId == web.clientId {
            return (web, c.token)
        }
        // Coalesce concurrent clienttoken mint requests so parallel startup fetches share one round-trip.
        let task: Task<StoredClientToken, Error>
        if let existing = inFlightClientTokenTask {
            task = existing
        } else {
            let newTask = Task { try await self.mintClientToken(web: web) }
            inFlightClientTokenTask = newTask
            task = newTask
        }
        do {
            let minted = try await task.value
            inFlightClientTokenTask = nil
            cachedClientToken = minted
            if let encoded = try? JSONEncoder().encode(minted) {
                UserDefaults.standard.set(encoded, forKey: "revera.spotify.clientToken")
            }
            return (web, minted.token)
        } catch {
            inFlightClientTokenTask = nil
            throw error
        }
    }

    private func mintClientToken(web: SpotifyWebToken) async throws -> StoredClientToken {
        let payload: [String: Any] = [
            "client_data": [
                "client_version": web.appVersion,
                "client_id": web.clientId,
                "js_sdk_data": [
                    "device_brand": "Apple",
                    "device_model": "Macintosh",
                    "os": "macos",
                    "os_version": "10_15_7",
                    "device_id": deviceId,
                    "device_type": "computer"
                ]
            ]
        ]
        var req = URLRequest(url: URL(string: "https://clienttoken.spotify.com/v1/clienttoken")!)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(SpotifyAuthManager.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let granted = root["granted_token"] as? [String: Any],
              let token = granted["token"] as? String else {
            throw SpotifyClientError.httpError(code, String(data: data, encoding: .utf8)?.prefix(200).description ?? "clienttoken failed")
        }
        let ttl = (granted["expires_after_seconds"] as? NSNumber)?.int64Value ?? 86_400
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return StoredClientToken(token: token, expiresAtMs: nowMs + ttl * 1000, clientId: web.clientId)
    }

    private func send(method: String, urlString: String, body: Data? = nil, retryOn401: Bool = true) async throws -> (Int, Data) {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased(),
              host == "spotify.com" || host.hasSuffix(".spotify.com") else {
            throw SpotifyClientError.invalidResponse("Refused non-Spotify host")
        }
        let (web, clientToken) = try await credentials(forceRefresh: !retryOn401)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(web.accessToken)", forHTTPHeaderField: "authorization")
        req.setValue(clientToken, forHTTPHeaderField: "client-token")
        req.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
        req.setValue(web.appVersion, forHTTPHeaderField: "spotify-app-version")
        req.setValue("application/json", forHTTPHeaderField: "accept")
        req.setValue(Locale.preferredLanguages.first ?? "en", forHTTPHeaderField: "accept-language")
        req.setValue("https://open.spotify.com", forHTTPHeaderField: "origin")
        req.setValue("https://open.spotify.com/", forHTTPHeaderField: "referer")
        req.setValue(SpotifyAuthManager.desktopUserAgent, forHTTPHeaderField: "user-agent")
        if body != nil {
            req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "content-type")
        }

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && retryOn401 {
            return try await send(method: method, urlString: urlString, body: body, retryOn401: false)
        }
        return (code, data)
    }

    public func getJSON(_ urlString: String) async throws -> [String: Any]? {
        let (code, data) = try await send(method: "GET", urlString: urlString)
        if code == 204 || code == 404 { return nil }
        guard code == 200 else {
            throw SpotifyClientError.httpError(code, String(data: data, encoding: .utf8)?.prefix(200).description ?? "")
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    public func gqlQuery(_ operationName: String, variables: [String: Any]) async throws -> [String: Any] {
        if failedGqlOps.contains(operationName) {
            throw SpotifyClientError.unknownOperation(operationName)
        }
        guard let hash = gqlHashes[operationName] else {
            throw SpotifyClientError.unknownOperation(operationName)
        }
        let payload: [String: Any] = [
            "variables": variables,
            "operationName": operationName,
            "extensions": [
                "persistedQuery": [
                    "version": 1,
                    "sha256Hash": hash
                ]
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (code, data) = try await send(method: "POST", urlString: "https://api-partner.spotify.com/pathfinder/v2/query", body: body)
        guard code == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if code == 400 || code == 404 {
                failedGqlOps.insert(operationName)
            }
            throw SpotifyClientError.httpError(code, String(data: data, encoding: .utf8)?.prefix(200).description ?? "")
        }
        if let errors = root["errors"] as? [[String: Any]], !errors.isEmpty, root["data"] == nil {
            let msg = errors.first?["message"] as? String ?? "GraphQL error"
            if msg.localizedCaseInsensitiveContains("PersistedQueryNotFound") || msg.localizedCaseInsensitiveContains("Unknown") {
                failedGqlOps.insert(operationName)
            }
            throw SpotifyClientError.graphqlError(operationName, msg)
        }
        return root
    }

    // MARK: - Profile, Home, Library, Playlists (Pathfinder + Web API v1 fallback)

    public func userProfile() async throws -> UserProfile {
        if let root = try? await gqlQuery("profileAttributes", variables: [:]),
           let p = root.dict("data.me.profile") {
            let username = p.str("username") ?? ""
            let name = p.str("name") ?? username
            let avatar = p.array("avatar.sources").first?.str("url")
            if !name.isEmpty {
                return UserProfile(username: username, displayName: name, avatarURL: avatar)
            }
        }
        // Fallback: Web API /v1/me
        if let me = try? await getJSON("https://api.spotify.com/v1/me") {
            let id = me.str("id") ?? ""
            let name = me.str("display_name") ?? id
            let avatar = me.array("images").first?.str("url")
            return UserProfile(username: id, displayName: name.isEmpty ? "Spotify User" : name, avatarURL: avatar)
        }
        return UserProfile(username: "", displayName: "Spotify User", avatarURL: nil)
    }

    public func homeFeed(facet: String = "", itemsPerShelf: Int = 12) async throws -> HomeFeed {
        if let root = try? await gqlQuery("home", variables: [
            "timeZone": TimeZone.current.identifier,
            "sp_t": "",
            "facet": facet,
            "sectionItemsLimit": itemsPerShelf,
            "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER",
            "includeEpisodeContentRatingsV2": true,
            "includeHomeChapterVideoCards": false
        ]),
        let home = root.dict("data.home") {
            let greeting = home.str("greeting.transformedLabel") ?? Self.defaultGreeting()
            let chips = home.array("homeChips").compactMap { c -> HomeChip? in
                guard let id = c.str("id"), !id.isEmpty,
                      let label = c.str("label.transformedLabel"), !label.isEmpty else { return nil }
                return HomeChip(id: id, label: label)
            }
            var shortcuts: [MediaCard] = []
            var shelves: [HomeShelf] = []
            for section in home.array("sectionContainer.sections.items") {
                let typeName = section.dict("data")?.str("__typename") ?? section.str("__typename") ?? ""
                if Self.isPromotion(typeName) { continue }
                let cards = section.array("sectionItems.items").compactMap { item -> MediaCard? in
                    let cType = item.dict("content")?.str("__typename") ?? ""
                    let dType = item.dict("content.data")?.str("__typename") ?? ""
                    if Self.isPromotion(cType) || Self.isPromotion(dType) { return nil }
                    return Self.parseCard(item.dict("content"))
                }
                if cards.isEmpty { continue }
                if typeName.contains("Shortcuts") || (shortcuts.isEmpty && (section.dict("data")?.str("title.transformedLabel") ?? "").isEmpty) {
                    shortcuts = cards
                } else {
                    let title = section.dict("data")?.str("title.transformedLabel") ?? "Recommended"
                    let uri = section.str("uri") ?? UUID().uuidString
                    shelves.append(HomeShelf(id: uri, title: title, items: cards, isShortcuts: false))
                }
            }
            if !shortcuts.isEmpty || !shelves.isEmpty {
                return HomeFeed(greeting: greeting, chips: chips, shortcuts: shortcuts, shelves: shelves)
            }
        }

        // Fallback: build Home feed concurrently from user's playlists & recently played via Web API v1.
        async let playlistsTask = try? libraryItemsWebAPI(offset: 0, limit: 20)
        async let recentTask = try? getJSON("https://api.spotify.com/v1/me/player/recently-played?limit=15")
        let playlists = await playlistsTask ?? []
        let liked = MediaCard(uri: "spotify:liked", kind: .likedSongs, title: "Liked Songs", subtitle: "Playlist", images: [])
        let shortcutCards = [liked] + playlists.prefix(7).map {
            MediaCard(uri: $0.uri, kind: $0.kind, title: $0.name, subtitle: $0.subtitle, images: $0.images)
        }
        var shelves: [HomeShelf] = []
        if !playlists.isEmpty {
            let cards = playlists.map { MediaCard(uri: $0.uri, kind: $0.kind, title: $0.name, subtitle: $0.subtitle, images: $0.images) }
            shelves.append(HomeShelf(id: "your-playlists", title: "Your Playlists", items: cards, isShortcuts: false))
        }
        if let recent = await recentTask {
            let recentCards = recent.array("items").compactMap { item -> MediaCard? in
                guard let tr = item.dict("track"), let album = tr.dict("album"),
                      let aUri = album.str("uri"), let aName = album.str("name") else { return nil }
                let imgs = Self.parseWebAPIImages(album.array("images"))
                let artist = album.array("artists").first?.str("name")
                return MediaCard(uri: aUri, kind: .album, title: aName, subtitle: artist, images: imgs)
            }
            let deduped = Array(NSOrderedSet(array: recentCards).compactMap { $0 as? MediaCard })
            if !deduped.isEmpty {
                shelves.append(HomeShelf(id: "recently-played", title: "Jump Back In", items: deduped, isShortcuts: false))
            }
        }
        return HomeFeed(greeting: Self.defaultGreeting(), chips: [], shortcuts: shortcutCards, shelves: shelves)
    }

    public func libraryItems(filter: String? = nil, offset: Int = 0, limit: Int = 50) async throws -> [LibraryItem] {
        var filters: [String] = []
        if let filter, !filter.isEmpty { filters.append(filter) }
        if let root = try? await gqlQuery("libraryV3", variables: [
            "filters": filters,
            "order": "Recents",
            "textFilter": "",
            "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "PRERELEASES_V2", "CLIPS", "EVENTS"],
            "limit": limit,
            "offset": offset,
            "flatten": false,
            "expandedFolders": [],
            "folderUri": NSNull(),
            "includeFoldersWhenFlattening": true
        ]),
        let lib = root.dict("data.me.libraryV3") {
            let items = lib.array("items").compactMap { row -> LibraryItem? in
                guard let card = Self.parseCard(row.dict("item")) else { return nil }
                let data = row.dict("item.data")
                let kind: MediaKind = (data?.str("__typename") == "Folder") ? .folder : card.kind
                let count = data?.int("count") ?? data?.int("playlistCount")
                return LibraryItem(
                    uri: card.uri,
                    kind: kind,
                    name: card.title,
                    subtitle: card.subtitle,
                    images: card.images,
                    pinned: row.bool("pinned") ?? false,
                    count: count
                )
            }
            if !items.isEmpty { return items }
        }
        return try await libraryItemsWebAPI(offset: offset, limit: limit)
    }

    private func libraryItemsWebAPI(offset: Int, limit: Int) async throws -> [LibraryItem] {
        guard let root = try await getJSON("https://api.spotify.com/v1/me/playlists?offset=\(offset)&limit=\(min(limit, 50))") else {
            return []
        }
        return root.array("items").compactMap { p -> LibraryItem? in
            guard let uri = p.str("uri"), let name = p.str("name") else { return nil }
            let owner = p.dict("owner")?.str("display_name") ?? p.dict("owner")?.str("id")
            let imgs = Self.parseWebAPIImages(p.array("images"))
            let count = p.dict("tracks")?.int("total")
            return LibraryItem(uri: uri, kind: .playlist, name: name, subtitle: owner, images: imgs, pinned: false, count: count)
        }
    }

    public func likedTracks(offset: Int = 0, limit: Int = 50) async throws -> (tracks: [Track], total: Int) {
        if let root = try? await gqlQuery("fetchLibraryTracks", variables: ["offset": offset, "limit": limit]),
           let page = root.dict("data.me.library.tracks") {
            let total = page.int("totalCount") ?? 0
            let tracks = page.array("items").compactMap { row -> Track? in
                var data = row.dict("track.data") ?? [:]
                if data.str("uri") == nil, let u = row.str("track._uri") {
                    data["uri"] = u
                }
                return Self.parseTrack(data)
            }
            if !tracks.isEmpty || total == 0 { return (tracks, total) }
        }
        // Fallback: Web API /v1/me/tracks (includes ISRC directly!)
        guard let root = try await getJSON("https://api.spotify.com/v1/me/tracks?offset=\(offset)&limit=\(min(limit, 50))") else {
            return ([], 0)
        }
        let total = root.int("total") ?? 0
        let tracks = root.array("items").compactMap { Self.parseWebAPITrack($0.dict("track")) }
        return (tracks, total)
    }

    public func playlist(uri: String) async throws -> Playlist {
        if let root = try? await gqlQuery("fetchPlaylist", variables: [
            "uri": uri,
            "offset": 0,
            "limit": 1,
            "enableWatchFeedEntrypoint": false,
            "includeEpisodeContentRatingsV2": true
        ]),
        let pl = Self.parsePlaylist(root.dict("data.playlistV2")) {
            return pl
        }
        let pid = uri.split(separator: ":").last.map(String.init) ?? uri
        guard let p = try await getJSON("https://api.spotify.com/v1/playlists/\(pid)?fields=uri,name,description,owner,images,tracks(total)") else {
            throw SpotifyClientError.invalidResponse("Playlist not found")
        }
        return Playlist(
            uri: p.str("uri") ?? uri,
            name: Self.cleanSpotifyText(p.str("name")) ?? "",
            description: Self.cleanSpotifyText(p.str("description")),
            owner: Self.cleanSpotifyText(p.dict("owner")?.str("display_name")),
            images: Self.parseWebAPIImages(p.array("images")),
            trackCount: p.dict("tracks")?.int("total") ?? 0,
            editable: false
        )
    }

    public func playlistTracks(uri: String, offset: Int = 0, limit: Int = 100) async throws -> (tracks: [Track], total: Int) {
        if let root = try? await gqlQuery("fetchPlaylistContents", variables: [
            "uri": uri,
            "offset": offset,
            "limit": limit,
            "includeEpisodeContentRatingsV2": true
        ]),
        let content = root.dict("data.playlistV2.content") {
            let total = content.int("totalCount") ?? 0
            let tracks = content.array("items").compactMap { row -> Track? in
                Self.parseTrack(row.dict("itemV2.data"), uid: row.str("uid"))
            }
            if !tracks.isEmpty || total == 0 { return (tracks, total) }
        }
        // Fallback: Web API /v1/playlists/{id}/tracks (includes ISRC directly!)
        let pid = uri.split(separator: ":").last.map(String.init) ?? uri
        guard let root = try await getJSON("https://api.spotify.com/v1/playlists/\(pid)/tracks?offset=\(offset)&limit=\(min(limit, 100))") else {
            return ([], 0)
        }
        let total = root.int("total") ?? 0
        let tracks = root.array("items").compactMap { Self.parseWebAPITrack($0.dict("track")) }
        return (tracks, total)
    }

    /// Single-roundtrip playlist metadata + initial tracks fetch with 5-minute in-memory TTL cache.
    public func playlistWithTracks(uri: String, limit: Int = 100, forceRefresh: Bool = false) async throws -> (playlist: Playlist, tracks: [Track], total: Int) {
        if !forceRefresh,
           let cached = playlistCache[uri],
           Date().timeIntervalSince(cached.fetchedAt) < memoryCacheTTL {
            return (cached.playlist, cached.tracks, cached.total)
        }

        if let root = try? await gqlQuery("fetchPlaylist", variables: [
            "uri": uri,
            "offset": 0,
            "limit": limit,
            "enableWatchFeedEntrypoint": false,
            "includeEpisodeContentRatingsV2": true
        ]),
        let plNode = root.dict("data.playlistV2"),
        let pl = Self.parsePlaylist(plNode) {
            let content = plNode.dict("content")
            let total = content?.int("totalCount") ?? pl.trackCount
            let tracks = content?.array("items").compactMap { row -> Track? in
                Self.parseTrack(row.dict("itemV2.data"), uid: row.str("uid"))
            } ?? []
            if !tracks.isEmpty || total == 0 {
                playlistCache[uri] = (Date(), pl, tracks, total)
                return (pl, tracks, total)
            }
        }

        // Single-roundtrip Web API fallback (returns both playlist metadata + up to 100 tracks with ISRC!).
        let pid = uri.split(separator: ":").last.map(String.init) ?? uri
        if let p = try? await getJSON("https://api.spotify.com/v1/playlists/\(pid)") {
            let tracksObj = p.dict("tracks")
            let total = tracksObj?.int("total") ?? 0
            let pl = Playlist(
                uri: p.str("uri") ?? uri,
                name: Self.cleanSpotifyText(p.str("name")) ?? "",
                description: Self.cleanSpotifyText(p.str("description")),
                owner: Self.cleanSpotifyText(p.dict("owner")?.str("display_name")),
                images: Self.parseWebAPIImages(p.array("images")),
                trackCount: total,
                editable: false
            )
            let tracks = tracksObj?.array("items").compactMap { Self.parseWebAPITrack($0.dict("track")) } ?? []
            if !tracks.isEmpty || total == 0 {
                playlistCache[uri] = (Date(), pl, tracks, total)
                return (pl, tracks, total)
            }
        }

        async let metaTask = playlist(uri: uri)
        async let itemsTask = playlistTracks(uri: uri, offset: 0, limit: limit)
        let (pl, page) = try await (metaTask, itemsTask)
        playlistCache[uri] = (Date(), pl, page.tracks, page.total)
        return (pl, page.tracks, page.total)
    }

    public func albumDetails(uri: String, offset: Int = 0, limit: Int = 50, forceRefresh: Bool = false) async throws -> (album: Album, tracks: [Track]) {
        if !forceRefresh && offset == 0,
           let cached = albumCache[uri],
           Date().timeIntervalSince(cached.fetchedAt) < memoryCacheTTL {
            return (cached.album, cached.tracks)
        }
        if let root = try? await gqlQuery("getAlbum", variables: [
            "uri": uri,
            "locale": "",
            "offset": offset,
            "limit": limit
        ]),
        let union = root.dict("data.albumUnion"),
        let album = Self.parseAlbum(union) {
            let albumRef = AlbumRef(uri: album.uri, name: album.name, images: album.images)
            let tracks = union.array("tracksV2.items").compactMap { row -> Track? in
                guard let t = Self.parseTrack(row.dict("track"), uid: row.str("uid")) else { return nil }
                if t.album == nil {
                    return Track(uri: t.uri, name: t.name, durationMs: t.durationMs, artists: t.artists, album: albumRef, explicit: t.explicit, playable: t.playable, uid: t.uid, isrc: t.isrc)
                }
                return t
            }
            if !tracks.isEmpty {
                if offset == 0 { albumCache[uri] = (Date(), album, tracks) }
                return (album, tracks)
            }
        }
        let aid = uri.split(separator: ":").last.map(String.init) ?? uri
        guard let a = try await getJSON("https://api.spotify.com/v1/albums/\(aid)") else {
            throw SpotifyClientError.invalidResponse("Album not found")
        }
        let imgs = Self.parseWebAPIImages(a.array("images"))
        let artists = a.array("artists").compactMap { ar -> ArtistRef? in
            guard let u = ar.str("uri"), let n = ar.str("name") else { return nil }
            return ArtistRef(uri: u, name: n)
        }
        let album = Album(
            uri: a.str("uri") ?? uri,
            name: a.str("name") ?? "",
            artists: artists,
            images: imgs,
            type: (a.str("album_type") ?? "ALBUM").uppercased(),
            releaseDate: a.str("release_date"),
            trackCount: a.int("total_tracks") ?? 0
        )
        let ref = AlbumRef(uri: album.uri, name: album.name, images: imgs)
        let tracks = a.array("tracks.items").compactMap { Self.parseWebAPITrack($0, fallbackAlbum: ref) }
        if offset == 0 { albumCache[uri] = (Date(), album, tracks) }
        return (album, tracks)
    }

    public func artistPage(uri: String, forceRefresh: Bool = false) async throws -> ArtistPageData {
        if !forceRefresh,
           let cached = artistCache[uri],
           Date().timeIntervalSince(cached.fetchedAt) < memoryCacheTTL {
            return cached.page
        }
        if let root = try? await gqlQuery("queryArtistOverview", variables: [
            "uri": uri,
            "locale": "",
            "preReleaseV2": false
        ]),
        let union = root.dict("data.artistUnion"),
        let artist = Self.parseArtist(union) {
            let headerURL = Self.parseImages(union.array("headerImage.data.sources")).first.flatMap { URL(string: $0.url) }
            let topTracks = union.array("discography.topTracks.items").compactMap { Self.parseTrack($0.dict("track"), uid: $0.str("uid")) }
            let releases = union.array("discography.popularReleasesAlbums.items").compactMap { Self.parseAlbum($0) }
            let page = ArtistPageData(artist: artist, headerImageURL: headerURL, topTracks: topTracks, popularReleases: releases)
            artistCache[uri] = (Date(), page)
            return page
        }
        let aid = uri.split(separator: ":").last.map(String.init) ?? uri
        async let artistReq = try? getJSON("https://api.spotify.com/v1/artists/\(aid)")
        async let topReq = try? getJSON("https://api.spotify.com/v1/artists/\(aid)/top-tracks")
        async let albumsReq = try? getJSON("https://api.spotify.com/v1/artists/\(aid)/albums?limit=15")
        guard let a = await artistReq else {
            throw SpotifyClientError.invalidResponse("Artist not found")
        }
        let imgs = Self.parseWebAPIImages(a.array("images"))
        let artist = Artist(
            uri: a.str("uri") ?? uri,
            name: a.str("name") ?? "",
            images: imgs,
            followers: a.dict("followers")?.int64("total"),
            monthlyListeners: nil,
            verified: false
        )
        let top = (await topReq)?.array("tracks").compactMap { Self.parseWebAPITrack($0) } ?? []
        let rels = (await albumsReq)?.array("items").compactMap { item -> Album? in
            guard let u = item.str("uri"), let n = item.str("name") else { return nil }
            return Album(uri: u, name: n, artists: [ArtistRef(uri: artist.uri, name: artist.name)], images: Self.parseWebAPIImages(item.array("images")), type: (item.str("album_type") ?? "ALBUM").uppercased(), releaseDate: item.str("release_date"), trackCount: item.int("total_tracks") ?? 0)
        } ?? []
        let page = ArtistPageData(artist: artist, headerImageURL: artist.imageURL, topTracks: top, popularReleases: rels)
        artistCache[uri] = (Date(), page)
        return page
    }

    public func searchAll(query: String, limit: Int = 20) async throws -> SearchResults {
        let vars: [String: Any] = [
            "searchTerm": query,
            "offset": 0,
            "limit": limit,
            "numberOfTopResults": limit,
            "includeAudiobooks": false,
            "includeAuthors": true,
            "includePreReleases": false,
            "includeAlbumPreReleases": false,
            "includeEpisodeContentRatingsV2": true
        ]
        async let tracksReq = try? gqlQuery("searchTracks", variables: vars)
        async let playlistsReq = try? gqlQuery("searchPlaylists", variables: vars)
        async let albumsReq = try? gqlQuery("searchAlbums", variables: vars)
        async let artistsReq = try? gqlQuery("searchArtists", variables: vars)

        let (tRes, pRes, alRes, arRes) = await (tracksReq, playlistsReq, albumsReq, artistsReq)
        let tracks = tRes?.array("data.searchV2.tracksV2.items").compactMap { Self.parseTrack($0.dict("item.data")) } ?? []
        let playlists = pRes?.array("data.searchV2.playlists.items").compactMap { Self.parsePlaylist($0.dict("data")) } ?? []
        let albums = alRes?.array("data.searchV2.albumsV2.items").compactMap { Self.parseAlbum($0.dict("data")) } ?? []
        let artists = arRes?.array("data.searchV2.artists.items").compactMap { Self.parseArtist($0.dict("data")) } ?? []
        if !tracks.isEmpty || !playlists.isEmpty || !albums.isEmpty || !artists.isEmpty {
            return SearchResults(tracks: tracks, playlists: playlists, albums: albums, artists: artists)
        }
        // Fallback: Web API /v1/search
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let root = try await getJSON("https://api.spotify.com/v1/search?q=\(q)&type=track,playlist,album,artist&limit=\(min(limit, 20))") else {
            return SearchResults(tracks: [], playlists: [], albums: [], artists: [])
        }
        let wTracks = root.array("tracks.items").compactMap { Self.parseWebAPITrack($0) }
        let wPlaylists = root.array("playlists.items").compactMap { p -> Playlist? in
            guard let u = p.str("uri"), let n = Self.cleanSpotifyText(p.str("name")) else { return nil }
            return Playlist(uri: u, name: n, description: Self.cleanSpotifyText(p.str("description")), owner: Self.cleanSpotifyText(p.dict("owner")?.str("display_name")), images: Self.parseWebAPIImages(p.array("images")), trackCount: p.dict("tracks")?.int("total") ?? 0, editable: false)
        }
        let wAlbums = root.array("albums.items").compactMap { a -> Album? in
            guard let u = a.str("uri"), let n = a.str("name") else { return nil }
            let arts = a.array("artists").compactMap { ar -> ArtistRef? in
                guard let au = ar.str("uri"), let an = ar.str("name") else { return nil }
                return ArtistRef(uri: au, name: an)
            }
            return Album(uri: u, name: n, artists: arts, images: Self.parseWebAPIImages(a.array("images")), type: (a.str("album_type") ?? "ALBUM").uppercased(), releaseDate: a.str("release_date"), trackCount: a.int("total_tracks") ?? 0)
        }
        let wArtists = root.array("artists.items").compactMap { ar -> Artist? in
            guard let u = ar.str("uri"), let n = ar.str("name") else { return nil }
            return Artist(uri: u, name: n, images: Self.parseWebAPIImages(ar.array("images")), followers: ar.dict("followers")?.int64("total"), monthlyListeners: nil, verified: false)
        }
        return SearchResults(tracks: wTracks, playlists: wPlaylists, albums: wAlbums, artists: wArtists)
    }

    /// Fetches Spotify's Song Radio / personalized recommendations for a seed track (filtering out same-title duplicates).
    public func recommendedRadioTracks(for seed: Track, limit: Int = 25) async -> [Track] {
        let trackId = seed.spotifyId
        guard !trackId.isEmpty else { return [] }
        let seedTitleKey = LyricsParsers.matchKey(LyricsParsers.cleanTitle(seed.name))

        func clean(_ list: [Track]) -> [Track] {
            var seenUris = Set<String>([seed.uri])
            var seenTitles = Set<String>()
            if !seedTitleKey.isEmpty { seenTitles.insert(seedTitleKey) }
            var out: [Track] = []
            for t in list {
                guard !t.uri.isEmpty, !seenUris.contains(t.uri) else { continue }
                let tk = LyricsParsers.matchKey(LyricsParsers.cleanTitle(t.name))
                if !tk.isEmpty && seenTitles.contains(tk) { continue }
                seenUris.insert(t.uri)
                if !tk.isEmpty { seenTitles.insert(tk) }
                out.append(t)
                if out.count >= limit { break }
            }
            return out
        }

        // 1. Primary: Spotify's native Song Radio (`seed_to_playlist` -> real personalized Radio playlist!).
        if let mix = try? await getJSON("https://spclient.wg.spotify.com/inspiredby-mix/v2/seed_to_playlist/spotify:track:\(trackId)?response-format=json") {
            let radioUri = mix.array("mediaItems").first?.str("uri")
                ?? mix.str("uri")
                ?? mix.dict("playlist")?.str("uri")
            if let radioUri, radioUri.contains(":playlist:"),
               let page = try? await playlistTracks(uri: radioUri, offset: 0, limit: limit + 10) {
                let filtered = clean(page.tracks)
                if !filtered.isEmpty { return filtered }
            }
        }

        // 2. Fallback 1: Spotify radio-apollo station endpoint -> batch hydrate tracks via /v1/tracks.
        if let station = try? await getJSON("https://spclient.wg.spotify.com/radio-apollo/v3/stations/spotify:track:\(trackId)?autoplay=true&count=\(limit + 8)") {
            let uris = station.array("next_tracks").compactMap { $0.str("uri") }
            let ids = uris.compactMap { $0.split(separator: ":").last.map(String.init) }.prefix(30)
            if !ids.isEmpty,
               let batch = try? await getJSON("https://api.spotify.com/v1/tracks?ids=\(ids.joined(separator: ","))") {
                let parsed = batch.array("tracks").compactMap { Self.parseWebAPITrack($0) }
                let filtered = clean(parsed)
                if !filtered.isEmpty { return filtered }
            }
        }

        // 3. Fallback 2: Spotify Web API /v1/recommendations seeded by track + primary artist.
        var recURL = "https://api.spotify.com/v1/recommendations?seed_tracks=\(trackId)&limit=\(limit + 8)"
        if let artistId = seed.artists.first?.uri.split(separator: ":").last.map(String.init), !artistId.isEmpty {
            recURL += "&seed_artists=\(artistId)"
        }
        if let rec = try? await getJSON(recURL) {
            let parsed = rec.array("tracks").compactMap { Self.parseWebAPITrack($0) }
            let filtered = clean(parsed)
            if !filtered.isEmpty { return filtered }
        }

        // 4. Fallback 3: Related artists' top tracks + primary artist's top tracks concurrently (never same song name!).
        if let artistUri = seed.artists.first?.uri, !artistUri.isEmpty {
            let artistId = artistUri.split(separator: ":").last.map(String.init) ?? artistUri
            async let relatedReq = try? getJSON("https://api.spotify.com/v1/artists/\(artistId)/related-artists")
            async let ownTopReq = try? getJSON("https://api.spotify.com/v1/artists/\(artistId)/top-tracks")
            var pool: [Track] = []
            if let related = await relatedReq {
                let relIds = related.array("artists").compactMap { $0.str("id") }.prefix(4)
                let relTracks: [Track] = await withTaskGroup(of: [Track].self) { group in
                    for rid in relIds {
                        group.addTask {
                            let top = try? await self.getJSON("https://api.spotify.com/v1/artists/\(rid)/top-tracks")
                            return Array((top?.array("tracks").compactMap { Self.parseWebAPITrack($0) } ?? []).prefix(4))
                        }
                    }
                    var acc: [Track] = []
                    for await batch in group { acc.append(contentsOf: batch) }
                    return acc
                }
                pool.append(contentsOf: relTracks)
            }
            if let ownTop = await ownTopReq {
                pool.append(contentsOf: ownTop.array("tracks").compactMap { Self.parseWebAPITrack($0) })
            }
            let filtered = clean(pool.shuffled())
            if !filtered.isEmpty { return filtered }
        }

        return []
    }

    public func setTrackLiked(uri: String, liked: Bool) async throws {
        let op = liked ? "addToLibrary" : "removeFromLibrary"
        if (try? await gqlQuery(op, variables: ["libraryItemUris": [uri]])) != nil { return }
        let id = uri.split(separator: ":").last.map(String.init) ?? uri
        _ = try await send(method: liked ? "PUT" : "DELETE", urlString: "https://api.spotify.com/v1/me/tracks?ids=\(id)")
    }

    public func isTrackLiked(uri: String) async -> Bool {
        if let root = try? await gqlQuery("areEntitiesInLibrary", variables: ["uris": [uri]]),
           let saved = root.array("data.lookup").first?.bool("data.saved") {
            return saved
        }
        return false
    }

    // MARK: - ISRC, Canvas & Spotify Color-Lyrics

    public func isrc(forTrackUri trackUri: String) async -> String? {
        if let cached = isrcCache[trackUri] { return cached }
        let base62Id = trackUri.split(separator: ":").last.map(String.init) ?? trackUri
        if let hex = Self.base62ToHex(base62Id),
           let meta = try? await getJSON("https://spclient.wg.spotify.com/metadata/4/track/\(hex)?market=from_token") {
            for ext in meta.array("external_id") {
                if ext.str("type") == "isrc", let id = ext.str("id"), !id.isEmpty {
                    isrcCache[trackUri] = id
                    return id
                }
            }
        }
        // Fallback: Web API /v1/tracks/{id}
        if let tr = try? await getJSON("https://api.spotify.com/v1/tracks/\(base62Id)"),
           let id = tr.dict("external_ids")?.str("isrc"), !id.isEmpty {
            isrcCache[trackUri] = id
            return id
        }
        return nil
    }

    public func canvasURL(forTrackUri trackUri: String) async -> URL? {
        guard let root = try? await gqlQuery("canvas", variables: ["trackUri": trackUri]),
              let urlStr = root.dict("data.trackUnion.canvas")?.str("url"),
              let url = URL(string: urlStr) else {
            return nil
        }
        return url
    }

    public func spotifyColorLyrics(trackId: String) async -> Lyrics? {
        guard !trackId.isEmpty,
              let root = try? await getJSON("https://spclient.wg.spotify.com/color-lyrics/v2/track/\(trackId)?format=json&vocalRemoval=false&market=from_token"),
              let l = root.dict("lyrics") else {
            return nil
        }
        let synced = l.str("syncType") != "UNSYNCED"
        let rawLines = l.array("lines")
        var lines: [LyricLine] = []
        for (idx, line) in rawLines.enumerated() {
            let start = line.int64("startTimeMs") ?? 0
            let text = line.str("words") ?? ""
            let syls = line.array("syllables").compactMap { s -> LyricWord? in
                guard let w = s.str("words") else { return nil }
                let st = s.int64("startTimeMs") ?? start
                return LyricWord(startMs: st, endMs: st, text: w)
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || synced {
                lines.append(LyricLine(timeMs: start, text: text.isEmpty ? "♪" : text, words: syls.isEmpty ? nil : syls, index: idx))
            }
        }
        guard !lines.isEmpty else { return nil }
        var colors: LyricsColors?
        if let c = root.dict("colors"),
           let bg = c.int("background"), let tx = c.int("text"), let hi = c.int("highlightText") {
            colors = LyricsColors(background: bg, text: tx, highlight: hi)
        }
        return Lyrics(
            lines: lines,
            synced: synced,
            language: l.str("language"),
            provider: l.str("providerDisplayName") ?? l.str("provider") ?? "Spotify",
            colors: colors,
            translationLanguage: nil
        )
    }

    // MARK: - Base62 -> 32-char Hex (Spotify GID for metadata/4)

    public static func base62ToHex(_ id: String) -> String? {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var lookup: [Character: UInt32] = [:]
        for (i, ch) in alphabet.enumerated() { lookup[ch] = UInt32(i) }
        var limbs: [UInt32] = [0, 0, 0, 0]
        for ch in id {
            guard let digit = lookup[ch] else { return nil }
            var carry: UInt64 = UInt64(digit)
            for i in stride(from: 3, through: 0, by: -1) {
                let prod = UInt64(limbs[i]) * 62 + carry
                limbs[i] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
        }
        return limbs.map { String(format: "%08x", $0) }.joined()
    }

    // MARK: - GraphQL & Web API Mappers

    private static func isPromotion(_ typeName: String) -> Bool {
        let lower = typeName.lowercased()
        return lower.contains("promotion") || lower.contains("sponsor") || lower.contains("advert")
    }

    private static func defaultGreeting() -> String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 12 { return "Good morning" }
        if hour < 18 { return "Good afternoon" }
        return "Good evening"
    }

    private static func parseImages(_ sources: [[String: Any]]) -> [ImageAsset] {
        sources.compactMap { s in
            guard let url = s.str("url") else { return nil }
            return ImageAsset(url: url, width: s.int("width") ?? s.int("maxWidth"), height: s.int("height") ?? s.int("maxHeight"))
        }
    }

    private static func parseWebAPIImages(_ sources: [[String: Any]]) -> [ImageAsset] {
        sources.compactMap { s in
            guard let url = s.str("url") else { return nil }
            return ImageAsset(url: url, width: s.int("width"), height: s.int("height"))
        }
    }

    private static func parseWebAPITrack(_ t: [String: Any]?, fallbackAlbum: AlbumRef? = nil) -> Track? {
        guard let t, let uri = t.str("uri"), uri.hasPrefix("spotify:track:") else { return nil }
        let name = t.str("name") ?? ""
        let dur = t.int64("duration_ms") ?? 0
        let artists = t.array("artists").compactMap { ar -> ArtistRef? in
            guard let au = ar.str("uri"), let an = ar.str("name") else { return nil }
            return ArtistRef(uri: au, name: an)
        }
        let album: AlbumRef? = t.dict("album").map { al in
            AlbumRef(uri: al.str("uri") ?? "", name: al.str("name") ?? "", images: parseWebAPIImages(al.array("images")))
        } ?? fallbackAlbum
        let isrc = t.dict("external_ids")?.str("isrc")
        return Track(
            uri: uri,
            name: name,
            durationMs: dur,
            artists: artists,
            album: album,
            explicit: t.bool("explicit") ?? false,
            playable: t.bool("is_playable") ?? true,
            uid: nil,
            isrc: isrc
        )
    }

    private static func parseArtistRefs(_ node: [String: Any]?) -> [ArtistRef] {
        guard let node else { return [] }
        return node.array("items").compactMap { a in
            guard let uri = a.str("uri") else { return nil }
            let name = a.str("profile.name") ?? a.str("name") ?? ""
            return ArtistRef(uri: uri, name: name)
        }
    }

    private static func parseTrack(_ d: [String: Any]?, uid: String? = nil) -> Track? {
        guard let d, let uri = d.str("uri"), uri.hasPrefix("spotify:track:") else { return nil }
        let name = d.str("name") ?? ""
        let dur = d.int64("duration.totalMilliseconds") ?? d.int64("trackDuration.totalMilliseconds") ?? 0
        var artists = parseArtistRefs(d.dict("artists"))
        if artists.isEmpty {
            artists = parseArtistRefs(d.dict("firstArtist")) + parseArtistRefs(d.dict("otherArtists"))
        }
        let album = d.dict("albumOfTrack").map { a in
            AlbumRef(uri: a.str("uri") ?? "", name: a.str("name") ?? "", images: parseImages(a.array("coverArt.sources")))
        }
        return Track(
            uri: uri,
            name: name,
            durationMs: dur,
            artists: artists,
            album: album,
            explicit: d.str("contentRating.label") == "EXPLICIT",
            playable: d.bool("playability.playable") ?? true,
            uid: uid
        )
    }

    // MARK: - Spotify HTML / Entity Sanitizer

    /// Strips `<a href="spotify:...">` HTML tags and decodes HTML entities (`&#x27;`, `&amp;`, `&quot;`, etc.) from Spotify metadata.
    public static func cleanSpotifyText(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != "null" else {
            return nil
        }
        if s.contains("<") {
            s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        }
        if s.contains("&") {
            let named: [(String, String)] = [
                ("&amp;", "&"), ("&quot;", "\""), ("&apos;", "'"),
                ("&#x27;", "'"), ("&#39;", "'"), ("&#x2F;", "/"), ("&#47;", "/"),
                ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&ndash;", "–"), ("&mdash;", "—")
            ]
            for (k, v) in named { s = s.replacingOccurrences(of: k, with: v, options: .caseInsensitive) }

            if let hexRe = try? NSRegularExpression(pattern: #"&#x([0-9a-fA-F]+);"#) {
                let ns = s as NSString
                let matches = hexRe.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed()
                for m in matches {
                    if let code = UInt32(ns.substring(with: m.range(at: 1)), radix: 16),
                       let scalar = UnicodeScalar(code) {
                        s = (s as NSString).replacingCharacters(in: m.range, with: String(Character(scalar)))
                    }
                }
            }
            if let decRe = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
                let ns = s as NSString
                let matches = decRe.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed()
                for m in matches {
                    if let code = UInt32(ns.substring(with: m.range(at: 1)), radix: 10),
                       let scalar = UnicodeScalar(code) {
                        s = (s as NSString).replacingCharacters(in: m.range, with: String(Character(scalar)))
                    }
                }
            }
        }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static func parsePlaylist(_ d: [String: Any]?) -> Playlist? {
        guard let d, let uri = d.str("uri"), !uri.isEmpty else { return nil }
        let imgs = d.array("images.items").flatMap { parseImages($0.array("sources")) }
        return Playlist(
            uri: uri,
            name: cleanSpotifyText(d.str("name")) ?? "",
            description: cleanSpotifyText(d.str("description")),
            owner: cleanSpotifyText(d.str("ownerV2.data.name")),
            images: imgs,
            trackCount: d.int("content.totalCount") ?? 0,
            editable: d.bool("currentUserCapabilities.canEditItems") ?? false
        )
    }

    private static func parseAlbum(_ d: [String: Any]?) -> Album? {
        guard let d, let uri = d.str("uri"), !uri.isEmpty else { return nil }
        return Album(
            uri: uri,
            name: d.str("name") ?? "",
            artists: parseArtistRefs(d.dict("artists")),
            images: parseImages(d.array("coverArt.sources")),
            type: d.str("type") ?? "ALBUM",
            releaseDate: d.str("date.isoString") ?? d.int("date.year").map(String.init),
            trackCount: d.int("tracksV2.totalCount") ?? d.int("tracks.totalCount") ?? 0
        )
    }

    private static func parseArtist(_ d: [String: Any]?) -> Artist? {
        guard let d, let uri = d.str("uri"), !uri.isEmpty else { return nil }
        return Artist(
            uri: uri,
            name: d.str("profile.name") ?? "",
            images: parseImages(d.array("visuals.avatarImage.sources")),
            followers: d.int64("stats.followers"),
            monthlyListeners: d.int64("stats.monthlyListeners"),
            verified: d.bool("profile.verified") ?? d.bool("onPlatformReputationTrait.verification.isVerified") ?? false
        )
    }

    private static func parseCard(_ wrapper: [String: Any]?) -> MediaCard? {
        guard let wrapper else { return nil }
        let d = wrapper.dict("data") ?? wrapper
        guard let uri = d.str("uri") ?? wrapper.str("_uri") ?? wrapper.str("uri") else { return nil }
        let typeName = d.str("__typename") ?? ""
        let kind: MediaKind = (typeName == "PseudoPlaylist") ? .likedSongs : MediaKind.of(uri)
        guard let rawTitle = d.str("name") ?? d.str("profile.name") ?? d.str("displayName") ?? d.str("title.transformedLabel") ?? d.str("title"),
              let title = cleanSpotifyText(rawTitle) else {
            return nil
        }
        let subtitle: String? = {
            switch typeName {
            case "Playlist":
                return cleanSpotifyText(d.str("ownerV2.data.name")) ?? cleanSpotifyText(d.str("description"))
            case "Album", "Track":
                let s = parseArtistRefs(d.dict("artists")).map(\.name).joined(separator: ", ")
                return s.isEmpty ? nil : s
            case "PseudoPlaylist":
                if let c = d.int("count") { return "\(c) songs" }
                return "Playlist"
            default:
                return cleanSpotifyText(d.str("subtitle")) ?? cleanSpotifyText(d.str("description"))
            }
        }()
        var imgs = parseImages(d.array("coverArt.sources"))
        if imgs.isEmpty { imgs = parseImages(d.array("visuals.avatarImage.sources")) }
        if imgs.isEmpty { imgs = d.array("images.items").flatMap { parseImages($0.array("sources")) } }
        if imgs.isEmpty { imgs = parseImages(d.array("avatar.sources")) }
        if imgs.isEmpty { imgs = parseImages(d.array("image.sources")) }
        if imgs.isEmpty { imgs = parseImages(d.array("albumOfTrack.coverArt.sources")) }
        return MediaCard(uri: uri, kind: kind, title: title, subtitle: subtitle, images: imgs)
    }
}

// MARK: - Lightweight Dotted-Path JSON Helpers

extension Dictionary where Key == String, Value == Any {
    func value(at path: String) -> Any? {
        var cur: Any? = self
        for part in path.split(separator: ".") {
            guard let dict = cur as? [String: Any] else { return nil }
            cur = dict[String(part)]
        }
        return cur
    }

    func dict(_ path: String) -> [String: Any]? { value(at: path) as? [String: Any] }
    func array(_ path: String) -> [[String: Any]] { value(at: path) as? [[String: Any]] ?? [] }
    func str(_ path: String) -> String? {
        if let s = value(at: path) as? String { return s }
        if let n = value(at: path) as? NSNumber { return n.stringValue }
        return nil
    }
    func int(_ path: String) -> Int? { (value(at: path) as? NSNumber)?.intValue }
    func int64(_ path: String) -> Int64? {
        if let n = value(at: path) as? NSNumber { return n.int64Value }
        if let s = value(at: path) as? String { return Int64(s) }
        return nil
    }
    func bool(_ path: String) -> Bool? { value(at: path) as? Bool }
}
