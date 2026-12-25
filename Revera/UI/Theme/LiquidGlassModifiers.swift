// SPDX-License-Identifier: GPL-3.0-only
// Native Apple iOS 26 Liquid Glass view modifiers + high-refraction frosted glass & specular rim lighting for iOS 16–18.

import SwiftUI

public struct ScrollOffsetPreferenceKey: PreferenceKey {
    public static var defaultValue: CGFloat = 0
    public static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Zero-height sentinel placed at the top of ScrollViews (`.coordinateSpace(name: "reveraScroll")`) to drive tab-bar auto-minimize.
public struct ScrollCollapseReader: View {
    public init() {}
    public var body: some View {
        GeometryReader { geo in
            Color.clear
                .preference(key: ScrollOffsetPreferenceKey.self, value: geo.frame(in: .named("reveraScroll")).minY)
        }
        .frame(height: 0)
    }
}

public struct ReveraGlassGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: () -> Content

    public init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

public extension View {
    @ViewBuilder
    func reveraGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    self.glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: .capsule)
                } else {
                    self.glassEffect(.regular, in: .capsule)
                }
            }
        } else {
            self.legacyLiquidGlassCapsule(tint: tint)
        }
        #else
        self.legacyLiquidGlassCapsule(tint: tint)
        #endif
    }

    @ViewBuilder
    func reveraGlassCircle(interactive: Bool = true, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: .circle)
                } else {
                    self.glassEffect(.regular.tint(tint), in: .circle)
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: .circle)
                } else {
                    self.glassEffect(.regular, in: .circle)
                }
            }
        } else {
            self.legacyLiquidGlassCircle(tint: tint)
        }
        #else
        self.legacyLiquidGlassCircle(tint: tint)
        #endif
    }

    @ViewBuilder
    func reveraGlassCard(cornerRadius: CGFloat = 16, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(
                            LinearGradient(
                                colors: [.white.opacity(0.32), .white.opacity(0.08), .white.opacity(0.16)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                )
        }
        #else
        self
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.32), .white.opacity(0.08), .white.opacity(0.16)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            )
        #endif
    }

    @ViewBuilder
    private func legacyLiquidGlassCapsule(tint: Color?) -> some View {
        self
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    if let tint {
                        Capsule().fill(tint.opacity(0.18))
                    } else {
                        Capsule().fill(
                            LinearGradient(
                                colors: [.white.opacity(0.10), .white.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
            }
            .overlay(
                Capsule().stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.38), .white.opacity(0.10), .white.opacity(0.20)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            )
    }

    @ViewBuilder
    private func legacyLiquidGlassCircle(tint: Color?) -> some View {
        self
            .background {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    if let tint {
                        Circle().fill(tint.opacity(0.18))
                    } else {
                        Circle().fill(
                            LinearGradient(
                                colors: [.white.opacity(0.11), .white.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
            }
            .overlay(
                Circle().stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.38), .white.opacity(0.10), .white.opacity(0.20)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            )
    }

    @ViewBuilder
    func reveraSheetMaterial() -> some View {
        if #available(iOS 16.4, *) {
            self
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
        } else {
            self.presentationDragIndicator(.visible)
        }
    }
}
