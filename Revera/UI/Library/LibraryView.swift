// SPDX-License-Identifier: GPL-3.0-only
// Native Apple NavigationStack + Liquid Glass Library View.

import SwiftUI

public struct LibraryView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @Binding var navPath: NavigationPath

    @State private var selectedFilter: String? = nil

    private let filters: [(label: String, id: String?)] = [
        ("All", nil),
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
                                    Task { await app.loadLibrary(filter: f.id) }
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
                        .padding(8)
                        .reveraGlassCard(cornerRadius: 14, interactive: true)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if let err = app.libraryError, app.libraryItems.isEmpty {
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
            .padding(.bottom, 136)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 34, height: 34)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .refreshable { await app.loadLibrary(filter: selectedFilter) }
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
