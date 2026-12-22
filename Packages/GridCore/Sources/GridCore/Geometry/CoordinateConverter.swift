import CoreGraphics

/// Converts points and rectangles between AppKit (`NSScreen`) bottom-left coordinates
/// and Accessibility / Quartz (`AXUIElement`, `CGEvent`, `CGDisplayBounds`) top-left coordinates.
///
/// Both coordinate spaces share the same horizontal axis and origin X (left edge of the primary display).
/// Only the Y axis is flipped around `primaryDisplayHeight`.
public struct CoordinateConverter: Equatable, Hashable, Sendable {
    /// Height in points of the primary display (`NSScreen.screens.first?.frame.height` or
    /// `CGDisplayBounds(CGMainDisplayID()).height`).
    public let primaryDisplayHeight: CGFloat

    public init(primaryDisplayHeight: CGFloat) {
        self.primaryDisplayHeight = primaryDisplayHeight
    }

    /// Converts a point from AppKit (bottom-left origin, +Y up) to AX/Quartz (top-left origin, +Y down).
    public func appKitToAX(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryDisplayHeight - point.y)
    }

    /// Converts a point from AX/Quartz (top-left origin, +Y down) to AppKit (bottom-left origin, +Y up).
    public func axToAppKit(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryDisplayHeight - point.y)
    }

    /// Converts a rectangle from AppKit (`NSScreen.frame` / `visibleFrame`) to AX/Quartz coordinates.
    public func appKitToAX(_ rect: CGRect) -> CGRect {
        let normalized = rect.standardized
        return CGRect(
            x: normalized.minX,
            y: primaryDisplayHeight - normalized.maxY,
            width: normalized.width,
            height: normalized.height
        )
    }

    /// Converts a rectangle from AX/Quartz coordinates (`AXPosition` + `AXSize`) to AppKit coordinates.
    public func axToAppKit(_ rect: CGRect) -> CGRect {
        let normalized = rect.standardized
        return CGRect(
            x: normalized.minX,
            y: primaryDisplayHeight - normalized.maxY,
            width: normalized.width,
            height: normalized.height
        )
    }
}
