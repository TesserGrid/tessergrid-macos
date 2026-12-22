# TesserGrid

A native macOS menu bar window manager for snapping, spanning, and organizing windows across freely customizable regular and dynamic mosaic grids.

## Requirements

- **macOS 15.0 (Sequoia) or later**
- **Apple Silicon (`arm64`) and Intel (`x86_64`)** — ships as a Universal macOS binary.

## Features

- **Regular `Row × Column` Grids**: Starts with a `2 × 4` layout and expands to any number of rows and columns, with per-monitor layout presets.
- **Dynamic Mosaic (Split-Tree / Bento) Grids**: Create asymmetric layouts with independent tile sizes, split or merge any tile, convert regular grids to dynamic tiles, and start from built-in presets (*Focus + Stack*, *Ultrawide Bento*, *Dashboard 1 + 3*).
- **Drag-to-Snap Overlay**: Drag any window while holding a configurable trigger key (`Command` by default, or `Shift`, `Option`, `Control`, or `None`) to snap into single tiles, auto-span across dividers/intersections, or sweep across any multi-tile rectangle.
- **Live Interactive Grid Editor**: Drag vertical and horizontal dividers directly over your screen with live `%` and `px` readouts, `Shift` 5% snap guides, and `Window Gap` / `Screen Margin` controls.
- **Live macOS Theme & Accessibility Support**: Adapts automatically to macOS Light/Dark Mode, Accent Color, Reduce Motion, Reduce Transparency, Increase Contrast, and VoiceOver.
- **Linked Window Resizing**: Resizing an interior edge of a snapped window realigns adjacent snapped windows in real time.
- **Global Keyboard Shortcuts & Native Settings**: Move, expand, shrink, undo, cycle presets, exclude apps, and launch at login.

## Installation (Pre-built Releases)

> **Note (Unsigned / Ad-Hoc Builds):** Pre-built GitHub Release zips are currently ad-hoc signed rather than notarized with a paid Apple Developer ID. On first launch, right-click `TesserGrid.app` and choose **Open** (or allow it in **System Settings → Privacy & Security**), then grant **Accessibility** permission when prompted.

## Project Structure

- `Packages/GridCore` — Pure Swift package containing grid layout models (`GridLayout`, `SplitNode`, `CellSpan`, `ShortcutBinding`, `AppSettings`), geometry/frame math (`FrameCalculator`, `CoordinateConverter`, `ZoneHitTester`, `LinkedResizeCalculator`), JSON persistence (`PresetStore`), and unit tests.
- `App/` — Native macOS SwiftUI + AppKit menu bar application (`TesserGrid.app`) using macOS Accessibility APIs (`AXUIElement`) and Carbon global hotkeys.
- `TesserGrid.xcodeproj` — Xcode project linking the local `GridCore` package.

## Development

### Run `GridCore` unit tests
```bash
swift test --package-path Packages/GridCore
```

### Build & Run in Xcode
```bash
open TesserGrid.xcodeproj
```

> **Tip (Accessibility Permission):** In Xcode's **Signing & Capabilities** tab for the `TesserGrid` target, pick your personal Apple Development team so macOS remembers your **Privacy & Security → Accessibility** grant across rebuilds.

## License

TesserGrid is licensed under the [GNU General Public License v3.0](LICENSE).
