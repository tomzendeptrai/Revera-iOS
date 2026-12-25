// SPDX-License-Identifier: GPL-3.0-only
// Native Lossless Audio source configuration (Tidal, Qobuz, Amazon Music, and built-in Ad-Free YouTube Music).

import Foundation
import Security

public enum LosslessProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case tidal
    case qobuz
    case amazonMusic
    case youtubeMusic
    case youtube

    public var id: String { rawValue }

    public var isLosslessTier: Bool {
        self == .tidal || self == .qobuz || self == .amazonMusic
    }

    public var displayName: String {
        switch self {
        case .tidal: return "Tidal"
        case .qobuz: return "Qobuz"
        case .amazonMusic: return "Amazon Music"
        case .youtubeMusic: return "YouTube Music (Ad-Free)"
        case .youtube: return "YouTube (Ad-Free)"
        }
    }

    public var subtitle: String {
        switch self {
        case .tidal: return "FLAC Hi-Res up to 24-bit / 192 kHz"
        case .qobuz: return "FLAC Hi-Res up to 24-bit / 192 kHz"
        case .amazonMusic: return "Ultra HD / HD FLAC"
        case .youtubeMusic: return "YouTube Music · Full-Track HLS / AAC"
        case .youtube: return "YouTube Video Audio · Full-Track HLS / AAC"
        }
    }

    public var systemImage: String {
        switch self {
        case .tidal: return "waveform.badge.plus"
        case .qobuz: return "hifispeaker.2.fill"
        case .amazonMusic: return "opticaldisc.fill"
        case .youtubeMusic: return "play.circle.fill"
        case .youtube: return "play.rectangle.fill"
        }
    }
}

public enum AudioQualityTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case hiRes
    case lossless
    case high

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .hiRes: return "Hi-Res Lossless (24-bit / 192 kHz)"
        case .lossless: return "CD Lossless (16-bit / 44.1 kHz)"
        case .high: return "High (AAC 256 kbps)"
        }
    }
}

public struct TidalUserSession: Codable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAtMs: Int64
    public let countryCode: String
    public let userName: String?
}

public struct QobuzUserSession: Codable, Sendable {
    public let userAuthToken: String
    public let email: String?
    public let appId: String
    public let appSecret: String
}

public struct LosslessConfigSnapshot: Sendable {
    public let order: [LosslessProviderKind]
    public let enabled: Set<LosslessProviderKind>
    public let quality: AudioQualityTier
    public let tidalSession: TidalUserSession?
    public let tidalEndpoint: String
    public let qobuzSession: QobuzUserSession?
    public let qobuzEndpoint: String
    public let qobuzApiKey: String
    public let amazonEndpoint: String
    public let amazonApiKey: String
}

@MainActor
public final class LosslessSettings: ObservableObject {
    public static let defaultQobuzEndpoint = "https://qbz-api.fly.dev"
    public static let defaultTidalEndpoint = "https://hifi-api.thevolecitor.qzz.io"

    @Published public var providerOrder: [LosslessProviderKind] {
        didSet { saveOrder() }
    }
    @Published public var enabledProviders: Set<LosslessProviderKind> {
        didSet { saveEnabled() }
    }
    @Published public var qualityTier: AudioQualityTier {
        didSet { UserDefaults.standard.set(qualityTier.rawValue, forKey: "revera.lossless.quality") }
    }

    // Native Tidal config
    @Published public var tidalSession: TidalUserSession? {
        didSet { saveKeychain(tidalSession, account: "tidal.session") }
    }
    @Published public var tidalEndpoint: String {
        didSet { UserDefaults.standard.set(tidalEndpoint, forKey: "revera.lossless.tidalEndpoint") }
    }

    // Native Qobuz config
    @Published public var qobuzSession: QobuzUserSession? {
        didSet { saveKeychain(qobuzSession, account: "qobuz.session") }
    }
    @Published public var qobuzEndpoint: String {
        didSet { UserDefaults.standard.set(qobuzEndpoint, forKey: "revera.lossless.qobuzEndpoint") }
    }
    @Published public var qobuzApiKey: String {
        didSet { UserDefaults.standard.set(qobuzApiKey, forKey: "revera.lossless.qobuzApiKey") }
    }

    // Native Amazon Music config
    @Published public var amazonEndpoint: String {
        didSet { UserDefaults.standard.set(amazonEndpoint, forKey: "revera.lossless.amazonEndpoint") }
    }
    @Published public var amazonApiKey: String {
        didSet { UserDefaults.standard.set(amazonApiKey, forKey: "revera.lossless.amazonApiKey") }
    }

    public init() {
        let migratedV13 = UserDefaults.standard.bool(forKey: "revera.lossless.v13Migrated")

        if migratedV13, let rawOrder = UserDefaults.standard.stringArray(forKey: "revera.lossless.order") {
            let parsed = rawOrder.compactMap(LosslessProviderKind.init(rawValue:))
            let missing = LosslessProviderKind.allCases.filter { !parsed.contains($0) }
            self.providerOrder = parsed + missing
        } else {
            // Qobuz direct FLAC first (<250ms start), then Tidal Hi-Res FLAC, Amazon Music, YouTube Music, and YouTube.
            self.providerOrder = [.qobuz, .tidal, .amazonMusic, .youtubeMusic, .youtube]
        }

        if let rawEnabled = UserDefaults.standard.stringArray(forKey: "revera.lossless.enabled") {
            var parsed = Set(rawEnabled.compactMap(LosslessProviderKind.init(rawValue:)))
            if !UserDefaults.standard.bool(forKey: "revera.lossless.v152YouTubeEnabled") {
                parsed.insert(.youtube)
                UserDefaults.standard.set(true, forKey: "revera.lossless.v152YouTubeEnabled")
                UserDefaults.standard.set(parsed.map(\.rawValue), forKey: "revera.lossless.enabled")
            }
            self.enabledProviders = parsed.isEmpty ? Set(LosslessProviderKind.allCases) : parsed
        } else {
            self.enabledProviders = Set(LosslessProviderKind.allCases)
            UserDefaults.standard.set(true, forKey: "revera.lossless.v152YouTubeEnabled")
        }

        let rawQ = UserDefaults.standard.string(forKey: "revera.lossless.quality") ?? AudioQualityTier.hiRes.rawValue
        self.qualityTier = AudioQualityTier(rawValue: rawQ) ?? .hiRes

        let savedTidal = (UserDefaults.standard.string(forKey: "revera.lossless.tidalEndpoint") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let savedQobuz = (UserDefaults.standard.string(forKey: "revera.lossless.qobuzEndpoint") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.tidalEndpoint = savedTidal.isEmpty ? Self.defaultTidalEndpoint : savedTidal
        self.qobuzEndpoint = savedQobuz.isEmpty ? Self.defaultQobuzEndpoint : savedQobuz
        self.qobuzApiKey = UserDefaults.standard.string(forKey: "revera.lossless.qobuzApiKey") ?? ""
        self.amazonEndpoint = UserDefaults.standard.string(forKey: "revera.lossless.amazonEndpoint") ?? ""
        self.amazonApiKey = UserDefaults.standard.string(forKey: "revera.lossless.amazonApiKey") ?? ""

        self.tidalSession = Self.loadKeychain(TidalUserSession.self, account: "tidal.session")
        self.qobuzSession = Self.loadKeychain(QobuzUserSession.self, account: "qobuz.session")

        if !migratedV13 {
            UserDefaults.standard.set(true, forKey: "revera.lossless.v13Migrated")
            saveOrder()
            UserDefaults.standard.set(self.tidalEndpoint, forKey: "revera.lossless.tidalEndpoint")
            UserDefaults.standard.set(self.qobuzEndpoint, forKey: "revera.lossless.qobuzEndpoint")
        }
    }

    public func snapshot() -> LosslessConfigSnapshot {
        LosslessConfigSnapshot(
            order: providerOrder,
            enabled: enabledProviders,
            quality: qualityTier,
            tidalSession: tidalSession,
            tidalEndpoint: tidalEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            qobuzSession: qobuzSession,
            qobuzEndpoint: qobuzEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            qobuzApiKey: qobuzApiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            amazonEndpoint: amazonEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            amazonApiKey: amazonApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    public func toggle(_ provider: LosslessProviderKind) {
        if enabledProviders.contains(provider) { enabledProviders.remove(provider) }
        else { enabledProviders.insert(provider) }
    }

    public func moveProviders(from source: IndexSet, to destination: Int) {
        let moving = source.sorted().map { providerOrder[$0] }
        var remaining = providerOrder.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let removedBefore = source.filter { $0 < destination }.count
        let target = max(0, min(destination - removedBefore, remaining.count))
        remaining.insert(contentsOf: moving, at: target)
        providerOrder = remaining
    }

    private func saveOrder() {
        UserDefaults.standard.set(providerOrder.map(\.rawValue), forKey: "revera.lossless.order")
    }

    private func saveEnabled() {
        UserDefaults.standard.set(enabledProviders.map(\.rawValue), forKey: "revera.lossless.enabled")
    }

    private func saveKeychain<T: Encodable>(_ value: T?, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.revera.ios.lossless",
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard let value, let data = try? JSONEncoder().encode(value) else { return }
        var item = query
        item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func loadKeychain<T: Decodable>(_ type: T.Type, account: String) -> T? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.revera.ios.lossless",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
