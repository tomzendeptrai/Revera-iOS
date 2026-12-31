// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

public struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var auth: SpotifyAuthManager
    @EnvironmentObject var lossless: LosslessSettings
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @State private var showSleepTimerSheet: Bool = false

    public var body: some View {
        List {
            Section("Spotify Account") {
                if auth.isSignedIn {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.profile?.displayName ?? "Spotify Connected")
                                .font(.subheadline.weight(.semibold))
                            if let u = app.profile?.username, !u.isEmpty {
                                Text("@\(u)").font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                        Spacer()
                        Button("Sign Out", role: .destructive) {
                            Task {
                                app.clearMetadataDiskCache()
                                ArtworkImageCache.shared.clearAll()
                                await auth.signOut()
                                dismiss()
                            }
                        }
                    }

                    Button {
                        Task { await app.refreshAllSpotifyMetadata() }
                    } label: {
                        HStack {
                            Label("Refresh All Spotify Metadata & Artwork", systemImage: "arrow.clockwise")
                                .foregroundStyle(theme.accent)
                            Spacer()
                            if app.isRefreshingMetadata {
                                ProgressView().controlSize(.small).tint(theme.accent)
                            }
                        }
                    }
                    .disabled(app.isRefreshingMetadata)
                } else {
                    Button("Sign in with Spotify") {
                        dismiss()
                        app.showLogin = true
                    }
                    .foregroundStyle(Color(hex: "#1DB954"))
                }
            }
            .listRowBackground(Color.white.opacity(0.06))

            Section("Native Lossless Audio") {
                NavigationLink {
                    LosslessSourcesView()
                        .environmentObject(app)
                        .environmentObject(theme)
                        .environmentObject(lossless)
                } label: {
                    HStack {
                        Label("Tidal · Qobuz · Amazon · YouTube", systemImage: "hifispeaker.2.fill")
                        Spacer()
                        Text(lossless.qualityTier == .hiRes ? "Hi-Res" : (lossless.qualityTier == .lossless ? "FLAC" : "AAC"))
                            .font(.caption)
                            .foregroundStyle(theme.accent)
                    }
                }

                Button("Clear Audio & Stream Cache") {
                    Task { await player.clearAllAudioCaches() }
                }
                .foregroundStyle(theme.accent)
            }
            .listRowBackground(Color.white.opacity(0.06))

            Section("Playback") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Crossfade", systemImage: "waveform.path.ecg")
                        Spacer()
                        Text(player.crossfadeSeconds < 1 ? "Off" : "\(Int(player.crossfadeSeconds))s")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(theme.accent)
                    }
                    Slider(value: $player.crossfadeSeconds, in: 0...12, step: 1)
                        .tint(theme.accent)
                }

                Stepper(value: $player.precacheCount, in: 2...5) {
                    HStack {
                        Label("Pre-cache Ahead", systemImage: "arrow.down.to.line.compact")
                        Spacer()
                        Text("\(player.precacheCount) songs")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(theme.accent)
                    }
                }

                Button {
                    showSleepTimerSheet = true
                } label: {
                    HStack {
                        Label("Sleep Timer", systemImage: "moon.zzz")
                            .foregroundStyle(theme.text)
                        Spacer()
                        Text(player.sleepTimerLabel)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(player.isSleepTimerActive ? theme.accent : theme.muted)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.muted.opacity(0.6))
                    }
                }

                LabeledContent("Offline Downloads (Library & Files)", value: "\(player.downloadedTracks.count) songs")
            }
            .listRowBackground(Color.white.opacity(0.06))

            Section("Display") {
                Picker("Player Style", selection: $theme.lookMode) {
                    ForEach(LookMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Picker("Color Scheme", selection: $theme.selectedThemeId) {
                    ForEach(ThemePalette.builtIn) { pal in
                        Text(pal.name).tag(pal.id)
                    }
                }
                Toggle("AMOLED Pure Black", isOn: $theme.amoledBlack)
                    .tint(theme.accent)
                Toggle("Animated Covers & Canvas", isOn: $theme.animatedCoversEnabled)
                    .tint(theme.accent)
            }
            .listRowBackground(Color.white.opacity(0.06))

            Section("Lyrics") {
                Toggle("Word-by-Word Karaoke Sync", isOn: $theme.wordByWordLyrics)
                    .tint(theme.accent)
                Toggle("Extra Sources (NetEase, Kugou)", isOn: $theme.extraLyricsSources)
                    .tint(theme.accent)
                Toggle("Genius Plain Fallback", isOn: $theme.geniusLyricsEnabled)
                    .tint(theme.accent)
                Button("Clear Lyrics Cache") {
                    Task { await app.lyricsService.clearCache() }
                }
                .foregroundStyle(theme.accent)
            }
            .listRowBackground(Color.white.opacity(0.06))

            Section("About & License") {
                LabeledContent("Version", value: "1.6.5 (Native iOS)")
                VStack(alignment: .leading, spacing: 6) {
                    Text("GPL-3.0 Open Source")
                        .font(.caption.weight(.semibold))
                    Text("Derived from Revera (github.com/caruno-git/Revera), Myspoti (github.com/kota-zo/myspoti), and Mornye providers (LGPL-3.0). Native Apple SwiftUI & Liquid Glass.")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.white.opacity(0.06))
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .sheet(isPresented: $showSleepTimerSheet) {
            SleepTimerSheetView()
                .environmentObject(theme)
                .environmentObject(player)
                .presentationDetents([.medium, .large])
                .reveraSheetMaterial()
        }
    }
}
