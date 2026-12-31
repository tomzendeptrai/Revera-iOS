// SPDX-License-Identifier: GPL-3.0-only
// Native Apple NavigationStack + Liquid Glass Library View.

import SwiftUI

public struct LibraryView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Binding var navPath: NavigationPath

    @State private var selectedFilter: String? = nil

    private let filters: [(label: String, id: String?)] = [
        ("All", nil),
        ("Downloads", "Downloads"),
        ("Playlists", "Playlists"),
        ("Albums", "Albums"),
        ("Artists", "Artists")
    ]

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    ReveraGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(filters, id: \.label) { f in
                                let active = selectedFilter == f.id
                                Button {
                                    selectedFilter = f.id
                                    if f.id != "Downloads" {
                                        Task { await app.loadLibrary(filter: f.id) }
                                    } else {
                                        player.refreshDownloadedTrackIds()
                                    }
                                } label: {
                                    Text(f.label)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(active ? .black : theme.text)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(active ? (theme.lookMode == .immersive ? Color.white : theme.accent) : Color.clear, in: Capsule())
                                        .modifier(FilterGlassModifier(active: active))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if selectedFilter == nil || selectedFilter == "Playlists" {
                    Button { navPath.append(DetailDestination.likedSongs) } label: {
                        HStack(spacing: 12) {
                            LikedSongsTileArt(cornerRadius: 10)
                                .frame(width: 58, height: 58)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Liked Songs")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text("Playlist · Pinned")
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.muted.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if selectedFilter == nil || selectedFilter == "Downloads" {
                    Button { navPath.append(DetailDestination.downloads) } label: {
                        HStack(spacing: 12) {
                            LinearGradient(
                                colors: [Color(hex: "#0F9B8E"), Color(hex: "#1DB954")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .overlay(
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(width: 58, height: 58)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("Downloads")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text(downloadsSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.muted.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if selectedFilter == "Downloads" {
                    if player.downloadedTracks.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 34))
                                .foregroundStyle(theme.muted)
                            Text("Chưa có bài hát tải xuống")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.text)
                            Text("Bấm dấu ••• ở bất kỳ bài hát nào rồi chọn Download Song để nghe offline.")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else {
                        LazyVStack(spacing: 12) {
                            let allTracks = player.downloadedTracks.map(\.track)
                            ForEach(player.downloadedTracks) { item in
                                HStack(spacing: 12) {
                                    ArtworkImage(url: item.track.coverURL, cornerRadius: 8)
                                        .frame(width: 50, height: 50)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.track.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(player.currentTrack?.uri == item.track.uri ? theme.accent : theme.text)
                                            .lineLimit(1)
                                        Text("\(item.track.artistDisplay) · \(item.formatLabel) · \(item.formattedSize)")
                                            .font(.caption)
                                            .foregroundStyle(theme.muted)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        player.deleteDownload(trackId: item.track.spotifyId)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.subheadline)
                                            .foregroundStyle(.red.opacity(0.85))
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.play(track: item.track, inQueue: allTracks, contextName: "Downloads")
                                }
                            }
                        }
                    }
                } else if let err = app.libraryError, app.libraryItems.isEmpty {
                    VStack(spacing: 10) {
                        Text(err).font(.caption).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                        Button("Retry") { Task { await app.loadLibrary(filter: selectedFilter) } }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                } else if app.isLoadingLibrary && app.libraryItems.isEmpty {
                    HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }
                        .padding(.vertical, 40)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(app.libraryItems.filter { $0.kind != .likedSongs }) { item in
                            Button {
                                if let dest = app.destination(for: item) { navPath.append(dest) }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImage(
                                        url: item.coverURL,
                                        cornerRadius: item.kind == .artist ? 29 : 10,
                                        fallbackIcon: item.kind == .artist ? "person.fill" : "music.note.list"
                                    )
                                    .frame(width: 58, height: 58)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(theme.text)
                                            .lineLimit(1)
                                        Text(subtitleText(for: item))
                                            .font(.caption)
                                            .foregroundStyle(theme.muted)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 92)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task {
                        await app.refreshAllSpotifyMetadata()
                        player.refreshDownloadedTrackIds()
                    }
                } label: {
                    if app.isRefreshingMetadata {
                        ProgressView().controlSize(.small).tint(theme.accent)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(app.isRefreshingMetadata)
                .accessibilityLabel("Refresh Spotify Metadata")

                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .refreshable {
            await app.refreshAllSpotifyMetadata()
            player.refreshDownloadedTrackIds()
        }
    }

    private var downloadsSubtitle: String {
        let count = player.downloadedTracks.count
        if count == 0 { return "On This iPhone · Offline" }
        let mb = Double(player.totalDownloadedBytes) / 1_048_576.0
        return String(format: "%d songs · %.1f MB · Offline", count, mb)
    }

    private func subtitleText(for item: LibraryItem) -> String {
        let kindLabel = item.kind.rawValue.capitalized
        if let sub = item.subtitle, !sub.isEmpty { return "\(kindLabel) · \(sub)" }
        if let c = item.count { return "\(kindLabel) · \(c) items" }
        return kindLabel
    }
}

private struct FilterGlassModifier: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content }
        else { content.reveraGlassCapsule(interactive: true) }
    }
}
