# TesserGrid

A native macOS menu bar window manager for snapping, spanning, and organizing windows across freely customizable regular and dynamic mosaic grids.

## Requirements

- **macOS 15.0 (Sequoia) or later**
- **Apple Silicon (`arm64`) and Intel (`x86_64`)** — ships as a Universal macOS binary.

## Features

- **Regular `Row × Column` Grids**: Starts with a `2 × 4` layout and expands to any number of rows and columns, with per-monitor layout presets.
- **Dynamic Mosaic (Split-Tree / Bento) Grids**: Create asymmetric layouts with independent tile sizes, split or merge any tile, convert regular grids to dynamic tiles, and start from built-in presets (*Focus + Stack*, *Ultrawide Bento*, *Dashboard 1 + 3*).
- **Tile Windows with Dwindle**: From **Snap Front Window** or a custom shortcut, arrange visible resizable windows on the active display once. The focused window goes first when eligible. Each split halves the remaining space, alternating from the display’s longer axis (left/right then top/bottom on landscape; top/bottom then left/right on portrait). This preserves the active grid, margins, and gaps. If any tile would be smaller than 80 × 80 points or more than 13 windows are eligible, no windows move. Apps may enforce larger minimum sizes or refuse a move. Successful placements are kept, and the toast reports how many moves succeeded when some failed.
- **Directional Focus**: Use **Focus Window** in the menu bar or assign shortcuts in Settings to focus another visible, resizable standard window on the same display without rearranging windows. All four shortcuts start unassigned.
- **Drag-to-Snap Overlay**: Drag any window while holding a configurable trigger key (`Command` by default, or `Shift`, `Option`, `Control`, or `None`) to snap into single tiles, auto-span across dividers/intersections, or sweep across any multi-tile rectangle.
- **Live Interactive Grid Editor**: Drag dividers directly over your screen (or focus them with `Tab` and nudge via Arrow keys, holding `Option` for 1% precision) with live `%` and `px` readouts, `Shift` 5% snap guides, and `Window Gap` / `Screen Margin` controls.
- **Multi-Monitor & Per-Workspace (Spaces) Support**: Assign different grids per macOS Desktop Space and per monitor, plus **Move Window to Next / Previous Display** (`⌃⌥⌘→` / `⌃⌥⌘←`) shortcuts and menu actions.
- **Live macOS Theme, Liquid Glass & Accessibility Support**: Adopts native macOS 26+ Liquid Glass on floating HUDs and toolbars (with macOS 15 material fallback) and adapts automatically to Light/Dark Mode, Accent Color, Reduce Motion, Reduce Transparency, Increase Contrast, and VoiceOver.
- **Automatic Tiling**: Enable **Automatically Tile Windows** in Settings or the menu bar to arrange standard windows on each affected display when windows open, close, minimize, hide, or return. Enabling, resuming, or switching Desktops keeps the current arrangement until the next window change. Uses the current Desktop’s grid, leaves excess windows alone, skips excluded apps, and reserves all tiles covered by windows matching app rules. Off by default. Pause suspends automatic tiling. Apps that omit Accessibility notifications may only update on the next supported event.
- **Linked Window Resizing & Grid Lock**: Resizing an interior edge of a snapped window realigns adjacent snapped windows in real time, with an optional **Lock Grid Layout** toggle to freeze grid dividers outside the Grid Editor.
- **Backup, Sync & Updates**: Export/import custom grid layouts as JSON across Macs, check GitHub Releases on demand from the menu bar or Settings, exclude apps, and launch at login.

## Installation

### Homebrew (Recommended)

```bash
brew install --cask tessergrid/tap/tessergrid
```

To update later:

```bash
brew upgrade --cask tessergrid
```

### Direct Download

Download the latest `TesserGrid-*-macos-universal.zip` from [GitHub Releases](https://github.com/TesserGrid/tessergrid-macos/releases), unzip, and move `TesserGrid.app` to `/Applications`.

> **First launch (Unsigned / Ad-Hoc Builds):** Pre-built GitHub Releases are currently ad-hoc signed rather than notarized with a paid Apple Developer ID. If macOS Gatekeeper blocks the first launch, either allow it in **System Settings → Privacy & Security → Open Anyway**, or run:
> ```bash
> xattr -cr /Applications/TesserGrid.app
> ```
> On first launch, TesserGrid automatically opens **Settings → General** so you can grant **Accessibility** permission.

## Project Structure

- `Packages/GridCore` — Pure Swift package containing grid layout models (`GridLayout`, `SplitNode`, `CellSpan`, `ShortcutBinding`, `AppSettings`, `SemanticVersion`), geometry/frame math (`FrameCalculator`, `CoordinateConverter`, `ZoneHitTester`, `LinkedResizeCalculator`), JSON persistence & import/export (`PresetStore`), and unit tests.
- `App/` — Native macOS SwiftUI + AppKit menu bar application (`TesserGrid.app`) using macOS Accessibility APIs (`AXUIElement`), Carbon global hotkeys, and on-demand GitHub Releases update checks (`UpdateChecker`).
- `Tests/TesserGridTests` — App-layer unit tests covering `AppModel`, `GridEditorViewModel`, `DragMonitor`, `DisplayManager`, and `UpdateChecker`.
- `TesserGrid.xcodeproj` — Xcode project linking the local `GridCore` package.
- `.github/workflows/` — GitHub Actions CI (`ci.yml`) and tag-triggered Universal Release + Homebrew tap auto-bump (`release.yml`).

## Development

### Run `GridCore` unit tests
```bash
swift test --package-path Packages/GridCore
```

### Run `TesserGridTests` (app unit tests)
```bash
xcodebuild test -project TesserGrid.xcodeproj -scheme TesserGrid -destination 'platform=macOS'
```

### Build & Run in Xcode
```bash
open TesserGrid.xcodeproj
```

> **Tip (Preserving Accessibility Permission Across Updates):** Ad-hoc signed builds (`CODE_SIGN_IDENTITY = "-"`) change their binary hash on every build, causing macOS TCC to re-prompt for Accessibility permission after updates. To keep Accessibility permissions intact across releases without a paid Developer ID, run `./scripts/setup-signing-cert.sh` once to generate a persistent 10-year self-signed Code Signing certificate and upload its secrets (`CODESIGN_CERT_P12_BASE64`, `CODESIGN_CERT_PASSWORD`, `CODESIGN_IDENTITY`) for `.github/workflows/release.yml`. For local builds, sign with `./scripts/sign-app.sh /Applications/TesserGrid.app` (or select your Apple Development team in Xcode).

### Contributing Translations (Localization)

TesserGrid uses an Xcode String Catalog at `App/Resources/Localizable.xcstrings` (English source with Brazilian Portuguese `pt-BR` included). To add or update a language:

1. Open `TesserGrid.xcodeproj` in Xcode and select `App/Resources/Localizable.xcstrings`.
2. Click **+** at the bottom of the String Catalog editor to add a locale and fill in translations.
3. Verify layout spacing with pseudo-localization by passing `-NSDoubleLocalizedStrings YES` in the TesserGrid Run Scheme arguments.

## Links & Social

- **Website:** [tessergrid.app](https://tessergrid.app/)
- **Social:** [X (@tessergrid)](https://x.com/tessergrid) · [Bluesky (@tessergrid.app)](https://bsky.app/profile/tessergrid.app) · [Mastodon (@TesserGrid)](https://mastodon.social/@TesserGrid) · [Instagram](https://www.instagram.com/tessergrid/) · [Threads](https://www.threads.com/@tessergrid) · [YouTube](https://www.youtube.com/@TesserGrid) · [LinkedIn](https://www.linkedin.com/company/tessergrid/)

## License

TesserGrid is licensed under the [GNU General Public License v3.0](LICENSE).
