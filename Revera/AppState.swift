// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import SwiftUI

public enum AppTab: String, CaseIterable, Hashable {
    case home, library, search
}

public enum DetailDestination: Hashable {
    case playlist(uri: String, title: String, coverURL: URL?)
    case likedSongs
    case downloads
    case album(uri: String, title: String, coverURL: URL?)
    case artist(uri: String, name: String, imageURL: URL?)
}

@MainActor
public final class AppState: ObservableObject {
    public let theme: ThemeManager
    public let auth: SpotifyAuthManager
    public let spotify: SpotifyClient
    public let losslessSettings: LosslessSettings
    public let resolver: AudioResolver
    public let animatedCovers: AnimatedCoverService
    public let player: AudioPlayerEngine
    public let lyricsService: LyricsService

    @Published public var selectedTab: AppTab = .home
    @Published public var showFullPlayer: Bool = false
    @Published public var openFullPlayerInLyrics: Bool = false
    @Published public var showSettings: Bool = false
    @Published public var showLogin: Bool = false
    @Published public var pendingDestination: DetailDestination? = nil

    @Published public var profile: UserProfile?
    @Published public var homeFeed: HomeFeed?
    @Published public var selectedHomeFacet: String = ""
    @Published public var libraryItems: [LibraryItem] = []
    @Published public var isLoadingHome: Bool = false
    @Published public var isLoadingLibrary: Bool = false
    @Published public var isRefreshingMetadata: Bool = false
    @Published public var homeError: String?
    @Published public var libraryError: String?

    public init() {
        let theme = ThemeManager()
        let auth = SpotifyAuthManager()
        let spotify = SpotifyClient(auth: auth)
        let losslessSettings = LosslessSettings()
        let resolver = AudioResolver(spotify: spotify, settings: losslessSettings)
        let animatedCovers = AnimatedCoverService(spotify: spotify)
        let lyricsService = LyricsService(spotify: spotify)
        let player = AudioPlayerEngine(
            resolver: resolver,
            animatedCoverService: animatedCovers,
            lyricsService: lyricsService,
            spotify: spotify,
            theme: theme
        )

        self.theme = theme
        self.auth = auth
        self.spotify = spotify
        self.losslessSettings = losslessSettings
        self.resolver = resolver
        self.animatedCovers = animatedCovers
        self.player = player
        self.lyricsService = lyricsService
        if auth.isSignedIn {
            restoreCachedMetadataFromDisk()
        }
    }

    private func metadataCacheDir() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ReveraSpotifyCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func restoreCachedMetadataFromDisk() {
        let dir = metadataCacheDir()
        if let data = try? Data(contentsOf: dir.appendingPathComponent("profile.json")),
           let p = try? JSONDecoder().decode(UserProfile.self, from: data) {
            self.profile = p
        }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("home.json")),
           let h = try? JSONDecoder().decode(HomeFeed.self, from: data) {
            self.homeFeed = h
        }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("library.json")),
           let l = try? JSONDecoder().decode([LibraryItem].self, from: data) {
            self.libraryItems = l
        }
    }

    private func saveMetadataCache<T: Encodable>(_ value: T, filename: String) {
        let url = metadataCacheDir().appendingPathComponent(filename)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func clearMetadataDiskCache() {
        let dir = metadataCacheDir()
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    public func bootstrapIfSignedIn() async {
        guard auth.isSignedIn else { return }
        await loadProfileAndFeeds()
    }

    public func loadProfileAndFeeds() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.loadProfile() }
            group.addTask { await self.loadHome(facet: self.selectedHomeFacet) }
            group.addTask { await self.loadLibrary() }
        }
    }

    public func refreshAllSpotifyMetadata() async {
        guard !isRefreshingMetadata else { return }
        isRefreshingMetadata = true
        defer { isRefreshingMetadata = false }

        clearMetadataDiskCache()
        ArtworkImageCache.shared.clearAll()
        URLCache.shared.removeAllCachedResponses()
        await spotify.invalidateCaches()
        ImageCacheBuster.shared.bump()

        if auth.isSignedIn {
            _ = try? await auth.validToken(forceRefresh: true)
            await loadProfileAndFeeds()
            player.reloadCurrentTrackArtwork()
            ImageCacheBuster.shared.bump()
        }
    }

    public func loadProfile() async {
        if let p = try? await spotify.userProfile() {
            self.profile = p
            saveMetadataCache(p, filename: "profile.json")
        }
    }

    public func loadHome(facet: String = "") async {
        selectedHomeFacet = facet
        isLoadingHome = true
        homeError = nil
        do {
            let feed = try await spotify.homeFeed(facet: facet)
            homeFeed = feed
            if facet.isEmpty { saveMetadataCache(feed, filename: "home.json") }
        } catch {
            homeError = error.localizedDescription
        }
        isLoadingHome = false
    }

    public func loadLibrary(filter: String? = nil) async {
        isLoadingLibrary = true
        libraryError = nil
        do {
            let items = try await spotify.libraryItems(filter: filter)
            libraryItems = items
            if filter == nil { saveMetadataCache(items, filename: "library.json") }
        } catch {
            libraryError = error.localizedDescription
        }
        isLoadingLibrary = false
    }

    public func navigate(to destination: DetailDestination) {
        showFullPlayer = false
        pendingDestination = destination
    }

    public func destination(for card: MediaCard) -> DetailDestination? {
        switch card.kind {
        case .likedSongs: return .likedSongs
        case .playlist: return .playlist(uri: card.uri, title: card.title, coverURL: card.coverURL)
        case .album: return .album(uri: card.uri, title: card.title, coverURL: card.coverURL)
        case .artist: return .artist(uri: card.uri, name: card.title, imageURL: card.coverURL)
        default: return nil
        }
    }

    public func destination(for item: LibraryItem) -> DetailDestination? {
        switch item.kind {
        case .likedSongs: return .likedSongs
        case .playlist: return .playlist(uri: item.uri, title: item.name, coverURL: item.coverURL)
        case .album: return .album(uri: item.uri, title: item.name, coverURL: item.coverURL)
        case .artist: return .artist(uri: item.uri, name: item.name, imageURL: item.coverURL)
        default: return nil
        }
    }
}
