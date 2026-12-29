import AppKit
import GridCore
import SwiftUI

enum OverlayPresentationMode: Equatable {
    case interactiveDrag
    case quickSnapPicker(windowAppName: String?)
    case snapFlash
    case toast(title: String, subtitle: String)
}

/// Observable model driving the translucent drag-to-snap overlay, Quick Snap Overlay, and keyboard feedback HUD.
@MainActor
@Observable
final class OverlayViewModel {
    var mode: OverlayPresentationMode = .interactiveDrag
    var isPresented: Bool = false
    var layout: GridCore.GridLayout = .defaultTwoByFour()
    var highlightedTarget: SnapTarget?
    var isSweepSpanning: Bool = false
    var triggerModifier: DragTriggerModifier = .command
    var sweepModifierSymbol: String = "⌥"
    var displayName: String = ""
    var workspaceName: String?
    var isGridLocked: Bool = false
    var overlayOpacity: Double = 1.0
    var onQuickSnapTileHovered: (@MainActor (SnapTarget) -> Void)?
    var onQuickSnapTileSelected: (@MainActor (SnapTarget) -> Void)?
    var onQuickSnapCancel: (@MainActor () -> Void)?
}

/// Renders the active monitor's grid tiles (both regular and dynamic mosaic), animated target drop zone,
/// and keyboard snap feedback, adapting to macOS Light/Dark appearance, Accent Color, and Reduce Motion.
struct GridOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let viewModel: OverlayViewModel
    private let theme = SystemThemeObserver.shared

    private var accentColor: Color {
        theme.accentColor
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var inactiveBorderColor: Color {
        if isHighContrast {
            return accentColor.opacity(0.9)
        }
        return accentColor.opacity(colorScheme == .dark ? 0.48 : 0.40)
    }

    private var inactiveTintOpacity: Double {
        if reduceTransparency {
            return colorScheme == .dark ? 0.18 : 0.12
        }
        return colorScheme == .dark ? 0.14 : 0.10
    }

    private var inactiveLabelColor: Color {
        if isHighContrast || reduceTransparency {
            return .primary
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.84)
            : Color.black.opacity(0.72)
    }

    private var highlightAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.21, dampingFraction: 0.84)
    }

    private var appearAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }

    var body: some View {
        Group {
            switch viewModel.mode {
            case .interactiveDrag:
                interactiveGridLayer
            case .quickSnapPicker(let windowAppName):
                quickSnapPickerLayer(windowAppName: windowAppName)
            case .snapFlash:
                snapFlashLayer
            case .toast(let title, let subtitle):
                toastLayer(title: title, subtitle: subtitle)
            }
        }
        .opacity(viewModel.isPresented ? (usesOverlayOpacity ? viewModel.overlayOpacity : 1) : 0)
        .scaleEffect(reduceMotion || viewModel.isPresented ? 1 : 0.985)
        .animation(appearAnimation, value: viewModel.isPresented)
        .ignoresSafeArea()
    }

    private var usesOverlayOpacity: Bool {
        switch viewModel.mode {
        case .interactiveDrag, .quickSnapPicker: true
        case .snapFlash, .toast: false
        }
    }

    // MARK: - Interactive Drag-to-Snap Layer

    private var interactiveGridLayer: some View {
        GeometryReader { geometry in
            let container = CGRect(origin: .zero, size: geometry.size)
            let layout = viewModel.layout
            let tiles = FrameCalculator.tiles(for: layout, in: container)

            ZStack(alignment: .topLeading) {
                // Base frosted grid tiles
                ForEach(tiles) { tile in
                    let isCovered = viewModel.highlightedTarget?.contains(tile: tile) ?? false

                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.ultraThinMaterial))
                        .opacity(isCovered ? 0 : (reduceTransparency ? 0.92 : (colorScheme == .dark ? 0.68 : 0.64)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(accentColor.opacity(isCovered ? 0 : inactiveTintOpacity))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            inactiveBorderColor,
                                            inactiveBorderColor.opacity(0.60)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: isHighContrast ? 2.0 : 1.15
                                )
                                .opacity(isCovered ? 0 : 1)
                        )
                        .overlay {
                            if !isCovered {
                                Text("\(tile.displayIndex)")
                                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                                    .foregroundStyle(inactiveLabelColor)
                            }
                        }
                        .frame(width: tile.rect.width, height: tile.rect.height)
                        .position(x: tile.rect.midX, y: tile.rect.midY)
                        .animation(appearAnimation, value: isCovered)
                }

                // Active highlighted drop zone (single tile or multi-tile span)
                if let target = viewModel.highlightedTarget {
                    let highlightRect = FrameCalculator.rect(
                        for: target,
                        in: layout,
                        containerRect: container
                    )

                    activeZoneCard(target: target, tiles: tiles, rect: highlightRect, showBadge: true)
                        .frame(width: highlightRect.width, height: highlightRect.height)
                        .position(x: highlightRect.midX, y: highlightRect.midY)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .animation(highlightAnimation, value: target)
                }

                // Compact bottom glass HUD hint pill
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        if viewModel.isSweepSpanning {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 7, height: 7)
                        }
                        if viewModel.isGridLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Grid layout locked")
                        }
                        if let workspaceName = viewModel.workspaceName, !workspaceName.isEmpty {
                            Text(workspaceName)
                                .fontWeight(.medium)
                                .foregroundStyle(.secondary)
                            Text("•")
                                .opacity(0.4)
                        }
                        Text(layout.name)
                            .fontWeight(.semibold)
                        Text("•")
                            .opacity(0.4)
                        Text(hintText)
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 8)
                    .tesserGlassSurface(
                        in: Capsule(style: .continuous),
                        tint: viewModel.isSweepSpanning ? accentColor.opacity(0.18) : nil,
                        strokeColor: viewModel.isSweepSpanning
                            ? accentColor.opacity(0.85)
                            : inactiveBorderColor,
                        strokeWidth: isHighContrast ? 1.75 : 1,
                        shadowOpacity: 0.18,
                        shadowRadius: 12,
                        shadowY: 4
                    )
                    .padding(.bottom, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Interactive Quick Snap Picker Layer

    private func quickSnapPickerLayer(windowAppName: String?) -> some View {
        GeometryReader { geometry in
            let container = CGRect(origin: .zero, size: geometry.size)
            let layout = viewModel.layout
            let tiles = FrameCalculator.tiles(for: layout, in: container)
            let lastKey = FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: min(tiles.count, 36)) ?? "\(tiles.count)"

            ZStack(alignment: .topLeading) {
                Color.black.opacity(reduceTransparency ? 0.45 : (colorScheme == .dark ? 0.30 : 0.14))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.onQuickSnapCancel?()
                    }

                ForEach(tiles) { tile in
                    let isCovered = viewModel.highlightedTarget?.contains(tile: tile) ?? false
                    let keyLabel = FrameCalculator.quickSnapKeyLabel(forOneBasedIndex: tile.displayIndex)
                        ?? "\(tile.displayIndex)"
                    let tileTarget: SnapTarget? = tile.leafID.map { .mosaic([$0]) }
                        ?? tile.cellSpan.map { .regular($0) }

                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.ultraThinMaterial))
                        .opacity(isCovered ? 0.25 : (reduceTransparency ? 0.94 : (colorScheme == .dark ? 0.74 : 0.70)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(accentColor.opacity(isCovered ? 0.24 : inactiveTintOpacity))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    isCovered ? accentColor : inactiveBorderColor,
                                    lineWidth: isCovered ? (isHighContrast ? 3.0 : 2.2) : (isHighContrast ? 2.0 : 1.15)
                                )
                        )
                        .overlay {
                            VStack(spacing: 4) {
                                Text(keyLabel)
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(isCovered ? Color.white : .primary)
                                    .frame(minWidth: 36, minHeight: 34)
                                    .padding(.horizontal, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(
                                                isCovered
                                                    ? AnyShapeStyle(accentColor)
                                                    : AnyShapeStyle(Color(nsColor: .controlBackgroundColor).opacity(0.90))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .strokeBorder(
                                                        isCovered ? Color.white.opacity(0.35) : accentColor.opacity(0.45),
                                                        lineWidth: 1.2
                                                    )
                                            )
                                            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
                                    )

                                if tile.rect.height >= 96 && tile.rect.width >= 110 {
                                    Text("\(Int(tile.rect.width)) × \(Int(tile.rect.height))")
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(width: tile.rect.width, height: tile.rect.height)
                        .position(x: tile.rect.midX, y: tile.rect.midY)
                        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .onHover { hovering in
                            if hovering, let tileTarget {
                                viewModel.onQuickSnapTileHovered?(tileTarget)
                            }
                        }
                        .onTapGesture {
                            if let tileTarget {
                                viewModel.onQuickSnapTileSelected?(tileTarget)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(String(localized: "Tile \(tile.displayIndex), key \(keyLabel)", comment: "VoiceOver label for a Quick Snap Overlay tile"))
                        .accessibilityAddTraits(isCovered ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction {
                            if let tileTarget {
                                viewModel.onQuickSnapTileSelected?(tileTarget)
                            }
                        }
                        .animation(appearAnimation, value: isCovered)
                }

                // Highlighted multi-tile span border when Shift+Arrow or Shift+Key spans multiple tiles
                if let target = viewModel.highlightedTarget {
                    let coveredCount = tiles.filter { target.contains(tile: $0) }.count
                    if coveredCount > 1 {
                        let highlightRect = FrameCalculator.rect(
                            for: target,
                            in: layout,
                            containerRect: container
                        )
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(accentColor, lineWidth: isHighContrast ? 3.5 : 2.5)
                            .fill(accentColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                            .frame(width: highlightRect.width, height: highlightRect.height)
                            .position(x: highlightRect.midX, y: highlightRect.midY)
                            .allowsHitTesting(false)
                            .animation(highlightAnimation, value: target)
                    }
                }

                // Bottom Liquid Glass guidance pill
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accentColor)
                        if let windowAppName, !windowAppName.isEmpty {
                            Text(windowAppName)
                                .fontWeight(.semibold)
                            Text("•")
                                .opacity(0.4)
                        }
                        Text(layout.name)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                        Text("•")
                            .opacity(0.4)
                        Text("Press 1–\(lastKey) or click a tile · ⇧+Key/Arrows to span · ↩ snap · Esc cancel")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .tesserGlassSurface(
                        in: Capsule(style: .continuous),
                        strokeColor: accentColor.opacity(isHighContrast ? 0.9 : 0.55),
                        strokeWidth: isHighContrast ? 1.75 : 1.1,
                        shadowOpacity: 0.22,
                        shadowRadius: 14,
                        shadowY: 4
                    )
                    .padding(.bottom, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Brief Keyboard Snap Flash Layer

    private var snapFlashLayer: some View {
        GeometryReader { geometry in
            let container = CGRect(origin: .zero, size: geometry.size)
            let layout = viewModel.layout
            let tiles = FrameCalculator.tiles(for: layout, in: container)

            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    let isCovered = viewModel.highlightedTarget?.contains(tile: tile) ?? false
                    if !isCovered {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(inactiveBorderColor.opacity(0.55), lineWidth: 1)
                            .frame(width: tile.rect.width, height: tile.rect.height)
                            .position(x: tile.rect.midX, y: tile.rect.midY)
                    }
                }

                if let target = viewModel.highlightedTarget {
                    let highlightRect = FrameCalculator.rect(
                        for: target,
                        in: layout,
                        containerRect: container
                    )

                    activeZoneCard(target: target, tiles: tiles, rect: highlightRect, showBadge: true)
                        .frame(width: highlightRect.width, height: highlightRect.height)
                        .position(x: highlightRect.midX, y: highlightRect.midY)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .animation(highlightAnimation, value: target)
                }
            }
        }
    }

    // MARK: - Centered Toast Layer (Undo / Cycle Preset)

    private func toastLayer(title: String, subtitle: String) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accentColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .tesserGlassSurface(
                in: Capsule(style: .continuous),
                strokeColor: accentColor.opacity(isHighContrast ? 0.9 : 0.55),
                strokeWidth: isHighContrast ? 2.0 : 1.25,
                shadowOpacity: 0.24,
                shadowRadius: 16,
                shadowY: 6
            )
            .padding(.bottom, 42)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Shared Active Drop Zone Card

    private func activeZoneCard(
        target: SnapTarget,
        tiles: [ResolvedTile],
        rect: CGRect,
        showBadge: Bool
    ) -> some View {
        let topOpacity = reduceTransparency
            ? (colorScheme == .dark ? 0.62 : 0.45)
            : (colorScheme == .dark ? 0.42 : 0.30)
        let bottomOpacity = reduceTransparency
            ? (colorScheme == .dark ? 0.46 : 0.32)
            : (colorScheme == .dark ? 0.26 : 0.18)

        return RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        accentColor.opacity(topOpacity),
                        accentColor.opacity(bottomOpacity)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(accentColor, lineWidth: isHighContrast ? 3.5 : 2.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                    .inset(by: 2.5)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.20 : 0.38), lineWidth: 0.75)
            )
            .shadow(color: accentColor.opacity(0.28), radius: 14, y: 2)
            .overlay {
                if showBadge {
                    VStack(spacing: 3) {
                        Text(targetTitle(for: target, tiles: tiles))
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())

                        Text("\(Int(rect.width)) × \(Int(rect.height)) px")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .tesserGlassSurface(
                        in: Capsule(style: .continuous),
                        strokeColor: accentColor.opacity(isHighContrast ? 0.9 : 0.55),
                        strokeWidth: isHighContrast ? 1.75 : 1,
                        shadowOpacity: 0.18,
                        shadowRadius: 8,
                        shadowY: 3
                    )
                }
            }
    }

    private func targetTitle(for target: SnapTarget, tiles: [ResolvedTile]) -> String {
        switch target {
        case .regular(let span):
            if span.isSingleCell {
                return String(localized: "Row \(span.rowStart + 1) · Col \(span.colStart + 1)", comment: "Single regular grid cell badge in snap overlay")
            }
            return String(localized: "\(span.rowCount) × \(span.columnCount) Span  (R\(span.rowStart + 1)–\(span.rowEnd + 1) · C\(span.colStart + 1)–\(span.colEnd + 1))", comment: "Multi-cell regular grid span badge in snap overlay")

        case .mosaic(let ids):
            if ids.count == 1,
               let onlyID = ids.first,
               let tile = tiles.first(where: { $0.leafID == onlyID }) {
                return String(localized: "Tile \(tile.displayIndex)", comment: "Single mosaic tile badge in snap overlay")
            }
            return String(localized: "Spanning \(ids.count) Tiles", comment: "Multi-tile mosaic span badge in snap overlay")
        }
    }

    private var hintText: String {
        if viewModel.isSweepSpanning {
            return String(localized: "Sweep across tiles · Release mouse to snap", comment: "Drag-to-snap overlay hint while sweeping across tiles")
        }
        let sweepSymbol = viewModel.sweepModifierSymbol
        switch viewModel.triggerModifier {
        case .none:
            return String(localized: "Release to snap · Hold \(sweepSymbol) to sweep · Esc or Right-click to cancel", comment: "Drag-to-snap overlay hint when no activation modifier is required")
        case .shift:
            return String(localized: "Release mouse to snap · Hold \(sweepSymbol) to sweep · Esc or release ⇧ to cancel", comment: "Drag-to-snap overlay hint for Shift trigger")
        case .option:
            return String(localized: "Release mouse to snap · Hold \(sweepSymbol) to sweep · Esc or release ⌥ to cancel", comment: "Drag-to-snap overlay hint for Option trigger")
        case .control:
            return String(localized: "Release mouse to snap · Hold \(sweepSymbol) to sweep · Esc or release ⌃ to cancel", comment: "Drag-to-snap overlay hint for Control trigger")
        case .command:
            return String(localized: "Release mouse to snap · Hold \(sweepSymbol) to sweep · Esc or release ⌘ to cancel", comment: "Drag-to-snap overlay hint for Command trigger")
        }
    }
}
