// SPDX-License-Identifier: GPL-3.0-only
// Native Apple iOS 26 Liquid Glass view modifiers + luminous multi-layer Liquid Glass surfaces for iOS 16–18.

import SwiftUI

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
    func reveraGlassCard(cornerRadius: CGFloat = 16, interactive: Bool = false, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
                } else {
                    self.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
                } else {
                    self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                }
            }
        } else {
            self.legacyLiquidGlassCard(cornerRadius: cornerRadius, tint: tint)
        }
        #else
        self.legacyLiquidGlassCard(cornerRadius: cornerRadius, tint: tint)
        #endif
    }

    @ViewBuilder
    private func legacyLiquidGlassCapsule(tint: Color?) -> some View {
        self
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    if let tint {
                        Capsule().fill(tint.opacity(0.20))
                    } else {
                        Capsule().fill(
                            LinearGradient(
                                colors: [.white.opacity(0.13), .white.opacity(0.03), .white.opacity(0.06)],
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
                        colors: [.white.opacity(0.42), .white.opacity(0.10), .white.opacity(0.24)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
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
                        Circle().fill(tint.opacity(0.20))
                    } else {
                        Circle().fill(
                            LinearGradient(
                                colors: [.white.opacity(0.14), .white.opacity(0.03), .white.opacity(0.06)],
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
                        colors: [.white.opacity(0.42), .white.opacity(0.10), .white.opacity(0.24)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
            )
    }

    @ViewBuilder
    private func legacyLiquidGlassCard(cornerRadius: CGFloat, tint: Color?) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        self
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(0.16))
                    } else {
                        shape.fill(
                            LinearGradient(
                                colors: [.white.opacity(0.11), .white.opacity(0.02), .white.opacity(0.05)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            }
            .overlay(
                shape.stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.36), .white.opacity(0.08), .white.opacity(0.20)],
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
