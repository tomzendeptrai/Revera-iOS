// SPDX-License-Identifier: GPL-3.0-only
// Floating Liquid Glass Tab Bar & Mini-Player Shell:
// - On iOS 26+: Native Apple Liquid Glass TabView + Tab(role: .search) + .tabBarMinimizeBehavior(.onScrollDown) + .tabViewBottomAccessory.
// - On iOS 16–18: Detached Floating Liquid Glass Pill Tab Bar (`Home` | `Library`) + Circular Liquid Glass `Search` Pill
//   with Floating Liquid Glass Mini-Player stacked cleanly above.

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
            floatingLiquidGlassTabShell
        }
        #else
        floatingLiquidGlassTabShell
        #endif
    }

    // MARK: - iOS 26+ Native System Liquid Glass TabView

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

    // MARK: - iOS 16–18 Floating Liquid Glass Pill Tab Bar + Floating Glass Mini-Player

    private var floatingLiquidGlassTabShell: some View {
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

            FloatingLiquidGlassDock { tab in
                switch tab {
                case .home: if !homePath.isEmpty { homePath = NavigationPath() }
                case .library: if !libraryPath.isEmpty { libraryPath = NavigationPath() }
                case .search: if !searchPath.isEmpty { searchPath = NavigationPath() }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Floating Liquid Glass Dock (Mini-Player + Detached Pill Tab Bar & Search Circle)

struct FloatingLiquidGlassDock: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    let onReselectTab: (AppTab) -> Void

    @Namespace private var tabBubble

    var body: some View {
        VStack(spacing: 9) {
            if player.currentTrack != nil {
                LegacyFloatingMiniPlayer()
            }

            ReveraGlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        tabButton(tab: .home, title: "Home", icon: "house.fill")
                        tabButton(tab: .library, title: "Library", icon: "square.stack.fill")
                    }
                    .padding(5)
                    .frame(maxWidth: .infinity)
                    .reveraGlassCapsule(interactive: true)
                    .shadow(color: .black.opacity(0.38), radius: 16, y: 6)

                    Button {
                        selectOrPop(.search)
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(app.selectedTab == .search ? theme.accent : .white.opacity(0.92))
                            .frame(width: 54, height: 54)
                            .background {
                                if app.selectedTab == .search {
                                    Circle().fill(Color.white.opacity(0.16))
                                }
                            }
                            .reveraGlassCircle(interactive: true, tint: app.selectedTab == .search ? theme.accent : nil)
                            .shadow(color: .black.opacity(0.38), radius: 16, y: 6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func tabButton(tab: AppTab, title: String, icon: String) -> some View {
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
            .foregroundStyle(selected ? theme.accent : .white.opacity(0.78))
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.white.opacity(0.15))
                        .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.6))
                        .matchedGeometryEffect(id: "activeTabGlassBubble", in: tabBubble)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func selectOrPop(_ tab: AppTab) {
        if app.selectedTab == tab {
            onReselectTab(tab)
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                app.selectedTab = tab
            }
        }
    }
}

// MARK: - iOS 26 Native tabViewBottomAccessory Mini-Player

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

// MARK: - iOS 16–18 Floating Liquid Glass Mini-Player

struct LegacyFloatingMiniPlayer: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ArtworkImage(url: track.coverURL, cornerRadius: 8)
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(track.artistDisplay)
                            if let kbps = player.measuredBitrateKbps, kbps > 0 {
                                Text("· \(player.activeStream?.isLossless == true ? "FLAC " : "")\(AudioPlayerEngine.formatKbps(kbps))")
                                    .foregroundStyle(theme.accent)
                            } else if let stream = player.activeStream, stream.isLossless {
                                Text("· FLAC")
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                    }
                    Spacer()
                    if player.isLoading {
                        ProgressView().tint(.white).padding(.trailing, 6)
                    } else {
                        Button { player.togglePlayPause() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)

                        Button { player.next() } label: {
                            Image(systemName: "forward.fill")
                                .font(.body)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 34)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.white.opacity(0.14)
                        Color.white.frame(width: geo.size.width * min(1, max(0, player.duration > 0 ? player.currentTime / player.duration : 0)))
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 16)
            }
            .reveraGlassCapsule(interactive: true)
            .shadow(color: .black.opacity(0.36), radius: 14, y: 6)
            .contentShape(Capsule())
            .onTapGesture { app.showFullPlayer = true }
        }
    }
}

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
