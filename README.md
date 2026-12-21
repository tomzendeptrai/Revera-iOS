# Revera for iOS (v1.1.0)

Native SwiftUI iOS port of [Revera](https://github.com/caruno-git/Revera) (derived from [Myspoti](https://github.com/kota-zo/myspoti)), licensed under **GNU GPL v3.0** (see [`LICENSE`](LICENSE)).

## Tính năng chính / Key Features

- **Đăng nhập Spotify & Playlists**: Đăng nhập trực tiếp qua WebView (`accounts.spotify.com` / `open.spotify.com`) hoặc dán cookie `sp_dc`. Đồng bộ Home, Liked Songs, toàn bộ Playlist, Album, Nghệ sĩ và Tìm kiếm qua Spotify Pathfinder GraphQL (`gql-ops.json` chuẩn của Revera v1.1.0).
- **Âm thanh không quảng cáo (Ad-Free)**: Tự động ưu tiên nguồn từ Extension Lossless đang bật; nếu chưa cài hoặc bài hát không có trên extension, tự động phát nguồn âm thanh YouTube Music / InnerTube sạch, không quảng cáo, hỗ trợ chạy nền và điều khiển màn hình khóa.
- **Hỗ trợ Extension Lossless chuẩn Revera (`myspoti` API v1 trên JavaScriptCore)**:
  - Cài extension từ kho `index.json`, link `.zip` hoặc nhập file `.zip` từ ứng dụng Tệp (Files).
  - Hỗ trợ phát trực tiếp **FLAC 16-bit / 24-bit Hi-Res**, custom HTTP headers, **MPEG-DASH fMP4-FLAC (`dash-flac`)**, giải mã **`blowfish-cbc-pattern`**, và **`myspoti.sources.race`**.
- **Cover động (Animated Covers)**: Hỗ trợ **Spotify Canvas** (video lặp toàn màn hình) và **Apple Music Motion Artwork** (cover vuông động `.m3u8`).
- **Lời bài hát đồng bộ từng từ (Word-by-Word Karaoke Lyrics)**: Giữ đầy đủ các nguồn của Revera — **Spotify Color-Lyrics**, **AMLL TTML DB**, **BetterLyrics**, **LyricsPlus**, **lrc.red**, **Kugou (KRC)**, **NetEase Cloud Music (YRC/LRC)**, **LRCLIB**, **Genius** và **Lyrics Extensions** — kèm căn chỉnh thời gian tự động theo Spotify và bảng chọn nguồn thủ công.
- **Giao diện Revera chuẩn (Immersive & Classic)**: Chuyển đổi qua lại giữa **Immersive** (glass pill tab bar, mesh backdrop) và **Classic** (Spotify-style dark UI, lyrics card), kèm 7 bảng màu tích hợp sẵn (Default, Catppuccin Mocha, Rosé Pine, Dracula, Nord, Gruvbox, Tokyo Night) và AMOLED Black.

## Cách build và tải file `.ipa` qua GitHub Actions (không cần cài Xcode)

1. Tạo một repository mới trên GitHub (ví dụ `Revera-iOS`) và push toàn bộ thư mục `Revera-iOS` lên nhánh `main`:
   ```bash
   cd Revera-iOS
   git init
   git add .
   git commit -m "Initial Revera iOS v1.1.0"
   git branch -M main
   git remote add origin https://github.com/<USERNAME>/Revera-iOS.git
   git push -u origin main
   ```
2. Vào tab **Actions** trên GitHub → chọn workflow **Build Revera iOS IPA** (tự động chạy khi push, hoặc bấm **Run workflow**).
3. Chờ ~3–5 phút để runner `macos-15` chạy `xcodegen` và `xcodebuild`.
4. Ở cuối trang kết quả workflow, tải xuống Artifact **`Revera-iOS-IPA`** → giải nén để lấy file **`Revera-1.1.0-iOS-unsigned.ipa`**.
   - Nếu bạn push tag (ví dụ `git tag v1.1.0 && git push --tags`), file `.ipa` sẽ được tự động đính kèm vào **GitHub Releases**.
5. Cài file `.ipa` lên iPhone/iPad bằng **SideStore**, **AltStore**, **Sideloadly**, hoặc **TrollStore**.

## License & Credits

- Licensed under **GNU General Public License v3.0** ([`LICENSE`](LICENSE)).
- Based on **Revera** (<https://github.com/caruno-git/Revera>) and **Myspoti** (<https://github.com/kota-zo/myspoti>).
