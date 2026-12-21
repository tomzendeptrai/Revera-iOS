// SPDX-License-Identifier: GPL-3.0-only
// Exact match for Revera's Immersive floating glass chrome (immersive-home.jpg) and Classic tab bar + miniplayer (home.jpg).

import SwiftUI

public struct BottomChromeOverlay: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    public var body: some View {
        VStack(spacing: theme.lookMode == .immersive ? 10 : 0) {
            if let track = player.currentTrack {
                if theme.lookMode == .immersive {
                    immersiveMiniPlayer(track)
                } else {
                    classicMiniPlayer(track)
                }
            }
            if theme.lookMode == .immersive {
                immersiveTabBar
            } else {
                classicTabBar
            }
        }
    }

    // MARK: - Immersive Chrome (matches immersive-home.jpg)

    private func immersiveMiniPlayer(_ track: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(url: track.coverURL, cornerRadius: 8)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(track.artistDisplay)
                    if let p = player.activeStream?.providerName, player.activeStream?.providerId != nil {
                        Text("· \(p)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
            }
            Spacer()
            if player.isLoading {
                ProgressView().tint(.white).padding(.trailing, 8)
            } else {
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.7))
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        .padding(.horizontal, 16)
        .onTapGesture { app.showFullPlayer = true }
    }

    private var immersiveTabBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                immersiveTabPill(tab: .home, icon: "house.fill", label: "Home")
                immersiveTabPill(tab: .library, icon: "square.stack.fill", label: "Library")
            }
            .padding(4)
            .background(.ultraThinMaterial)
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.7))
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

            Button { app.selectedTab = .search } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(app.selectedTab == .search ? theme.accent : .white)
                    .frame(width: 58, height: 58)
                    .background(.ultraThinMaterial)
                    .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.7))
                    .clipShape(Circle())
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
    }

    private func immersiveTabPill(tab: AppTab, icon: String, label: String) -> some View {
        let active = app.selectedTab == tab
        return Button { app.selectedTab = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 18))
                Text(label).font(.caption2.weight(.medium))
            }
            .foregroundStyle(active ? theme.accent : .white.opacity(0.72))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(active ? Color.white.opacity(0.12) : Color.clear)
            .clipShape(Capsule())
        }
    }

    // MARK: - Classic Chrome (matches home.jpg)

    private func classicMiniPlayer(_ track: Track) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ArtworkImage(url: track.coverURL, cornerRadius: 5)
                    .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artistDisplay)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer()
                Button { player.toggleLikeCurrentTrack() } label: {
                    Image(systemName: player.isCurrentTrackLiked ? "checkmark.circle.fill" : "plus.circle")
                        .font(.title3)
                        .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white)
                }
                Button { player.togglePlayPause() } label: {
                    if player.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 34, height: 34)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.18)
                    Color.white.frame(width: geo.size.width * min(1, max(0, player.duration > 0 ? player.currentTime / player.duration : 0)))
                }
            }
            .frame(height: 2)
        }
        .background(Color(hex: "#1F4232"))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .onTapGesture { app.showFullPlayer = true }
    }

    private var classicTabBar: some View {
        HStack {
            classicTabButton(tab: .home, icon: "house.fill", label: "Home")
            classicTabButton(tab: .search, icon: "magnifyingglass", label: "Search")
            classicTabButton(tab: .library, icon: "books.vertical.fill", label: "Your Library")
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(
            LinearGradient(
                colors: [theme.background.opacity(0.92), theme.background],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func classicTabButton(tab: AppTab, icon: String, label: String) -> some View {
        let active = app.selectedTab == tab
        return Button { app.selectedTab = tab } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20))
                Text(label).font(.caption2)
            }
            .foregroundStyle(active ? .white : theme.muted)
            .frame(maxWidth: .infinity)
        }
    }
}
