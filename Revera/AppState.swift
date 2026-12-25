// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import SwiftUI

public enum AppTab: String, CaseIterable, Hashable {
    case home, library, search
}

public enum DetailDestination: Hashable {
    case playlist(uri: String, title: String, coverURL: URL?)
    case likedSongs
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

    @Published public var selectedTab: AppTab = .home {
        didSet {
            lastScrollY = 0
            if isTabBarMinimized {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    isTabBarMinimized = false
                }
            }
        }
    }
    @Published public var isTabBarMinimized: Bool = false
    @Published public var showFullPlayer: Bool = false
    @Published public var openFullPlayerInLyrics: Bool = false
    @Published public var showSettings: Bool = false
    @Published public var showLogin: Bool = false

    @Published public var profile: UserProfile?
    @Published public var homeFeed: HomeFeed?
    @Published public var selectedHomeFacet: String = ""
    @Published public var libraryItems: [LibraryItem] = []
    @Published public var isLoadingHome: Bool = false
    @Published public var isLoadingLibrary: Bool = false
    @Published public var homeError: String?
    @Published public var libraryError: String?
    private var lastScrollY: CGFloat = 0

    public func handleScrollOffset(_ y: CGFloat) {
        guard y.isFinite else { return }
        if y > -24 {
            lastScrollY = y
            if isTabBarMinimized {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    isTabBarMinimized = false
                }
            }
            return
        }
        let delta = y - lastScrollY
        if delta < -18 && y < -48 {
            lastScrollY = y
            if !isTabBarMinimized {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    isTabBarMinimized = true
                }
            }
        } else if delta > 16 {
            lastScrollY = y
            if isTabBarMinimized {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    isTabBarMinimized = false
                }
            }
        }
    }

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

    public func loadProfile() async {
        if let p = try? await spotify.userProfile() {
            self.profile = p
        }
    }

    public func loadHome(facet: String = "") async {
        selectedHomeFacet = facet
        isLoadingHome = true
        homeError = nil
        do {
            homeFeed = try await spotify.homeFeed(facet: facet)
        } catch {
            homeError = error.localizedDescription
        }
        isLoadingHome = false
    }

    public func loadLibrary(filter: String? = nil) async {
        isLoadingLibrary = true
        libraryError = nil
        do {
            libraryItems = try await spotify.libraryItems(filter: filter)
        } catch {
            libraryError = error.localizedDescription
        }
        isLoadingLibrary = false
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
