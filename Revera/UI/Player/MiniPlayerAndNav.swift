// SPDX-License-Identifier: GPL-3.0-only
// 100% Native Apple TabView shell:
// - On iOS 26+: Real Liquid Glass TabView + Tab(role: .search) + .tabBarMinimizeBehavior(.onScrollDown) + .tabViewBottomAccessory (Apple Music style!).
// - On iOS 16-18: Native Apple TabView with .ultraThinMaterial tab bar + floating glass mini-player above the system bar.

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
            legacyNativeTabView
        }
        #else
        legacyNativeTabView
        #endif
    }

    private func handlePendingDestination(_ dest: DetailDestination?) {
        guard let dest else { return }
        switch app.selectedTab {
        case .home: homePath.append(dest)
        case .library: libraryPath.append(dest)
        case .search: searchPath.append(dest)
        }
        app.pendingDestination = nil
    }

    // MARK: - iOS 26+ Authentic Apple Liquid Glass TabView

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
        .onChange(of: app.pendingDestination) { dest in
            handlePendingDestination(dest)
        }
    }
    #endif

    // MARK: - iOS 16–18 Native Apple TabView + Material Mini-Player

    private var legacyNativeTabView: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $app.selectedTab) {
                NavigationStack(path: $homePath) {
                    HomeView(navPath: $homePath)
                        .reveraDestinations(navPath: $homePath)
                }
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(AppTab.home)
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

                NavigationStack(path: $libraryPath) {
                    LibraryView(navPath: $libraryPath)
                        .reveraDestinations(navPath: $libraryPath)
                }
                .tabItem { Label("Library", systemImage: "square.stack.fill") }
                .tag(AppTab.library)
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)

                NavigationStack(path: $searchPath) {
                    SearchView(navPath: $searchPath)
                        .reveraDestinations(navPath: $searchPath)
                }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(AppTab.search)
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
            }

            if player.currentTrack != nil {
                LegacyFloatingMiniPlayer()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 56)
            }
        }
        .onChange(of: app.pendingDestination) { dest in
            handlePendingDestination(dest)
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

// MARK: - iOS 16–18 Floating Glass Mini-Player

struct LegacyFloatingMiniPlayer: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ArtworkImage(url: track.coverURL, cornerRadius: 8)
                        .frame(width: 42, height: 42)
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
                        Button { player.next() } label: {
                            Image(systemName: "forward.fill")
                                .font(.body)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 34)
                        }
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
                .padding(.horizontal, 14)
            }
            .reveraGlassCapsule(interactive: true)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            .onTapGesture { app.showFullPlayer = true }
        }
    }
}

// MARK: - Shared Navigation Destinations + Left-Edge Interactive Swipe Back

extension View {
    func reveraDestinations(navPath: Binding<NavigationPath>) -> some View {
        self.navigationDestination(for: DetailDestination.self) { dest in
            Group {
                switch dest {
                case .playlist(let uri, let title, let cover):
                    PlaylistDetailView(playlistUri: uri, initialTitle: title, initialCover: cover, isLikedSongs: false, navPath: navPath)
                case .likedSongs:
                    PlaylistDetailView(playlistUri: "spotify:liked", initialTitle: "Liked Songs", initialCover: nil, isLikedSongs: true, navPath: navPath)
                case .downloads:
                    DownloadsDetailView(navPath: navPath)
                case .album(let uri, let title, let cover):
                    AlbumDetailView(albumUri: uri, initialTitle: title, initialCover: cover, navPath: navPath)
                case .artist(let uri, let name, let img):
                    ArtistDetailView(artistUri: uri, initialName: name, initialImage: img, navPath: navPath)
                }
            }
            .background(InteractivePopGestureEnabler())
        }
    }
}

/// Re-enables iOS native left-edge interactive swipe-back on pushed views whose navigation bar is hidden.
private struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> HelperVC {
        HelperVC(coordinator: context.coordinator)
    }

    func updateUIViewController(_ uiViewController: HelperVC, context: Context) {
        uiViewController.applyPopGesture()
    }

    final class HelperVC: UIViewController {
        let coordinator: Coordinator
        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyPopGesture()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyPopGesture()
        }

        func applyPopGesture() {
            guard let nav = navigationController else { return }
            coordinator.navController = nav
            nav.interactivePopGestureRecognizer?.isEnabled = true
            nav.interactivePopGestureRecognizer?.delegate = coordinator
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navController: UINavigationController?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navController?.viewControllers.count ?? 0) > 1
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}
