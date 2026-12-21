// SPDX-License-Identifier: GPL-3.0-only
// Revera / Myspoti extension manifest, store index, and settings models.

import Foundation

public struct ExtensionActionSpec: Codable, Hashable, Sendable {
    public let name: String
    public let why: String
    public let hosts: [String]?

    public var isCritical: Bool {
        if name == "audio.source" || name == "download.source" || name == "spotify.raw" || name == "playback.mirror" {
            return true
        }
        if name == "network", hosts?.contains("*") == true { return true }
        return false
    }
}

public struct ExtensionSettingSpec: Codable, Hashable, Identifiable, Sendable {
    public let key: String
    public let type: String? // text, secret, toggle, number, choice, button
    public let label: String
    public let description: String?
    public let defaultValue: AnyCodableValue?
    public let options: [String]?
    public let section: String?
    public let role: String?
    public let perNetwork: Bool?

    public var id: String { key }
    public var resolvedType: String { type ?? "text" }

    enum CodingKeys: String, CodingKey {
        case key, type, label, description, options, section, role, perNetwork
        case defaultValue = "default"
    }
}

public struct ExtensionUISpec: Codable, Hashable, Sendable {
    public let colors: [String: String]?
    public let hide: [String]?
}

public struct ExtensionManifest: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let versionCode: Int?
    public let apiVersion: Int?
    public let author: String
    public let description: String?
    public let homepage: String?
    public let main: String?
    public let icon: String?
    public let category: String?
    public let tags: [String]?
    public let changelog: String?
    public let actions: [ExtensionActionSpec]?
    // Legacy v0 fields supported for backwards compatibility with older Myspoti extensions.
    public let provides: [String]?
    public let permissions: [String]?
    public let settings: [ExtensionSettingSpec]?
    public let ui: ExtensionUISpec?

    public var resolvedMain: String { main ?? "main.js" }
    public var resolvedVersionCode: Int { versionCode ?? 1 }

    public var resolvedActions: [ExtensionActionSpec] {
        if let actions, !actions.isEmpty { return actions }
        var out: [ExtensionActionSpec] = []
        for p in provides ?? [] {
            switch p {
            case "audio-source": out.append(ExtensionActionSpec(name: "audio.source", why: "Provides audio streams", hosts: nil))
            case "download-source": out.append(ExtensionActionSpec(name: "download.source", why: "Provides downloads", hosts: nil))
            case "lyrics": out.append(ExtensionActionSpec(name: "lyrics.provide", why: "Provides lyrics", hosts: nil))
            default: break
            }
        }
        var hosts: [String] = []
        for perm in permissions ?? [] {
            if perm == "storage" { out.append(ExtensionActionSpec(name: "storage", why: "Stores extension data", hosts: nil)) }
            else if perm.hasPrefix("network:") { hosts.append(String(perm.dropFirst("network:".count))) }
            else if perm == "network" { hosts.append("*") }
        }
        if !hosts.isEmpty {
            out.append(ExtensionActionSpec(name: "network", why: "Connects to external hosts", hosts: hosts))
        }
        return out
    }

    public var allowedHosts: [String] {
        resolvedActions.filter { $0.name == "network" }.flatMap { $0.hosts ?? [] }
    }

    public var hasAudioSource: Bool {
        resolvedActions.contains { $0.name == "audio.source" } || (provides?.contains("audio-source") == true)
    }

    public var hasDownloadSource: Bool {
        resolvedActions.contains { $0.name == "download.source" } || (provides?.contains("download-source") == true)
    }

    public var hasLyrics: Bool {
        resolvedActions.contains { $0.name == "lyrics.provide" } || (provides?.contains("lyrics") == true)
    }
}

public struct StoreExtensionEntry: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let versionCode: Int?
    public let author: String
    public let description: String?
    public let category: String?
    public let url: String?
    public let sha256: String?
    public let icon_url: String?
    public let icon: String?
    public let actions: [ExtensionActionSpec]?
    public let changelog: String?
}

public struct StoreRepositoryIndex: Codable, Sendable {
    public let name: String?
    public let extensions: [StoreExtensionEntry]
}

public struct InstalledExtension: Codable, Identifiable, Sendable {
    public let manifest: ExtensionManifest
    public var enabled: Bool
    public var sourceRepoURL: String?
    public var sha256: String
    public var installedAt: Date
    public var lastError: String?

    public var id: String { manifest.id }
}

public enum AnyCodableValue: Codable, Hashable, Sendable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else { self = .null }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        case .number(let d): try c.encode(d)
        case .null: try c.encodeNil()
        }
    }

    public var asAny: Any {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b
        case .number(let d): return d
        case .null: return NSNull()
        }
    }

    public var stringValue: String {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return d.truncatingRemainder(dividingBy: 1) == 0 ? String(Int64(d)) : String(d)
        case .null: return ""
        }
    }
}
