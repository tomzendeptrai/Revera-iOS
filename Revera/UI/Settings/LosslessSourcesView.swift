// SPDX-License-Identifier: GPL-3.0-only
// Native Lossless Audio Sources settings: Tidal, Qobuz, Amazon Music, and built-in YouTube Music Ad-Free fallback.

import SwiftUI
import UIKit

public struct LosslessSourcesView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var lossless: LosslessSettings

    @State private var tidalPrompt: TidalDeviceAuthPrompt?
    @State private var tidalBusy: Bool = false
    @State private var qobuzEmail: String = ""
    @State private var qobuzPassword: String = ""
    @State private var qobuzBusy: Bool = false
    @State private var alertMessage: String?

    public var body: some View {
        List {
            Section("Preferred Lossless Quality") {
                Picker("Quality Tier", selection: $lossless.qualityTier) {
                    ForEach(AudioQualityTier.allCases) { tier in
                        Text(tier.label).tag(tier)
                    }
                }
            }
            .listRowBackground(Color.white.opacity(0.06))

            Section {
                ForEach(lossless.providerOrder) { kind in
                    HStack(spacing: 12) {
                        Image(systemName: kind.systemImage)
                            .foregroundStyle(theme.accent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.displayName).font(.subheadline.weight(.semibold))
                            Text(statusSummary(for: kind)).font(.caption).foregroundStyle(theme.muted)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { lossless.enabledProviders.contains(kind) },
                            set: { _ in lossless.toggle(kind) }
                        ))
                        .labelsHidden()
                        .tint(theme.accent)
                    }
                }
                .onMove(perform: lossless.moveProviders)
            } header: {
                Text("Source Priority (Drag to Reorder)")
            } footer: {
                Text("Revera prioritizes the highest-quality lossless source during the first 6 seconds. If no lossless source replies in time, playback starts immediately on YouTube Music / YouTube while continuing to search and seamlessly upgrade to lossless in the background.")
            }
            .listRowBackground(Color.white.opacity(0.06))

            // MARK: Tidal Native Section
            Section("Tidal Lossless (24-bit / 192 kHz FLAC)") {
                if let session = lossless.tidalSession {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connected: \(session.userName ?? "Tidal HiFi")")
                                .font(.subheadline.weight(.semibold))
                            Text("Region: \(session.countryCode) · Native OAuth FLAC & DASH-FLAC")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                        }
                        Spacer()
                        Button("Disconnect", role: .destructive) { lossless.tidalSession = nil }
                    }
                } else if let prompt = tidalPrompt {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Open link.tidal.com and enter code:")
                            .font(.caption).foregroundStyle(theme.muted)
                        HStack {
                            Text(prompt.userCode)
                                .font(.title2.monospaced().bold())
                                .foregroundStyle(theme.accent)
                            Spacer()
                            Button("Open Link") {
                                if let u = URL(string: prompt.verificationURL) {
                                    UIApplication.shared.open(u)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                        }
                        Text("Waiting for Tidal authorization...")
                            .font(.caption2).foregroundStyle(theme.muted)
                    }
                } else {
                    Button {
                        startTidalDeviceLogin()
                    } label: {
                        HStack {
                            if tidalBusy { ProgressView().controlSize(.small) }
                            Label("Sign in with Tidal Account", systemImage: "person.badge.key")
                        }
                        .foregroundStyle(theme.accent)
                    }
                    .disabled(tidalBusy)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Tidal HiFi API Server").font(.caption).foregroundStyle(theme.muted)
                    TextField("https://hifi-api.thevolecitor.qzz.io", text: $lossless.tidalEndpoint)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    if lossless.tidalEndpoint != LosslessSettings.defaultTidalEndpoint {
                        Button("Use Built-in Tidal Lossless Server") {
                            lossless.tidalEndpoint = LosslessSettings.defaultTidalEndpoint
                        }
                        .font(.caption)
                    }
                }
            }
            .listRowBackground(Color.white.opacity(0.06))

            // MARK: Qobuz Native Section
            Section("Qobuz Lossless (24-bit / 192 kHz FLAC)") {
                if let session = lossless.qobuzSession {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connected: \(session.email ?? "Qobuz Studio")")
                                .font(.subheadline.weight(.semibold))
                            Text("Direct Signed FLAC Streams")
                                .font(.caption).foregroundStyle(theme.muted)
                        }
                        Spacer()
                        Button("Disconnect", role: .destructive) { lossless.qobuzSession = nil }
                    }
                } else {
                    TextField("Qobuz Email", text: $qobuzEmail)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                    SecureField("Qobuz Password", text: $qobuzPassword)
                    Button {
                        signInQobuz()
                    } label: {
                        HStack {
                            if qobuzBusy { ProgressView().controlSize(.small) }
                            Text("Sign in to Qobuz")
                        }
                        .foregroundStyle(theme.accent)
                    }
                    .disabled(qobuzEmail.isEmpty || qobuzPassword.isEmpty || qobuzBusy)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Qobuz Lossless API Server").font(.caption).foregroundStyle(theme.muted)
                    TextField("https://qbz-api.fly.dev", text: $lossless.qobuzEndpoint)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    SecureField("API Key (optional)", text: $lossless.qobuzApiKey)
                    if lossless.qobuzEndpoint != LosslessSettings.defaultQobuzEndpoint {
                        Button("Use Built-in Qobuz 24-bit Server") {
                            lossless.qobuzEndpoint = LosslessSettings.defaultQobuzEndpoint
                        }
                        .font(.caption)
                    }
                }
            }
            .listRowBackground(Color.white.opacity(0.06))

            // MARK: Amazon Music Native Section
            Section("Amazon Music Lossless (Ultra HD / HD FLAC)") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Amazon Music API Server (Mornye Compatible)").font(.caption).foregroundStyle(theme.muted)
                    TextField("https://your-amazon-music-api.example.com", text: $lossless.amazonEndpoint)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    SecureField("API Key / Token (optional)", text: $lossless.amazonApiKey)
                }
            }
            .listRowBackground(Color.white.opacity(0.06))
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Lossless Audio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .alert("Lossless Audio", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func statusSummary(for kind: LosslessProviderKind) -> String {
        switch kind {
        case .tidal:
            if lossless.tidalSession != nil { return "Account connected · Native FLAC" }
            if !lossless.tidalEndpoint.isEmpty { return "Ready · Hi-Res / CD FLAC (\(URL(string: lossless.tidalEndpoint)?.host ?? "server"))" }
            return "Tap below to sign in or set server"
        case .qobuz:
            if lossless.qobuzSession != nil { return "Account connected · Native FLAC" }
            if !lossless.qobuzEndpoint.isEmpty { return "Ready · Hi-Res 24-bit FLAC (\(URL(string: lossless.qobuzEndpoint)?.host ?? "server"))" }
            return "Tap below to sign in or set server"
        case .amazonMusic:
            if !lossless.amazonEndpoint.isEmpty { return "Custom Amazon Music server configured" }
            return "Optional · Set Mornye-compatible server below"
        case .youtubeMusic:
            return "Ready · Full-Track Apple HLS (No 1-min cutoff)"
        case .youtube:
            return "Ready · YouTube Video Audio (Full-Track HLS)"
        }
    }

    private func startTidalDeviceLogin() {
        tidalBusy = true
        Task {
            do {
                let prompt = try await app.resolver.tidal.startDeviceLogin()
                tidalPrompt = prompt
                tidalBusy = false
                if let u = URL(string: prompt.verificationURL) {
                    _ = await UIApplication.shared.open(u)
                }
                for _ in 0..<45 {
                    try? await Task.sleep(nanoseconds: UInt64(prompt.intervalSeconds) * 1_000_000_000)
                    if tidalPrompt == nil { return }
                    if let session = try? await app.resolver.tidal.pollDeviceLogin(deviceCode: prompt.deviceCode) {
                        lossless.tidalSession = session
                        tidalPrompt = nil
                        await app.resolver.clearCache()
                        alertMessage = "Tidal connected successfully!"
                        return
                    }
                }
                tidalPrompt = nil
            } catch {
                tidalBusy = false
                alertMessage = error.localizedDescription
            }
        }
    }

    private func signInQobuz() {
        qobuzBusy = true
        Task {
            do {
                let session = try await app.resolver.qobuz.signIn(email: qobuzEmail, password: qobuzPassword)
                lossless.qobuzSession = session
                qobuzPassword = ""
                await app.resolver.clearCache()
                alertMessage = "Qobuz connected successfully!"
            } catch {
                alertMessage = error.localizedDescription
            }
            qobuzBusy = false
        }
    }
}
