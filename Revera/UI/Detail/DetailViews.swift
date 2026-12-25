// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

public struct PlaylistDetailView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    public let playlistUri: String
    public let initialTitle: String
    public let initialCover: URL?
    public let isLikedSongs: Bool
    @Binding var navPath: NavigationPath

    @State private var playlist: Playlist?
    @State private var tracks: [Track] = []
    @State private var totalCount: Int = 0
    @State private var isLoading: Bool = true
    @State private var isLoadingMore: Bool = false
    @State private var loadError: String?

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 14) {
                    if isLikedSongs {
                        LikedSongsTileArt(cornerRadius: 16)
                            .frame(width: 210, height: 210)
                            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    } else {
                        ArtworkImage(url: playlist?.coverURL ?? initialCover, cornerRadius: 16)
                            .frame(width: 210, height: 210)
                            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(playlist?.name ?? initialTitle)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(theme.text)
                        if let desc = playlist?.description, !desc.isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                                .lineLimit(2)
                        }
                        Text("\(playlist?.owner ?? (isLikedSongs ? "Your Library" : "Playlist")) · \(max(totalCount, tracks.count)) songs")
                            .font(.caption)
                            .foregroundStyle(theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ReveraGlassGroup(spacing: 12) {
                        HStack(spacing: 12) {
                            Button {
                                guard let first = tracks.first else { return }
                                player.shuffle = false
                                player.play(track: first, inQueue: tracks, contextName: playlist?.name ?? initialTitle)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.black)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(theme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                guard let first = tracks.randomElement() else { return }
                                player.shuffle = true
                                player.play(track: first, inQueue: tracks, contextName: playlist?.name ?? initialTitle)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .reveraGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let err = loadError, tracks.isEmpty {
                    VStack(spacing: 10) {
                        Text(err).font(.caption).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                        Button("Retry") { Task { await loadInitial() } }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else if isLoading && tracks.isEmpty {
                    HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }
                        .padding(.vertical, 36)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(tracks) { track in
                            TrackRowView(track: track) {
                                player.play(track: track, inQueue: tracks, contextName: playlist?.name ?? initialTitle)
                            }
                            .onAppear {
                                if track.uri == tracks.last?.uri, tracks.count < totalCount, !isLoadingMore {
                                    Task { await loadNextPage() }
                                }
                            }
                        }
                        if isLoadingMore {
                            ProgressView().tint(theme.accent).padding()
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, bottomPadding)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadInitial() }
    }

    private var bottomPadding: CGFloat {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return 24 }
        #endif
        return 84
    }

    private func loadInitial() async {
        isLoading = true
        loadError = nil
        do {
            if isLikedSongs {
                let page = try await app.spotify.likedTracks(offset: 0, limit: 50)
                tracks = page.tracks
                totalCount = page.total
            } else {
                async let meta = try? app.spotify.playlist(uri: playlistUri)
                let items = try await app.spotify.playlistTracks(uri: playlistUri, offset: 0, limit: 100)
                playlist = await meta
                tracks = items.tracks
                totalCount = items.total
            }
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func loadNextPage() async {
        isLoadingMore = true
        if isLikedSongs {
            if let page = try? await app.spotify.likedTracks(offset: tracks.count, limit: 50) {
                tracks.append(contentsOf: page.tracks)
            }
        } else {
            if let page = try? await app.spotify.playlistTracks(uri: playlistUri, offset: tracks.count, limit: 100) {
                tracks.append(contentsOf: page.tracks)
            }
        }
        isLoadingMore = false
    }
}

public struct AlbumDetailView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    public let albumUri: String
    public let initialTitle: String
    public let initialCover: URL?
    @Binding var navPath: NavigationPath

    @State private var album: Album?
    @State private var tracks: [Track] = []
    @State private var isLoading: Bool = true
    @State private var loadError: String?

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 14) {
                    ArtworkImage(url: album?.coverURL ?? initialCover, cornerRadius: 16)
                        .frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(album?.name ?? initialTitle)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(theme.text)
                        Text(album?.artistDisplay ?? "Album")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ReveraGlassGroup(spacing: 12) {
                        HStack(spacing: 12) {
                            Button {
                                guard let first = tracks.first else { return }
                                player.shuffle = false
                                player.play(track: first, inQueue: tracks, contextName: album?.name ?? initialTitle)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.black)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(theme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                guard let first = tracks.randomElement() else { return }
                                player.shuffle = true
                                player.play(track: first, inQueue: tracks, contextName: album?.name ?? initialTitle)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .reveraGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let err = loadError, tracks.isEmpty {
                    VStack(spacing: 10) {
                        Text(err).font(.caption).foregroundStyle(theme.muted)
                        Button("Retry") { Task { await loadAlbum() } }.buttonStyle(.borderedProminent).tint(theme.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else if isLoading && tracks.isEmpty {
                    HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }.padding(.vertical, 36)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(tracks.enumerated()), id: \.element.uri) { idx, track in
                            TrackRowView(track: track, indexNumber: idx + 1, showArtwork: false) {
                                player.play(track: track, inQueue: tracks, contextName: album?.name ?? initialTitle)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, bottomPadding)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAlbum() }
    }

    private var bottomPadding: CGFloat {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return 24 }
        #endif
        return 84
    }

    private func loadAlbum() async {
        isLoading = true
        loadError = nil
        do {
            let res = try await app.spotify.albumDetails(uri: albumUri)
            album = res.album
            tracks = res.tracks
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }
}

public struct ArtistDetailView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    public let artistUri: String
    public let initialName: String
    public let initialImage: URL?
    @Binding var navPath: NavigationPath

    @State private var data: ArtistPageData?
    @State private var isLoading: Bool = true

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                ZStack(alignment: .bottomLeading) {
                    ArtworkImage(url: data?.headerImageURL ?? data?.artist.imageURL ?? initialImage, cornerRadius: 0)
                        .frame(height: 260)
                        .clipped()
                    LinearGradient(colors: [.clear, theme.background.opacity(0.85), theme.background], startPoint: .top, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(data?.artist.name ?? initialName)
                            .font(.system(size: 34, weight: .heavy))
                            .foregroundStyle(.white)
                        if let listeners = data?.artist.monthlyListeners {
                            Text("\(Self.formatCount(listeners)) monthly listeners")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                        }
                    }
                    .padding(16)
                }

                HStack {
                    Spacer()
                    Button {
                        guard let tracks = data?.topTracks, let first = tracks.first else { return }
                        player.play(track: first, inQueue: tracks, contextName: data?.artist.name ?? initialName)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.title3)
                            .foregroundStyle(.black)
                            .frame(width: 52, height: 52)
                            .background(theme.accent, in: Circle())
                    }
                }
                .padding(.horizontal, 16)

                if isLoading && data == nil {
                    HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }.padding(.vertical, 36)
                } else if let data {
                    if !data.topTracks.isEmpty {
                        Text("Popular")
                            .font(.title3.bold())
                            .foregroundStyle(theme.text)
                            .padding(.horizontal, 16)

                        LazyVStack(spacing: 12) {
                            ForEach(Array(data.topTracks.enumerated()), id: \.element.uri) { idx, track in
                                TrackRowView(track: track, indexNumber: idx + 1) {
                                    player.play(track: track, inQueue: data.topTracks, contextName: data.artist.name)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if !data.popularReleases.isEmpty {
                        Text("Popular Releases")
                            .font(.title3.bold())
                            .foregroundStyle(theme.text)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(data.popularReleases) { album in
                                    Button {
                                        navPath.append(DetailDestination.album(uri: album.uri, title: album.name, coverURL: album.coverURL))
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ArtworkImage(url: album.coverURL, cornerRadius: 10).frame(width: 140, height: 140)
                                            Text(album.name).font(.caption.weight(.semibold)).foregroundStyle(theme.text).lineLimit(1)
                                            Text(album.releaseDate?.prefix(4).description ?? album.type).font(.caption2).foregroundStyle(theme.muted)
                                        }
                                        .frame(width: 140)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, bottomPadding)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            data = try? await app.spotify.artistPage(uri: artistUri)
            isLoading = false
        }
    }

    private var bottomPadding: CGFloat {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return 24 }
        #endif
        return 84
    }

    private static func formatCount(_ n: Int64) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}
