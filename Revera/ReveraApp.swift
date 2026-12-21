// SPDX-License-Identifier: GPL-3.0-only
// Revera iOS — Derived from Myspoti (https://github.com/kota-zo/myspoti) and Revera (https://github.com/caruno-git/Revera).

import SwiftUI

@main
public struct ReveraApp: App {
    @StateObject private var app = AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(app)
                .environmentObject(app.theme)
                .environmentObject(app.auth)
                .environmentObject(app.extensions)
                .environmentObject(app.player)
                .preferredColorScheme(.dark)
                .task {
                    await app.bootstrapIfSignedIn()
                }
        }
    }
}

struct RootContainerView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var auth: SpotifyAuthManager
    @EnvironmentObject var player: AudioPlayerEngine

    @State private var navPath = NavigationPath()

    var body: some View {
        ZStack(alignment: .bottom) {
            theme.background.ignoresSafeArea()

            if !auth.isSignedIn {
                WelcomeSignInView()
            } else {
                NavigationStack(path: $navPath) {
                    Group {
                        switch app.selectedTab {
                        case .home: HomeView(navPath: $navPath)
                        case .search: SearchView(navPath: $navPath)
                        case .library: LibraryView(navPath: $navPath)
                        }
                    }
                    .navigationDestination(for: DetailDestination.self) { dest in
                        switch dest {
                        case .playlist(let uri, let title, let cover):
                            PlaylistDetailView(playlistUri: uri, initialTitle: title, initialCover: cover, isLikedSongs: false, navPath: $navPath)
                        case .likedSongs:
                            PlaylistDetailView(playlistUri: "spotify:liked", initialTitle: "Liked Songs", initialCover: nil, isLikedSongs: true, navPath: $navPath)
                        case .album(let uri, let title, let cover):
                            AlbumDetailView(albumUri: uri, initialTitle: title, initialCover: cover, navPath: $navPath)
                        case .artist(let uri, let name, let img):
                            ArtistDetailView(artistUri: uri, initialName: name, initialImage: img, navPath: $navPath)
                        }
                    }
                }
                .tint(theme.accent)

                BottomChromeOverlay()
            }
        }
        .fullScreenCover(isPresented: $app.showFullPlayer) {
            FullPlayerView()
                .environmentObject(app)
                .environmentObject(theme)
                .environmentObject(player)
                .environmentObject(app.extensions)
        }
        .sheet(isPresented: $app.showSettings) {
            NavigationStack {
                SettingsView()
                    .environmentObject(app)
                    .environmentObject(theme)
                    .environmentObject(auth)
                    .environmentObject(app.extensions)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $app.showExtensions) {
            NavigationStack {
                ExtensionsView()
                    .environmentObject(app)
                    .environmentObject(theme)
                    .environmentObject(app.extensions)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $app.showLogin) {
            SpotifyLoginSheet()
                .environmentObject(app)
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .onChange(of: auth.isSignedIn) { signedIn in
            if signedIn {
                app.showLogin = false
                Task { await app.loadProfileAndFeeds() }
            }
        }
    }
}

struct WelcomeSignInView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            ZStack {
                Circle()
                    .fill(theme.accent.opacity(0.18))
                    .frame(width: 112, height: 112)
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(theme.accent)
            }
            Text("Revera")
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text("Spotify playlists, ad-free playback, lossless audio extensions, animated covers, and word-by-word lyrics on iOS.")
                .font(.subheadline)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                app.showLogin = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                    Text("Sign in with Spotify")
                        .fontWeight(.semibold)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Color(hex: "#1DB954"))
                .clipShape(Capsule())
            }
            .padding(.horizontal, 36)

            Button {
                app.showExtensions = true
            } label: {
                Text("Manage Lossless Extensions")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(theme.muted)
            }
            Spacer()
        }
    }
}
