// SPDX-License-Identifier: GPL-3.0-only
// Derived from Myspoti / Revera BuiltInThemes.kt and UI-LOOKS.md.

import SwiftUI

public enum LookMode: String, CaseIterable, Identifiable {
    case immersive
    case classic

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .immersive: return "Immersive"
        case .classic: return "Classic"
        }
    }
}

public struct ThemePalette: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let accentHex: String
    public let backgroundHex: String
    public let surfaceHex: String
    public let textHex: String
    public let mutedHex: String

    public var accent: Color { Color(hex: accentHex) }
    public var background: Color { Color(hex: backgroundHex) }
    public var surface: Color { Color(hex: surfaceHex) }
    public var text: Color { Color(hex: textHex) }
    public var muted: Color { Color(hex: mutedHex) }

    public static let classicDefault = ThemePalette(
        id: "default-classic", name: "Revera Classic",
        accentHex: "#1DB954", backgroundHex: "#121212", surfaceHex: "#242424",
        textHex: "#FFFFFF", mutedHex: "#B3B3B3"
    )

    public static let immersiveDefault = ThemePalette(
        id: "default-immersive", name: "Revera Immersive",
        accentHex: "#FA2D55", backgroundHex: "#000000", surfaceHex: "#1C1C1E",
        textHex: "#FFFFFF", mutedHex: "#A1A1A6"
    )

    public static let builtIn: [ThemePalette] = [
        ThemePalette(id: "default", name: "Default", accentHex: "#1DB954", backgroundHex: "#121212", surfaceHex: "#1C1C1E", textHex: "#FFFFFF", mutedHex: "#A8A8AD"),
        ThemePalette(id: "catppuccin-mocha", name: "Catppuccin Mocha", accentHex: "#CBA6F7", backgroundHex: "#1E1E2E", surfaceHex: "#313244", textHex: "#CDD6F4", mutedHex: "#A6ADC8"),
        ThemePalette(id: "rose-pine", name: "Rosé Pine", accentHex: "#EBBCBA", backgroundHex: "#191724", surfaceHex: "#1F1D2E", textHex: "#E0DEF4", mutedHex: "#908CAA"),
        ThemePalette(id: "dracula", name: "Dracula", accentHex: "#BD93F9", backgroundHex: "#282A36", surfaceHex: "#343746", textHex: "#F8F8F2", mutedHex: "#8B9AC8"),
        ThemePalette(id: "nord", name: "Nord Frost", accentHex: "#88C0D0", backgroundHex: "#2E3440", surfaceHex: "#3B4252", textHex: "#ECEFF4", mutedHex: "#A3ADBF"),
        ThemePalette(id: "gruvbox", name: "Gruvbox", accentHex: "#FABD2F", backgroundHex: "#282828", surfaceHex: "#3C3836", textHex: "#EBDBB2", mutedHex: "#A89984"),
        ThemePalette(id: "tokyo-night", name: "Tokyo Night", accentHex: "#7AA2F7", backgroundHex: "#1A1B26", surfaceHex: "#24283B", textHex: "#C0CAF5", mutedHex: "#9AA5CE"),
    ]
}

@MainActor
public final class ThemeManager: ObservableObject {
    @Published public var lookMode: LookMode {
        didSet { UserDefaults.standard.set(lookMode.rawValue, forKey: "revera.lookMode") }
    }
    @Published public var selectedThemeId: String {
        didSet { UserDefaults.standard.set(selectedThemeId, forKey: "revera.themeId") }
    }
    @Published public var amoledBlack: Bool {
        didSet { UserDefaults.standard.set(amoledBlack, forKey: "revera.amoledBlack") }
    }
    @Published public var animatedCoversEnabled: Bool {
        didSet { UserDefaults.standard.set(animatedCoversEnabled, forKey: "revera.animatedCovers") }
    }
    @Published public var wordByWordLyrics: Bool {
        didSet { UserDefaults.standard.set(wordByWordLyrics, forKey: "revera.wordSync") }
    }
    @Published public var extraLyricsSources: Bool {
        didSet { UserDefaults.standard.set(extraLyricsSources, forKey: "revera.extraLyrics") }
    }
    @Published public var geniusLyricsEnabled: Bool {
        didSet { UserDefaults.standard.set(geniusLyricsEnabled, forKey: "revera.geniusLyrics") }
    }
    @Published public var extensionOverrideAccentHex: String?
    @Published public var extensionOverrideBackgroundHex: String?
    @Published public var extensionOverrideSurfaceHex: String?

    public init() {
        let rawLook = UserDefaults.standard.string(forKey: "revera.lookMode") ?? LookMode.immersive.rawValue
        self.lookMode = LookMode(rawValue: rawLook) ?? .immersive
        self.selectedThemeId = UserDefaults.standard.string(forKey: "revera.themeId") ?? "default"
        self.amoledBlack = UserDefaults.standard.bool(forKey: "revera.amoledBlack")
        self.animatedCoversEnabled = UserDefaults.standard.object(forKey: "revera.animatedCovers") as? Bool ?? true
        self.wordByWordLyrics = UserDefaults.standard.object(forKey: "revera.wordSync") as? Bool ?? true
        self.extraLyricsSources = UserDefaults.standard.object(forKey: "revera.extraLyrics") as? Bool ?? true
        self.geniusLyricsEnabled = UserDefaults.standard.object(forKey: "revera.geniusLyrics") as? Bool ?? true
    }

    public var activePalette: ThemePalette {
        let base: ThemePalette
        if selectedThemeId == "default" {
            base = lookMode == .immersive ? .immersiveDefault : .classicDefault
        } else {
            base = ThemePalette.builtIn.first(where: { $0.id == selectedThemeId }) ?? .immersiveDefault
        }
        return ThemePalette(
            id: base.id,
            name: base.name,
            accentHex: extensionOverrideAccentHex ?? base.accentHex,
            backgroundHex: amoledBlack ? "#000000" : (extensionOverrideBackgroundHex ?? base.backgroundHex),
            surfaceHex: extensionOverrideSurfaceHex ?? base.surfaceHex,
            textHex: base.textHex,
            mutedHex: base.mutedHex
        )
    }

    public var accent: Color { activePalette.accent }
    public var background: Color { activePalette.background }
    public var surface: Color { activePalette.surface }
    public var text: Color { activePalette.text }
    public var muted: Color { activePalette.muted }
}

public extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch cleaned.count {
        case 6: (a, r, g, b) = (255, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        case 8: (a, r, g, b) = ((int >> 24) & 0xFF, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default: (a, r, g, b) = (255, 29, 185, 84)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }

    init(argb: Int) {
        let a = Double((argb >> 24) & 0xFF) / 255.0
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a == 0 ? 1.0 : a)
    }
}
