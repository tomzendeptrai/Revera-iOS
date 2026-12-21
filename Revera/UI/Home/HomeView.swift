// SPDX-License-Identifier: GPL-3.0-only
// Matches Revera's Immersive Home (immersive-home.jpg) and Classic Home (home.jpg) layouts.

import SwiftUI

public struct HomeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @Binding var navPath: NavigationPath

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                headerRow
                filterChipsRow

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
            .padding(.top, 8)
            .padding(.bottom, 165) // clearance for floating miniplayer + tab bar
        }
        .background(theme.background.ignoresSafeArea())
        .refreshable {
            await app.loadHome(facet: app.selectedHomeFacet)
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var headerRow: some View {
        HStack {
            if theme.lookMode == .immersive {
                Text(app.homeFeed?.greeting ?? "Welcome")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(theme.text)
                Spacer()
                profileMenuButton
            } else {
                profileMenuButton
                Text(app.homeFeed?.greeting ?? "Home")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(theme.text)
                Spacer()
                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .foregroundStyle(theme.text)
                }
            }
        }
    }

    private var profileMenuButton: some View {
        Button { app.showSettings = true } label: {
            if let avatar = app.profile?.avatarURL, let url = URL(string: avatar) {
                AsyncImage(url: url) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Circle().fill(theme.surface)
                }
                .frame(width: 34, height: 34)
                .clipShape(Circle())
            } else {
                ZStack {
                    Circle().fill(theme.surface)
                    Text(String((app.profile?.displayName.first ?? "R")).uppercased())
                        .font(.subheadline.bold())
                        .foregroundStyle(theme.text)
                }
                .frame(width: 34, height: 34)
            }
        }
    }

    private var filterChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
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

    private func chipButton(label: String, facet: String) -> some View {
        let selected = app.selectedHomeFacet == facet
        let activeFill = theme.lookMode == .immersive ? Color.white : theme.accent
        return Button {
            Task { await app.loadHome(facet: facet) }
        } label: {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(selected ? .black : theme.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? activeFill : theme.surface)
                .clipShape(Capsule())
        }
    }

    private func shortcutsGrid(_ cards: [MediaCard]) -> some View {
        let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return LazyVGrid(columns: cols, spacing: 8) {
            ForEach(cards.prefix(8)) { card in
                Button { openCard(card) } label: {
                    HStack(spacing: 10) {
                        if card.kind == .likedSongs {
                            LikedSongsTileArt(cornerRadius: theme.lookMode == .immersive ? 10 : 4)
                                .frame(width: 54, height: 54)
                        } else {
                            ArtworkImage(url: card.coverURL, cornerRadius: theme.lookMode == .immersive ? 10 : 4)
                                .frame(width: 54, height: 54)
                        }
                        Text(card.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                    }
                    .frame(height: 54)
                    .background(theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: theme.lookMode == .immersive ? 10 : 5, style: .continuous))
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

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(shelf.items) { card in
                        Button { openCard(card) } label: {
                            if theme.lookMode == .immersive {
                                immersiveCard(card)
                            } else {
                                classicCard(card)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func immersiveCard(_ card: MediaCard) -> some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkImage(url: card.coverURL, cornerRadius: 16)
                .frame(width: 210, height: 245)
            LinearGradient(
                colors: [.clear, .black.opacity(0.25), .black.opacity(0.85)],
                startPoint: .top,
                endPoint: .bottom
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let sub = card.subtitle {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            .padding(12)
        }
        .frame(width: 210, height: 245)
    }

    private func classicCard(_ card: MediaCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if card.kind == .artist {
                ArtworkImage(url: card.coverURL, cornerRadius: 76)
                    .frame(width: 152, height: 152)
            } else {
                ArtworkImage(url: card.coverURL, cornerRadius: 8)
                    .frame(width: 152, height: 152)
            }
            Text(card.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text)
                .lineLimit(1)
            if let sub = card.subtitle {
                Text(sub)
                    .font(.caption)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }
        }
        .frame(width: 152)
    }

    private func openCard(_ card: MediaCard) {
        if let dest = app.destination(for: card) {
            navPath.append(dest)
        }
    }
}
