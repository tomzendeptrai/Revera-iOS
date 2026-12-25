# Revera for iOS (v1.2.0)

Native SwiftUI iOS port of [Revera](https://github.com/caruno-git/Revera) (derived from [Myspoti](https://github.com/kota-zo/myspoti)), licensed under **GNU GPL v3.0** (see [`LICENSE`](LICENSE)).

## Tính năng chính / Key Features

- **100% Native Apple UI & iOS 26 Liquid Glass**: Sử dụng hoàn toàn `TabView`, `Tab(..., role: .search)`, `.tabBarMinimizeBehavior(.onScrollDown)`, `.tabViewBottomAccessory` (mini-player nổi tự co gọn như Apple Music), `.searchable`, `GlassEffectContainer`, và `.glassEffect()` trên iOS 26+, cùng fallback native Material mượt mà trên iOS 16–18.
- **Đăng nhập Spotify & Lấy nhạc ổn định**: Đăng nhập qua `WKWebView` hoặc cookie `sp_dc`. Đồng bộ Home, Liked Songs, Playlist, Album, Nghệ sĩ và Tìm kiếm qua Spotify Pathfinder GraphQL (`gql-ops.json`) có tự động dự phòng **Spotify Web API v1** khi GraphQL hash thay đổi.
- **Nguồn âm thanh Lossless tích hợp trực tiếp vào Native (không cần JS Extension)**:
  - **Tidal Lossless (24-bit / 192 kHz FLAC & DASH-FLAC)**: Hỗ trợ đăng nhập tài khoản Tidal Device OAuth ngay trong Cài đặt, hoặc kết nối server `hifi-api` tuỳ chỉnh, kèm native `DashFlacRemuxer`.
  - **Qobuz Lossless (24-bit / 192 kHz FLAC)**: Đăng nhập Qobuz trực tiếp (chữ ký MD5 chuẩn API) hoặc server `qobuz-rest-api` tuỳ chỉnh.
  - **Amazon Music Lossless (Ultra HD / HD FLAC)**: Hỗ trợ kết nối endpoint tương thích Mornye.
  - **YouTube Music (Ad-Free) dự phòng tích hợp sẵn**: Phát trực tiếp `audio/mp4` + HLS dự phòng qua `AVPlayer` không qua proxy cục bộ, chạy ngay không cần cấu hình thêm.
- **Cover động (Animated Covers)**: Hỗ trợ **Spotify Canvas** và **Apple Music Motion Artwork**.
- **Lời bài hát đồng bộ từng từ (Word-by-Word Karaoke Lyrics)**: Giữ đủ 9 nguồn của Revera — Spotify Color-Lyrics, AMLL TTML DB, BetterLyrics, LyricsPlus, lrc.red, Kugou (KRC), NetEase (YRC/LRC), LRCLIB và Genius.

## Build file `.ipa` qua GitHub Actions

1. Push code lên nhánh `main` — workflow **Build Revera iOS IPA** trên runner `macos-26` (Xcode 26 / iOS 26 SDK) tự chạy `xcodegen` và `xcodebuild`.
2. Tải Artifact **`Revera-iOS-IPA`** hoặc tải từ **GitHub Releases** để lấy **`Revera-1.2.0-iOS-unsigned.ipa`**.
3. Cài đặt lên iPhone/iPad bằng **AltStore**, **SideStore**, **Sideloadly**, hoặc **TrollStore**.

## License & Credits

- Licensed under **GNU General Public License v3.0** ([`LICENSE`](LICENSE)).
- Based on **Revera** (<https://github.com/caruno-git/Revera>), **Myspoti** (<https://github.com/kota-zo/myspoti>), and Mornye audio providers (LGPL-3.0).
