// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import UIKit
import WebKit

public struct SpotifyLoginSheet: View {
    @EnvironmentObject var auth: SpotifyAuthManager
    @EnvironmentObject var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Int = 0 // 0 = WebView login, 1 = sp_dc cookie
    @State private var spDcInput: String = ""
    @State private var errorMessage: String?
    @State private var isSubmittingCookie: Bool = false

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Sign-in method", selection: $mode) {
                    Text("Spotify Login").tag(0)
                    Text("sp_dc Cookie").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if mode == 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(Color(hex: "#1DB954"))
                        Text("Tài khoản Google: nhập thẳng Gmail vào ô Email (Spotify sẽ gửi mã 6 số về Gmail), không bấm 'Tiếp tục bằng Google'.")
                            .font(.caption2)
                            .foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)

                    SpotifyWebLoginRepresentable(auth: auth)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Paste your `sp_dc` cookie from open.spotify.com to sign in immediately.")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                        SecureField("sp_dc value", text: $spDcInput)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        Button {
                            isSubmittingCookie = true
                            errorMessage = nil
                            Task {
                                do {
                                    _ = try await auth.signInWithSpDcCookie(spDcInput)
                                    dismiss()
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                                isSubmittingCookie = false
                            }
                        } label: {
                            HStack {
                                if isSubmittingCookie { ProgressView().tint(.black) }
                                Text("Connect Account").fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(hex: "#1DB954"))
                            .foregroundStyle(.black)
                            .clipShape(Capsule())
                        }
                        .disabled(spDcInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmittingCookie)
                        Spacer()
                    }
                    .padding()
                }
            }
            .background(theme.background)
            .navigationTitle("Sign in to Spotify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct SpotifyWebLoginRepresentable: UIViewRepresentable {
    let auth: SpotifyAuthManager

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: auth.makeLoginWebViewConfiguration())
        webView.customUserAgent = SpotifyAuthManager.desktopUserAgent
        if let url = URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
