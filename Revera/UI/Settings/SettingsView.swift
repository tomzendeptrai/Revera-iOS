// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

public struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var auth: SpotifyAuthManager
    @EnvironmentObject var extensions: ExtensionManager
    @Environment(\.dismiss) private var dismiss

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
                                await auth.signOut()
                                dismiss()
                            }
                        }
                    }
                } else {
                    Button("Sign in with Spotify") {
                        dismiss()
                        app.showLogin = true
                    }
                    .foregroundStyle(Color(hex: "#1DB954"))
                }
            }
            .listRowBackground(theme.surface)

            Section("Display & Look") {
                Picker("Look", selection: $theme.lookMode) {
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
            .listRowBackground(theme.surface)

            Section("Audio Sources & Extensions") {
                NavigationLink {
                    ExtensionsView()
                        .environmentObject(app)
                        .environmentObject(theme)
                        .environmentObject(extensions)
                } label: {
                    HStack {
                        Label("Manage Lossless Extensions", systemImage: "puzzlepiece.extension")
                        Spacer()
                        Text("\(extensions.audioSourceExtensions.count) active")
                            .font(.caption)
                            .foregroundStyle(theme.muted)
                    }
                }
                // Inline playback settings of the top active audio extension (Revera settings.section spec).
                if let topAudioExt = extensions.audioSourceExtensions.first,
                   let playbackSpecs = topAudioExt.manifest.settings?.filter({ $0.section == "playback" }),
                   !playbackSpecs.isEmpty {
                    NavigationLink("\(topAudioExt.manifest.name) Quality & Options") {
                        ExtensionDetailSettingsView(ext: topAudioExt)
                            .environmentObject(theme)
                            .environmentObject(extensions)
                    }
                }
            }
            .listRowBackground(theme.surface)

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
            .listRowBackground(theme.surface)

            Section("About & License") {
                LabeledContent("Version", value: "1.1.0 (iOS)")
                VStack(alignment: .leading, spacing: 6) {
                    Text("GPL-3.0 Open Source")
                        .font(.caption.weight(.semibold))
                    Text("Derived from Revera (github.com/caruno-git/Revera) and Myspoti (github.com/kota-zo/myspoti). Complete source code licensed under GNU GPL v3.0.")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
