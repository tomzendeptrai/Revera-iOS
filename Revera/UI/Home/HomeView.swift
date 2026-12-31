// SPDX-License-Identifier: GPL-3.0-only
// Native Apple Music-inspired Home View: clean 1:1 square artwork cards (zero overflow, zero double-title overlap),
// live Home lyrics banner, and scroll-driven tab bar / mini-player auto-minimize.

import SwiftUI

public struct HomeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @Binding var navPath: NavigationPath

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                filterChipsRow

                HomeLiveLyricsBanner()

                if app.isLoadingHome && app.homeFeed == nil {
                    HStack {
                        Spacer()
                        ProgressView().tint(theme.accent)
                        Spacer()
                    }
                    .padding(.vertical, 60)
                } else if let err = app.homeError, app.homeFeed == nil {
                    VStack(spacing: 12) {
                        Text(err).font(.subheadline).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                        Button("Retry") { Task { await app.loadHome(facet: app.selectedHomeFacet) } }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if let feed = app.homeFeed {
                    if !feed.shortcuts.isEmpty {
                        shortcutsGrid(feed.shortcuts)
                    }
                    ForEach(feed.shelves) { shelf in
                        shelfSection(shelf)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 92)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(app.homeFeed?.greeting ?? "Home")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await app.refreshAllSpotifyMetadata() }
                } label: {
                    if app.isRefreshingMetadata {
                        ProgressView().controlSize(.small).tint(theme.accent)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                }
                .disabled(app.isRefreshingMetadata)
                .accessibilityLabel("Refresh Spotify Metadata")

                Button { app.showSettings = true } label: {
                    if let avatar = app.profile?.avatarURL, let url = URL(string: avatar) {
                        ArtworkImage(url: url, cornerRadius: 16, fallbackIcon: "person.fill")
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "gearshape.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 34, height: 34)
                            .reveraGlassCircle(interactive: true)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .refreshable {
            await app.refreshAllSpotifyMetadata()
        }
    }

    private var filterChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            ReveraGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    chipButton(label: "All", facet: "")
                    if let chips = app.homeFeed?.chips, !chips.isEmpty {
                        ForEach(chips) { chip in
                            chipButton(label: chip.label, facet: chip.id)
                        }
                    } else {
                        chipButton(label: "Music", facet: "music-chip")
                        chipButton(label: "Podcasts", facet: "podcasts-chip")
                    }
                }
            }
        }
    }

    private func chipButton(label: String, facet: String) -> some View {
        let selected = app.selectedHomeFacet == facet
        return Button {
            Task { await app.loadHome(facet: facet) }
        } label: {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? .black : theme.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? (theme.lookMode == .immersive ? Color.white : theme.accent) : Color.clear, in: Capsule())
                .modifier(UnselectedGlassModifier(isSelected: selected))
        }
        .buttonStyle(.plain)
    }

    private func shortcutsGrid(_ cards: [MediaCard]) -> some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: cols, spacing: 10) {
            ForEach(cards.prefix(8)) { card in
                Button { openCard(card) } label: {
                    HStack(spacing: 10) {
                        if card.kind == .likedSongs {
                            LikedSongsTileArt(cornerRadius: 8)
                                .frame(width: 52, height: 52)
                        } else {
                            ArtworkImage(url: card.coverURL, cornerRadius: 8)
                                .frame(width: 52, height: 52)
                        }
                        Text(card.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                    }
                    .frame(height: 52)
                    .background(theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func shelfSection(_ shelf: HomeShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shelf.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(theme.text)
                .lineLimit(1)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(shelf.items) { card in
                        Button { openCard(card) } label: {
                            appleMusicMediaCard(card)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Clean 1:1 square artwork + typography underneath (Apple Music style — never crops Spotify Radio covers or overlaps baked-in titles!).
    private func appleMusicMediaCard(_ card: MediaCard) -> some View {
        let size: CGFloat = 158
        let isArtist = card.kind == .artist
        return VStack(alignment: isArtist ? .center : .leading, spacing: 7) {
            ArtworkImage(
                url: card.coverURL,
                cornerRadius: isArtist ? (size / 2) : 14,
                fallbackIcon: isArtist ? "person.fill" : "music.note"
            )
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)

            VStack(alignment: isArtist ? .center : .leading, spacing: 2) {
                Text(card.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                if let sub = card.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }
            .frame(width: size, alignment: isArtist ? .center : .leading)
        }
        .frame(width: size)
    }

    private func openCard(_ card: MediaCard) {
        if let dest = app.destination(for: card) {
            navPath.append(dest)
        }
    }
}

private struct UnselectedGlassModifier: ViewModifier {
    let isSelected: Bool
    func body(content: Content) -> some View {
        if isSelected {
            content
        } else {
            content.reveraGlassCapsule(interactive: true)
        }
    }
}
