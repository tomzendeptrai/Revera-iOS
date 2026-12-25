# Revera for iOS (v1.4.1)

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
- **Lời bài hát từng từ chuẩn Apple Music (60fps Word-by-Word Karaoke)**: Hiệu ứng quét mượt từng âm tiết ở 60fps với làm mờ chiều sâu (depth-of-field blur), hiển thị trực tiếp 2 dòng lời chạy theo thời gian thực ngay trên màn hình phát chính và trên màn hình Home mà không cần bấm mở tab lời; giữ đủ 9 nguồn lời của Revera.
- **Đo Bitrate trực tiếp (`kbps`) & Vuốt xuống để đóng (Apple Music Sheet)**: Đo chính xác bitrate luồng nhạc (`1,632 kbps`, `821 kbps`, ...) từ `Content-Range`, file FLAC remux và `AVPlayerItemAccessLog`; thanh tua & âm lượng dạng viên thuốc chuẩn Apple Music.
- **Nguồn Lossless hoạt động sẵn (Qobuz 24-bit FLAC, Tidal Hi-Res FLAC & YouTube Full-Track HLS)**: Phát trọn 100% bài không bị ngắt ở 1 phút.

## Build file `.ipa` qua GitHub Actions

1. Push code lên nhánh `main` — workflow **Build Revera iOS IPA** trên runner `macos-26` (Xcode 26 / iOS 26 SDK) tự chạy `xcodegen` và `xcodebuild`.
2. Tải Artifact **`Revera-iOS-IPA`** hoặc tải từ **GitHub Releases** để lấy **`Revera-1.4.1-iOS-unsigned.ipa`**.
3. Cài đặt lên iPhone/iPad bằng **AltStore**, **SideStore**, **Sideloadly**, hoặc **TrollStore**.

## License & Credits

- Licensed under **GNU General Public License v3.0** ([`LICENSE`](LICENSE)).
- Based on **Revera** (<https://github.com/caruno-git/Revera>), **Myspoti** (<https://github.com/kota-zo/myspoti>), and Mornye audio providers (LGPL-3.0).
