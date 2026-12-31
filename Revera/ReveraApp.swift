// SPDX-License-Identifier: GPL-3.0-only
// Revera iOS — Native Apple Liquid Glass SwiftUI app derived from Myspoti & Revera (GPL-3.0).

import SwiftUI

@main
public struct ReveraApp: App {
    @StateObject private var app = AppState()

    public init() {
        // Expand shared URLCache from iOS default (512 KB / 10 MB) so Spotify cover art stays warm across restarts.
        URLCache.shared = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 150 * 1024 * 1024)
    }

    public var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(app)
                .environmentObject(app.theme)
                .environmentObject(app.auth)
                .environmentObject(app.losslessSettings)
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

    var body: some View {
        Group {
            if !auth.isSignedIn {
                WelcomeSignInView()
            } else {
                NativeTabShellView()
            }
        }
        .tint(theme.accent)
        .sheet(isPresented: $app.showFullPlayer) {
            FullPlayerView()
                .environmentObject(app)
                .environmentObject(theme)
                .environmentObject(player)
                .environmentObject(app.losslessSettings)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $app.showSettings) {
            NavigationStack {
                SettingsView()
                    .environmentObject(app)
                    .environmentObject(theme)
                    .environmentObject(auth)
                    .environmentObject(app.losslessSettings)
                    .environmentObject(app.player)
            }
            .preferredColorScheme(.dark)
            .reveraSheetMaterial()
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
        ZStack {
            LinearGradient(
                colors: [theme.accent.opacity(0.28), theme.background, theme.background],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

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
                .reveraGlassCircle(interactive: false)

                Text("Revera")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Spotify playlists, native Tidal / Qobuz / Amazon lossless FLAC, ad-free playback, animated covers, and synced lyrics.")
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
                    .background(Color(hex: "#1DB954"), in: Capsule())
                }
                .padding(.horizontal, 36)

                Button {
                    app.showSettings = true
                } label: {
                    Label("Configure Lossless Sources (Tidal / Qobuz / Amazon)", systemImage: "hifispeaker.2")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .reveraGlassCapsule()
                }
                Spacer()
            }
        }
    }
}
