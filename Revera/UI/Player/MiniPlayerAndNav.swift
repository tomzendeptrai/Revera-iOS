// SPDX-License-Identifier: GPL-3.0-only
// Authentic Apple Music Liquid Glass Navigation Shell & Auto-Minimizing Mini-Player:
// - On iOS 26+: Native TabView + Tab(role: .search) + .tabBarMinimizeBehavior(.onScrollDown) + .tabViewBottomAccessory.
// - On iOS 16–18: Floating Liquid Glass capsule tab bar + detached Search pill + floating MiniPlayer that smoothly
//   morphs on scroll-down into `[ActiveTab Circle] [Compact Inline MiniPlayer] [Search Circle]` (matching Apple Music!).

import SwiftUI
import UIKit

public struct NativeTabShellView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    @State private var homePath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var searchPath = NavigationPath()

    public init() {}

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            liquidGlassTabView
        } else {
            floatingLiquidGlassShell
        }
        #else
        floatingLiquidGlassShell
        #endif
    }

    // MARK: - iOS 26+ Authentic System Liquid Glass TabView

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var liquidGlassTabView: some View {
        TabView(selection: $app.selectedTab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack(path: $homePath) {
                    HomeView(navPath: $homePath)
                        .reveraDestinations(navPath: $homePath)
                }
            }

            Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) {
                NavigationStack(path: $libraryPath) {
                    LibraryView(navPath: $libraryPath)
                        .reveraDestinations(navPath: $libraryPath)
                }
            }

            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                NavigationStack(path: $searchPath) {
                    SearchView(navPath: $searchPath)
                        .reveraDestinations(navPath: $searchPath)
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            LiquidGlassMiniPlayerAccessory()
        }
    }
    #endif

    // MARK: - iOS 16–18 Floating Liquid Glass Pill Tab Bar + Auto-Collapsing Inline MiniPlayer

    private var floatingLiquidGlassShell: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $app.selectedTab) {
                NavigationStack(path: $homePath) {
                    HomeView(navPath: $homePath)
                        .reveraDestinations(navPath: $homePath)
                }
                .tag(AppTab.home)
                .toolbar(.hidden, for: .tabBar)

                NavigationStack(path: $libraryPath) {
                    LibraryView(navPath: $libraryPath)
                        .reveraDestinations(navPath: $libraryPath)
                }
                .tag(AppTab.library)
                .toolbar(.hidden, for: .tabBar)

                NavigationStack(path: $searchPath) {
                    SearchView(navPath: $searchPath)
                        .reveraDestinations(navPath: $searchPath)
                }
                .tag(AppTab.search)
                .toolbar(.hidden, for: .tabBar)
            }
            .onAppear {
                UITabBar.appearance().isHidden = true
            }

            AdaptiveLiquidGlassBottomBar(
                onReselectTab: { tab in
                    switch tab {
                    case .home: if !homePath.isEmpty { homePath = NavigationPath() }
                    case .library: if !libraryPath.isEmpty { libraryPath = NavigationPath() }
                    case .search: if !searchPath.isEmpty { searchPath = NavigationPath() }
                    }
                }
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Adaptive Floating Liquid Glass Bottom Chrome (Screenshot 3 Expanded <-> Screenshot 4 Minimized!)

struct AdaptiveLiquidGlassBottomBar: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    let onReselectTab: (AppTab) -> Void

    @Namespace private var glassMorph

    var body: some View {
        if app.isTabBarMinimized {
            minimizedInlineRow
        } else {
            expandedStackedChrome
        }
    }

    // Screenshot 3: Floating MiniPlayer capsule stacked right above Floating Liquid Glass Tab Pill + Search Circle
    private var expandedStackedChrome: some View {
        VStack(spacing: 9) {
            if let track = player.currentTrack {
                expandedMiniPlayer(track)
                    .matchedGeometryEffect(id: "miniPlayer", in: glassMorph)
            }

            HStack(spacing: 12) {
                // Main floating Liquid Glass tab capsule (Home & Library, with sliding frosted selection bubble)
                HStack(spacing: 4) {
                    tabPillItem(tab: .home, title: "Home", icon: "house.fill")
                    tabPillItem(tab: .library, title: "Library", icon: "square.stack.fill")
                }
                .padding(5)
                .frame(maxWidth: .infinity)
                .reveraGlassCapsule(interactive: true)
                .shadow(color: .black.opacity(0.38), radius: 16, y: 6)
                .matchedGeometryEffect(id: "tabCluster", in: glassMorph)

                // Detached Apple Liquid Glass Search Circle on the right
                Button {
                    selectOrPop(.search)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(app.selectedTab == .search ? theme.accent : .white.opacity(0.92))
                        .frame(width: 54, height: 54)
                        .background {
                            if app.selectedTab == .search {
                                Circle().fill(Color.white.opacity(0.14))
                            }
                        }
                        .reveraGlassCircle(interactive: true)
                        .shadow(color: .black.opacity(0.38), radius: 16, y: 6)
                }
                .buttonStyle(.plain)
                .matchedGeometryEffect(id: "searchCircle", in: glassMorph)
            }
        }
    }

    // Screenshot 4: Auto-Minimized single compact row `[ActiveTab Circle] [Compact MiniPlayer] [Search Circle]`
    private var minimizedInlineRow: some View {
        HStack(spacing: 10) {
            // Left circle: shows active tab icon — tapping expands the full tab bar!
            Button {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    app.isTabBarMinimized = false
                }
            } label: {
                Image(systemName: iconForTab(app.selectedTab))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 46, height: 46)
                    .reveraGlassCircle(interactive: true)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            }
            .buttonStyle(.plain)
            .matchedGeometryEffect(id: "tabCluster", in: glassMorph)

            // Center inline compact MiniPlayer pill
            if let track = player.currentTrack {
                compactInlineMiniPlayer(track)
                    .matchedGeometryEffect(id: "miniPlayer", in: glassMorph)
            } else {
                Button {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        app.isTabBarMinimized = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "music.note")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.55))
                        Text("Not Playing")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .reveraGlassCapsule(interactive: true)
                    .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
                }
                .buttonStyle(.plain)
            }

            // Right circle: detached Search button
            Button {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    app.selectedTab = .search
                    app.isTabBarMinimized = false
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(app.selectedTab == .search ? theme.accent : .white.opacity(0.92))
                    .frame(width: 46, height: 46)
                    .reveraGlassCircle(interactive: true)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            }
            .buttonStyle(.plain)
            .matchedGeometryEffect(id: "searchCircle", in: glassMorph)
        }
    }

    private func tabPillItem(tab: AppTab, title: String, icon: String) -> some View {
        let selected = app.selectedTab == tab
        return Button {
            selectOrPop(tab)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(selected ? theme.accent : .white.opacity(0.75))
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .matchedGeometryEffect(id: "selectedTabBubble", in: glassMorph)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func expandedMiniPlayer(_ track: Track) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ArtworkImage(url: track.coverURL, cornerRadius: 8)
                    .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(track.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(track.artistDisplay)
                        if let kbps = player.measuredBitrateKbps, kbps > 0 {
                            Text("· \(player.activeStream?.isLossless == true ? "FLAC " : "")\(AudioPlayerEngine.formatKbps(kbps))")
                                .foregroundStyle(theme.accent)
                                .fontWeight(.semibold)
                        } else if let stream = player.activeStream, stream.isLossless {
                            Text("· FLAC")
                                .foregroundStyle(theme.accent)
                                .fontWeight(.semibold)
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                if player.isLoading {
                    ProgressView().tint(.white).controlSize(.small).padding(.trailing, 6)
                } else {
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)

                    Button { player.next() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 34)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            GeometryReader { geo in
                let prog = min(1, max(0, player.duration > 0 ? player.currentTime / player.duration : 0))
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.12)
                    Color.white.opacity(0.85).frame(width: geo.size.width * prog)
                }
            }
            .frame(height: 1.8)
            .padding(.horizontal, 18)
        }
        .reveraGlassCapsule(interactive: true)
        .shadow(color: .black.opacity(0.36), radius: 14, y: 6)
        .contentShape(Capsule())
        .onTapGesture { app.showFullPlayer = true }
    }

    private func compactInlineMiniPlayer(_ track: Track) -> some View {
        HStack(spacing: 8) {
            ArtworkImage(url: track.coverURL, cornerRadius: 7)
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 0.5) {
                Text(track.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(track.artistDisplay)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            if player.isLoading {
                ProgressView().tint(.white).controlSize(.mini).padding(.trailing, 4)
            } else {
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .reveraGlassCapsule(interactive: true)
        .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
        .contentShape(Capsule())
        .onTapGesture { app.showFullPlayer = true }
    }

    private func selectOrPop(_ tab: AppTab) {
        if app.selectedTab == tab {
            onReselectTab(tab)
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                app.selectedTab = tab
            }
        }
    }

    private func iconForTab(_ tab: AppTab) -> String {
        switch tab {
        case .home: return "house.fill"
        case .library: return "square.stack.fill"
        case .search: return "magnifyingglass"
        }
    }
}

// MARK: - iOS 26 Native tabViewBottomAccessory Mini-Player (adapts to .inline vs .expanded!)

#if compiler(>=6.2)
@available(iOS 26.0, *)
struct LiquidGlassMiniPlayerAccessory: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: 10) {
                ArtworkImage(url: track.coverURL, cornerRadius: 8)
                    .frame(width: placement == .inline ? 30 : 38, height: placement == .inline ? 30 : 38)

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if placement != .inline {
                        HStack(spacing: 4) {
                            Text(track.artistDisplay)
                            if let kbps = player.measuredBitrateKbps, kbps > 0 {
                                Text("· \(player.activeStream?.isLossless == true ? "FLAC " : "")\(AudioPlayerEngine.formatKbps(kbps))")
                                    .fontWeight(.semibold)
                            } else if let stream = player.activeStream, stream.isLossless {
                                Text("· FLAC")
                                    .fontWeight(.semibold)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if player.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 4)
                } else {
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.body.weight(.semibold))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)

                    if placement != .inline {
                        Button { player.next() } label: {
                            Image(systemName: "forward.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 30, height: 32)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture { app.showFullPlayer = true }
        } else {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: placement == .inline ? 28 : 34, height: placement == .inline ? 28 : 34)
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    )
                Text("Not Playing")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "play.fill")
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .frame(width: 32, height: 32)
            }
            .padding(.horizontal, 12)
        }
    }
}
#endif

// MARK: - Shared Navigation Destinations

extension View {
    func reveraDestinations(navPath: Binding<NavigationPath>) -> some View {
        self.navigationDestination(for: DetailDestination.self) { dest in
            switch dest {
            case .playlist(let uri, let title, let cover):
                PlaylistDetailView(playlistUri: uri, initialTitle: title, initialCover: cover, isLikedSongs: false, navPath: navPath)
            case .likedSongs:
                PlaylistDetailView(playlistUri: "spotify:liked", initialTitle: "Liked Songs", initialCover: nil, isLikedSongs: true, navPath: navPath)
            case .album(let uri, let title, let cover):
                AlbumDetailView(albumUri: uri, initialTitle: title, initialCover: cover, navPath: navPath)
            case .artist(let uri, let name, let img):
                ArtistDetailView(artistUri: uri, initialName: name, initialImage: img, navPath: navPath)
            }
        }
    }
}
