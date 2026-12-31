// SPDX-License-Identifier: GPL-3.0-only
// Authentic Apple Music Editorial Playlist, Album & Artist Detail Views:
// - Full-bleed blurred artwork color mesh header + floating circular Liquid Glass `<` & `•••` buttons
// - Centered cover art, centered title & owner/artist, uppercase lossless metadata line
// - Centered 3-button Apple Music action row (`[🔀]` `[▶ Play]` `[•••]`), HTML-clean description with MORE toggle
// - Scroll-driven tab bar / mini-player auto-collapse into inline mode

import SwiftUI

// MARK: - Playlist Detail View (Apple Music Editorial Layout — Matches Screenshot 4!)

public struct PlaylistDetailView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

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
    @State private var expandDescription: Bool = false

    private var activeCover: URL? {
        playlist?.coverURL ?? initialCover ?? tracks.first?.coverURL
    }

    private var cleanDescription: String? {
        SpotifyClient.cleanSpotifyText(playlist?.description)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    // Apple Music Editorial Header with ambient blurred artwork mesh
                    ZStack(alignment: .bottom) {
                        ambientHeaderBackdrop(url: activeCover)

                        VStack(spacing: 12) {
                            Spacer().frame(height: 52)

                            if isLikedSongs {
                                LikedSongsTileArt(cornerRadius: 16)
                                    .frame(width: 216, height: 216)
                                    .shadow(color: .black.opacity(0.45), radius: 22, y: 10)
                            } else {
                                ArtworkImage(url: activeCover, cornerRadius: 16)
                                    .frame(width: 216, height: 216)
                                    .shadow(color: .black.opacity(0.45), radius: 22, y: 10)
                            }

                            // Centered Title, Owner & Uppercase Metadata
                            VStack(spacing: 4) {
                                Text(playlist?.name ?? initialTitle)
                                    .font(.system(size: 23, weight: .bold))
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)

                                Text(playlist?.owner ?? (isLikedSongs ? "Your Library" : "Spotify"))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                                    .lineLimit(1)

                                Text("PLAYLIST · \(max(totalCount, tracks.count)) SONGS · LOSSLESS")
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(.white.opacity(0.58))
                                    .padding(.top, 1)
                            }
                            .padding(.horizontal, 24)

                            // Screenshot 4: Centered 3-Button Apple Music Action Row `[🔀]` `[▶ Play]` `[•••]`
                            appleMusicEditorialActions(
                                onShuffle: {
                                    guard let pick = tracks.randomElement() else { return }
                                    player.shuffle = true
                                    player.play(track: pick, inQueue: tracks, contextName: playlist?.name ?? initialTitle)
                                },
                                onPlay: {
                                    guard let first = tracks.first else { return }
                                    player.shuffle = false
                                    player.play(track: first, inQueue: tracks, contextName: playlist?.name ?? initialTitle)
                                },
                                onReload: {
                                    ArtworkImageCache.shared.clearAll()
                                    URLCache.shared.removeAllCachedResponses()
                                    ImageCacheBuster.shared.bump()
                                    Task { await loadInitial(forceRefresh: true) }
                                }
                            )
                            .padding(.top, 4)

                            if let desc = cleanDescription, !desc.isEmpty {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        expandDescription.toggle()
                                    }
                                } label: {
                                    HStack(alignment: .bottom, spacing: 4) {
                                        Text(desc)
                                            .font(.footnote)
                                            .foregroundStyle(.white.opacity(0.70))
                                            .multilineTextAlignment(.leading)
                                            .lineLimit(expandDescription ? nil : 2)
                                        if !expandDescription && desc.count > 90 {
                                            Text("MORE")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundStyle(.white.opacity(0.9))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 20)
                                .padding(.top, 4)
                            }
                        }
                        .padding(.bottom, 18)
                    }

                    // Tracklist Section
                    if let err = loadError, tracks.isEmpty {
                        VStack(spacing: 10) {
                            Text(err).font(.caption).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                            Button("Retry") { Task { await loadInitial() } }
                                .buttonStyle(.borderedProminent)
                                .tint(theme.accent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .padding(.horizontal, 20)
                    } else if isLoading && tracks.isEmpty {
                        HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }
                            .padding(.vertical, 44)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(tracks.enumerated()), id: \.element.uri) { idx, track in
                                VStack(spacing: 0) {
                                    TrackRowView(track: track) {
                                        player.play(track: track, inQueue: tracks, contextName: playlist?.name ?? initialTitle)
                                    }
                                    .padding(.vertical, 7)

                                    if idx < tracks.count - 1 {
                                        Divider()
                                            .overlay(Color.white.opacity(0.08))
                                            .padding(.leading, 60)
                                    }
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
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 96)
            }
            .ignoresSafeArea(edges: .top)

            // Floating Circular Liquid Glass Top Bar (`<` & `•••`)
            floatingDetailTopBar(onReload: {
                ArtworkImageCache.shared.clearAll()
                URLCache.shared.removeAllCachedResponses()
                ImageCacheBuster.shared.bump()
                Task { await loadInitial(forceRefresh: true) }
            })
        }
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadInitial(forceRefresh: false) }
    }

    private func loadInitial(forceRefresh: Bool = false) async {
        isLoading = true
        loadError = nil
        do {
            if isLikedSongs {
                let page = try await app.spotify.likedTracks(offset: 0, limit: 50)
                tracks = page.tracks
                totalCount = page.total
            } else {
                let res = try await app.spotify.playlistWithTracks(uri: playlistUri, limit: 100, forceRefresh: forceRefresh)
                playlist = res.playlist
                tracks = res.tracks
                totalCount = res.total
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

// MARK: - Album Detail View (Apple Music Editorial Layout — Matches Screenshot 4!)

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

    private var activeCover: URL? {
        album?.coverURL ?? initialCover
    }

    private var albumMetaLine: String {
        let kind = (album?.type ?? "ALBUM").uppercased()
        let year = album?.releaseDate?.prefix(4).description ?? ""
        if !year.isEmpty {
            return "\(kind) · \(year) · HI-RES LOSSLESS"
        }
        return "\(kind) · \(tracks.count) SONGS · LOSSLESS"
    }

    public var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        ambientHeaderBackdrop(url: activeCover)

                        VStack(spacing: 12) {
                            Spacer().frame(height: 52)

                            ArtworkImage(url: activeCover, cornerRadius: 16)
                                .frame(width: 220, height: 220)
                                .shadow(color: .black.opacity(0.45), radius: 22, y: 10)

                            VStack(spacing: 4) {
                                Text(album?.name ?? initialTitle)
                                    .font(.system(size: 23, weight: .bold))
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)

                                if let artists = album?.artists.filter({ !$0.uri.isEmpty }), artists.count == 1, let artist = artists.first {
                                    Button {
                                        navPath.append(DetailDestination.artist(uri: artist.uri, name: artist.name, imageURL: activeCover))
                                    } label: {
                                        Text(album?.artistDisplay ?? artist.name)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                } else if let artists = album?.artists.filter({ !$0.uri.isEmpty }), artists.count > 1 {
                                    Menu {
                                        ForEach(artists) { artist in
                                            Button(artist.name) {
                                                navPath.append(DetailDestination.artist(uri: artist.uri, name: artist.name, imageURL: activeCover))
                                            }
                                        }
                                    } label: {
                                        Text(album?.artistDisplay ?? "Album")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                            .lineLimit(1)
                                    }
                                } else {
                                    Text(album?.artistDisplay ?? "Album")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(theme.accent)
                                        .lineLimit(1)
                                }

                                Text(albumMetaLine)
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(.white.opacity(0.58))
                                    .padding(.top, 1)
                            }
                            .padding(.horizontal, 24)

                            appleMusicEditorialActions(
                                onShuffle: {
                                    guard let pick = tracks.randomElement() else { return }
                                    player.shuffle = true
                                    player.play(track: pick, inQueue: tracks, contextName: album?.name ?? initialTitle)
                                },
                                onPlay: {
                                    guard let first = tracks.first else { return }
                                    player.shuffle = false
                                    player.play(track: first, inQueue: tracks, contextName: album?.name ?? initialTitle)
                                },
                                onReload: { Task { await loadAlbum() } }
                            )
                            .padding(.top, 4)
                        }
                        .padding(.bottom, 18)
                    }

                    if let err = loadError, tracks.isEmpty {
                        VStack(spacing: 10) {
                            Text(err).font(.caption).foregroundStyle(theme.muted)
                            Button("Retry") { Task { await loadAlbum() } }.buttonStyle(.borderedProminent).tint(theme.accent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else if isLoading && tracks.isEmpty {
                        HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }.padding(.vertical, 44)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(tracks.enumerated()), id: \.element.uri) { idx, track in
                                VStack(spacing: 0) {
                                    TrackRowView(track: track, indexNumber: idx + 1, showArtwork: false) {
                                        player.play(track: track, inQueue: tracks, contextName: album?.name ?? initialTitle)
                                    }
                                    .padding(.vertical, 8)

                                    if idx < tracks.count - 1 {
                                        Divider()
                                            .overlay(Color.white.opacity(0.08))
                                            .padding(.leading, 34)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 96)
            }
            .ignoresSafeArea(edges: .top)

            floatingDetailTopBar(onReload: { Task { await loadAlbum() } })
        }
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadAlbum() }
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

// MARK: - Artist Detail View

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
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    ZStack(alignment: .bottomLeading) {
                        ArtworkImage(url: data?.headerImageURL ?? data?.artist.imageURL ?? initialImage, cornerRadius: 0)
                            .frame(height: 290)
                        LinearGradient(
                            colors: [.black.opacity(0.25), .clear, theme.background.opacity(0.88), theme.background],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(data?.artist.name ?? initialName)
                                    .font(.system(size: 32, weight: .heavy))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                if let listeners = data?.artist.monthlyListeners {
                                    Text("\(Self.formatCount(listeners)) monthly listeners")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.72))
                                }
                            }
                            Spacer()
                            Button {
                                guard let tracks = data?.topTracks, let first = tracks.first else { return }
                                player.play(track: first, inQueue: tracks, contextName: data?.artist.name ?? initialName)
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.title3.bold())
                                    .foregroundStyle(.black)
                                    .frame(width: 50, height: 50)
                                    .background(Color.white, in: Circle())
                                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(18)
                    }

                    if isLoading && data == nil {
                        HStack { Spacer(); ProgressView().tint(theme.accent); Spacer() }.padding(.vertical, 36)
                    } else if let data {
                        if !data.topTracks.isEmpty {
                            Text("Top Songs")
                                .font(.title3.bold())
                                .foregroundStyle(theme.text)
                                .padding(.horizontal, 16)

                            LazyVStack(spacing: 0) {
                                ForEach(Array(data.topTracks.enumerated()), id: \.element.uri) { idx, track in
                                    VStack(spacing: 0) {
                                        TrackRowView(track: track, indexNumber: idx + 1) {
                                            player.play(track: track, inQueue: data.topTracks, contextName: data.artist.name)
                                        }
                                        .padding(.vertical, 7)

                                        if idx < data.topTracks.count - 1 {
                                            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 78)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }

                        if !data.popularReleases.isEmpty {
                            Text("Albums & Singles")
                                .font(.title3.bold())
                                .foregroundStyle(theme.text)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 14) {
                                    ForEach(data.popularReleases) { album in
                                        Button {
                                            navPath.append(DetailDestination.album(uri: album.uri, title: album.name, coverURL: album.coverURL))
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkImage(url: album.coverURL, cornerRadius: 12)
                                                    .frame(width: 148, height: 148)
                                                Text(album.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(theme.text)
                                                    .lineLimit(1)
                                                Text(album.releaseDate?.prefix(4).description ?? album.type)
                                                    .font(.caption)
                                                    .foregroundStyle(theme.muted)
                                            }
                                            .frame(width: 148)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
                .padding(.bottom, 96)
            }
            .ignoresSafeArea(edges: .top)

            floatingDetailTopBar(onReload: nil)
        }
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            isLoading = true
            data = try? await app.spotify.artistPage(uri: artistUri)
            isLoading = false
        }
    }

    private static func formatCount(_ n: Int64) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}

// MARK: - Shared Apple Music Editorial Chrome Helpers

private struct FloatingDetailTopBarView: View {
    @Environment(\.dismiss) private var dismiss
    let onReload: (() -> Void)?

    var body: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .reveraGlassCircle(interactive: true)
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            }
            .buttonStyle(.plain)

            Spacer()

            if let onReload {
                Menu {
                    Button(action: onReload) {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .reveraGlassCircle(interactive: true)
                        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

private extension View {
    func floatingDetailTopBar(onReload: (() -> Void)?) -> some View {
        FloatingDetailTopBarView(onReload: onReload)
    }

    /// Ambient blurred color mesh behind Playlist / Album header (strictly bounded with Color.clear.overlay so it never overflows width!).
    @ViewBuilder
    func ambientHeaderBackdrop(url: URL?) -> some View {
        Color.clear
            .overlay {
                if let url {
                    AsyncImage(url: url) { phase in
                        if case .success(let img) = phase {
                            img.resizable()
                                .scaledToFill()
                                .blur(radius: 58)
                                .scaleEffect(1.25)
                                .opacity(0.72)
                        }
                    }
                }
            }
            .overlay {
                LinearGradient(
                    colors: [
                        .black.opacity(0.20),
                        .black.opacity(0.35),
                        Color(hex: "#121212").opacity(0.92),
                        Color(hex: "#121212")
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()
    }

    func appleMusicEditorialActions(
        onShuffle: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onReload: @escaping () -> Void
    ) -> some View {
        ReveraGlassGroup(spacing: 16) {
            HStack(spacing: 16) {
                Button(action: onShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)

                Button(action: onPlay) {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .bold))
                        Text("Play")
                            .font(.system(size: 16, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .frame(width: 154, height: 46)
                    .background(Color.white, in: Capsule())
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                }
                .buttonStyle(.plain)

                Menu {
                    Button(action: onPlay) { Label("Play from Start", systemImage: "play") }
                    Button(action: onShuffle) { Label("Shuffle All", systemImage: "shuffle") }
                    Button(action: onReload) { Label("Refresh List", systemImage: "arrow.clockwise") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .reveraGlassCircle(interactive: true)
                }
            }
        }
    }
}

// MARK: - Downloaded Songs Manager View (Offline Playback & Storage Management)

public struct DownloadsDetailView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Binding var navPath: NavigationPath

    @State private var confirmClearAll: Bool = false

    public init(navPath: Binding<NavigationPath>) {
        self._navPath = navPath
    }

    private var totalMBString: String {
        String(format: "%.1f MB", Double(player.totalDownloadedBytes) / 1_048_576.0)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [Color(hex: "#0F9B8E").opacity(0.45), theme.background],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 360)

                        VStack(spacing: 12) {
                            Spacer().frame(height: 52)

                            LinearGradient(
                                colors: [Color(hex: "#0F9B8E"), Color(hex: "#1DB954")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .overlay(
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 64, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .frame(width: 196, height: 196)
                            .shadow(color: .black.opacity(0.42), radius: 20, y: 10)

                            VStack(spacing: 4) {
                                Text("Downloads")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundStyle(.white)
                                Text("On This iPhone")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                                Text("\(player.downloadedTracks.count) SONGS · \(totalMBString) · OFFLINE")
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(.white.opacity(0.58))
                            }

                            if !player.downloadedTracks.isEmpty {
                                let allTracks = player.downloadedTracks.map(\.track)
                                ReveraGlassGroup(spacing: 16) {
                                    HStack(spacing: 16) {
                                        Button {
                                            guard let pick = allTracks.randomElement() else { return }
                                            player.shuffle = true
                                            player.play(track: pick, inQueue: allTracks, contextName: "Downloads")
                                        } label: {
                                            Image(systemName: "shuffle")
                                                .font(.system(size: 16, weight: .bold))
                                                .foregroundStyle(.white)
                                                .frame(width: 46, height: 46)
                                                .reveraGlassCircle(interactive: true)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            guard let first = allTracks.first else { return }
                                            player.shuffle = false
                                            player.play(track: first, inQueue: allTracks, contextName: "Downloads")
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: "play.fill")
                                                    .font(.system(size: 15, weight: .bold))
                                                Text("Play")
                                                    .font(.system(size: 16, weight: .bold))
                                            }
                                            .foregroundStyle(.black)
                                            .frame(width: 154, height: 46)
                                            .background(Color.white, in: Capsule())
                                            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            confirmClearAll = true
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 15, weight: .bold))
                                                .foregroundStyle(.red.opacity(0.92))
                                                .frame(width: 46, height: 46)
                                                .reveraGlassCircle(interactive: true)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .padding(.bottom, 18)
                    }

                    if player.downloadedTracks.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 40))
                                .foregroundStyle(theme.muted)
                            Text("Chưa có nhạc tải xuống")
                                .font(.headline)
                                .foregroundStyle(theme.text)
                            Text("Mở menu ••• trên màn hình phát nhạc hoặc ở bất kỳ bài hát nào rồi chọn Download Song để lưu nghe offline.")
                                .font(.subheadline)
                                .foregroundStyle(theme.muted)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }
                        .padding(.vertical, 48)
                    } else {
                        let allTracks = player.downloadedTracks.map(\.track)
                        LazyVStack(spacing: 0) {
                            ForEach(player.downloadedTracks) { item in
                                VStack(spacing: 0) {
                                    HStack(spacing: 12) {
                                        ArtworkImage(url: item.track.coverURL, cornerRadius: 7)
                                            .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.track.name)
                                                .font(.subheadline.weight(player.currentTrack?.uri == item.track.uri ? .semibold : .medium))
                                                .foregroundStyle(player.currentTrack?.uri == item.track.uri ? theme.accent : theme.text)
                                                .lineLimit(1)
                                            Text("\(item.track.artistDisplay) · \(item.formatLabel) · \(item.formattedSize)")
                                                .font(.caption)
                                                .foregroundStyle(theme.muted)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Menu {
                                            Button { player.playNext(item.track) } label: {
                                                Label("Play Next", systemImage: "text.insert")
                                            }
                                            if let artist = item.track.artists.first, !artist.uri.isEmpty {
                                                Button {
                                                    app.navigate(to: .artist(uri: artist.uri, name: artist.name, imageURL: item.track.coverURL))
                                                } label: {
                                                    Label("Go to Artist", systemImage: "person.wave.2")
                                                }
                                            }
                                            if let album = item.track.album, !album.uri.isEmpty {
                                                Button {
                                                    app.navigate(to: .album(uri: album.uri, title: album.name, coverURL: album.coverURL ?? item.track.coverURL))
                                                } label: {
                                                    Label("Go to Album", systemImage: "square.stack")
                                                }
                                            }
                                            Divider()
                                            Button(role: .destructive) {
                                                player.deleteDownload(trackId: item.track.spotifyId)
                                            } label: {
                                                Label("Delete from Device", systemImage: "trash")
                                            }
                                        } label: {
                                            Image(systemName: "ellipsis")
                                                .foregroundStyle(theme.muted)
                                                .frame(width: 32, height: 32)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        player.play(track: item.track, inQueue: allTracks, contextName: "Downloads")
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)

                                    Divider()
                                        .overlay(Color.white.opacity(0.08))
                                        .padding(.leading, 76)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.bottom, 120)
            }

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)

                Spacer()

                Button { player.refreshDownloadedTrackIds() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { player.refreshDownloadedTrackIds() }
        .alert("Xóa toàn bộ nhạc tải xuống?", isPresented: $confirmClearAll) {
            Button("Hủy", role: .cancel) {}
            Button("Xóa tất cả", role: .destructive) { player.deleteAllDownloads() }
        } message: {
            Text("Sẽ xóa \(player.downloadedTracks.count) bài hát (\(totalMBString)) khỏi máy iPhone.")
        }
    }
}
