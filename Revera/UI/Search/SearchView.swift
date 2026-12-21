// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

public struct SearchView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Binding var navPath: NavigationPath

    @State private var query: String = ""
    @State private var results: SearchResults?
    @State private var isSearching: Bool = false
    @State private var selectedScope: Int = 0 // 0 All, 1 Tracks, 2 Playlists, 3 Albums, 4 Artists
    @State private var searchTask: Task<Void, Never>?

    public var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Search")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(theme.text)

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.muted)
                    TextField("Songs, playlists, artists, albums...", text: $query)
                        .foregroundStyle(theme.text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .onSubmit { triggerSearch(immediate: true) }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            results = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(theme.muted)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                if results != nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([(0, "All"), (1, "Songs"), (2, "Playlists"), (3, "Albums"), (4, "Artists")], id: \.0) { idx, label in
                                Button { selectedScope = idx } label: {
                                    Text(label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selectedScope == idx ? .black : theme.text)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(selectedScope == idx ? theme.accent : theme.surface)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if isSearching {
                Spacer()
                ProgressView().tint(theme.accent)
                Spacer()
            } else if let res = results {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if (selectedScope == 0 || selectedScope == 1), !res.tracks.isEmpty {
                            sectionTitle("Songs")
                            ForEach(res.tracks.prefix(selectedScope == 0 ? 6 : 20)) { track in
                                TrackRowView(track: track) {
                                    player.play(track: track, inQueue: res.tracks, contextName: "Search: \(query)")
                                }
                            }
                        }
                        if (selectedScope == 0 || selectedScope == 2), !res.playlists.isEmpty {
                            sectionTitle("Playlists")
                            ForEach(res.playlists.prefix(selectedScope == 0 ? 5 : 20)) { pl in
                                Button {
                                    navPath.append(DetailDestination.playlist(uri: pl.uri, title: pl.name, coverURL: pl.coverURL))
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImage(url: pl.coverURL, cornerRadius: 6).frame(width: 50, height: 50)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(pl.name).font(.subheadline.weight(.medium)).foregroundStyle(theme.text).lineLimit(1)
                                            Text(pl.owner ?? "Playlist").font(.caption).foregroundStyle(theme.muted).lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if (selectedScope == 0 || selectedScope == 3), !res.albums.isEmpty {
                            sectionTitle("Albums")
                            ForEach(res.albums.prefix(selectedScope == 0 ? 5 : 20)) { al in
                                Button {
                                    navPath.append(DetailDestination.album(uri: al.uri, title: al.name, coverURL: al.coverURL))
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImage(url: al.coverURL, cornerRadius: 6).frame(width: 50, height: 50)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(al.name).font(.subheadline.weight(.medium)).foregroundStyle(theme.text).lineLimit(1)
                                            Text(al.artistDisplay).font(.caption).foregroundStyle(theme.muted).lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if (selectedScope == 0 || selectedScope == 4), !res.artists.isEmpty {
                            sectionTitle("Artists")
                            ForEach(res.artists.prefix(selectedScope == 0 ? 5 : 20)) { ar in
                                Button {
                                    navPath.append(DetailDestination.artist(uri: ar.uri, name: ar.name, imageURL: ar.imageURL))
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImage(url: ar.imageURL, cornerRadius: 25, fallbackIcon: "person.fill").frame(width: 50, height: 50)
                                        Text(ar.name).font(.subheadline.weight(.medium)).foregroundStyle(theme.text).lineLimit(1)
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 165)
                }
            } else {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(theme.muted.opacity(0.6))
                    Text("Search Spotify catalog")
                        .font(.subheadline)
                        .foregroundStyle(theme.muted)
                }
                Spacer()
            }
        }
        .background(theme.background.ignoresSafeArea())
        .onChange(of: query) { _ in triggerSearch(immediate: false) }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(theme.text)
            .padding(.top, 4)
    }

    private func triggerSearch(immediate: Bool) {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { results = nil; isSearching = false; return }
        searchTask = Task {
            if !immediate { try? await Task.sleep(nanoseconds: 350_000_000) }
            guard !Task.isCancelled else { return }
            isSearching = true
            if let r = try? await app.spotify.searchAll(query: q) {
                if !Task.isCancelled { results = r }
            }
            isSearching = false
        }
    }
}
