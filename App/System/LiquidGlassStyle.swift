import AppKit
import SwiftUI

/// Runtime and compile-time capability checks for macOS 26+ Liquid Glass adoption.
enum LiquidGlassSupport {
    /// `true` when built with an Xcode/Swift toolchain that includes the macOS 26+ Liquid Glass SDK.
    static var isCompiledWithSDK: Bool {
        #if compiler(>=6.2)
        true
        #else
        false
        #endif
    }

    /// `true` when running on macOS 26+ with Liquid Glass SDK support enabled.
    static var isAvailableOnCurrentOS: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    /// `true` when Liquid Glass should be rendered (available on OS and Reduce Transparency is off).
    static func shouldUseLiquidGlass(reduceTransparency: Bool) -> Bool {
        !reduceTransparency && isAvailableOnCurrentOS
    }
}

/// Applies native macOS 26+ Liquid Glass (`.glassEffect`) on floating HUDs, toolbars, and pills,
/// with automatic fallback to translucent AppKit/SwiftUI materials on macOS 15 and opaque surfaces
/// when Reduce Transparency is enabled.
private struct TesserGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let shape: S
    let tint: Color?
    let fallbackStrokeColor: Color
    let fallbackStrokeWidth: CGFloat
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat
    let interactive: Bool

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    shape
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(
                            shape.strokeBorder(
                                fallbackStrokeColor,
                                lineWidth: max(fallbackStrokeWidth, isHighContrast ? 1.75 : 1.0)
                            )
                        )
                        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, y: shadowY)
                )
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let baseGlass: Glass = {
                    var g = Glass.regular
                    if let tint {
                        g = g.tint(tint)
                    }
                    if interactive {
                        g = g.interactive()
                    }
                    return g
                }()

                content
                    .glassEffect(baseGlass, in: shape)
                    .overlay {
                        if isHighContrast {
                            shape.strokeBorder(fallbackStrokeColor, lineWidth: max(fallbackStrokeWidth, 1.75))
                        }
                    }
            } else {
                legacyMaterialBackground(for: content)
            }
            #else
            legacyMaterialBackground(for: content)
            #endif
        }
    }

    private func legacyMaterialBackground(for content: Content) -> some View {
        content
            .background(
                shape
                    .fill(.regularMaterial)
                    .overlay(
                        shape.strokeBorder(fallbackStrokeColor, lineWidth: fallbackStrokeWidth)
                    )
                    .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, y: shadowY)
            )
    }
}

extension View {
    /// Styles a floating control bar, toast, or HUD pill with native Liquid Glass on macOS 26+
    /// and a matching translucent material fallback on macOS 15.
    func tesserGlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        strokeColor: Color,
        strokeWidth: CGFloat = 1.0,
        shadowOpacity: Double = 0.20,
        shadowRadius: CGFloat = 12,
        shadowY: CGFloat = 4,
        interactive: Bool = false
    ) -> some View {
        modifier(
            TesserGlassSurfaceModifier(
                shape: shape,
                tint: tint,
                fallbackStrokeColor: strokeColor,
                fallbackStrokeWidth: strokeWidth,
                shadowOpacity: shadowOpacity,
                shadowRadius: shadowRadius,
                shadowY: shadowY,
                interactive: interactive
            )
        )
    }
}
