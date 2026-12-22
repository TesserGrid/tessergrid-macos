# Changelog

All notable changes to **TesserGrid** will be documented in this file.

## [0.1.2] - 2026-12-22

### Added
- **About Section**: Added a native macOS **About** tab in Settings (and an **About TesserGrid** menu bar item) displaying the app icon, version/build info, GPL-3.0 license details, platform support (`macOS 15.0+ • Universal Apple Silicon & Intel`), quick links (Website, GitHub, Releases, Issues, Homebrew Tap), and an inline **Check for Updates…** button.
- **Website Release Sync in CI**: Extended `.github/workflows/release.yml` to also sync static fallback version/checksum metadata in `TesserGrid/tessergrid-website` alongside `TesserGrid/homebrew-tap`.

## [0.1.1] - 2026-12-22

### Added
- **Multi-Monitor Window Movement**: Move the frontmost window to the next or previous connected display via global shortcuts (`⌃⌥⌘→` / `⌃⌥⌘←`) or the menu bar **Snap Front Window → Move Window** submenu.
- **Import / Export Grid Layouts (JSON)**: Back up or sync custom regular and mosaic layouts across Macs from **Settings → Grid & Spacing**.
- **On-Demand Update Checker**: Check GitHub Releases directly from the menu bar (**Check for Updates…**) or **Settings → General**, with quick actions to open the release page or copy `brew upgrade --cask tessergrid`.
- **Custom Monochrome Menu Bar Icon**: Native template icon matching TesserGrid's Focus + Stack layout motif, with an indicator badge when Accessibility permission is needed.
- **First-Launch Onboarding**: Automatically opens **Settings → General** once on launch if Accessibility permission has not been granted yet.
- **Keyboard Divider Editing**: Focus any regular or mosaic divider in the Grid Editor with `Tab` and nudge it using Arrow keys (5% step, or hold `Option` for 1% precision; `Delete` removes focused regular dividers).
- **App-Layer Unit Tests & GitHub Actions**: Added `TesserGridTests` Xcode test suite plus CI (`ci.yml`) and tag-triggered Universal Release + Homebrew tap automation (`release.yml`).

### Fixed
- **Mixed-DPI Multi-Monitor Drag Detection**: Require an anchored opposite edge before classifying a drag as a linked window resize, preventing false triggers when crossing Retina and non-Retina screens.
- **Documentation**: Updated `README.md` with Homebrew install/upgrade commands and macOS 15+ Gatekeeper first-launch instructions.

## [0.1.0] - 2026-12-22

### Added
- **Regular `Row × Column` Grids**: Starts with a `2 × 4` layout and supports adding/removing rows and columns, dragging dividers freely (with `Shift` 5% snap guides), and per-display layout assignments.
- **Dynamic Mosaic (Split-Tree / Bento) Grids**: Create asymmetric layouts with independent tile sizes, split any tile horizontally or vertically, merge/remove tiles, convert any regular grid to dynamic tiles, and choose from built-in starter presets (*Focus + Stack*, *Ultrawide Bento*, *Dashboard 1 + 3*).
- **Drag-to-Snap Overlay**: Hold **`Command (⌘)`** (customizable to `Shift`, `Option`, `Control`, or `None`) while dragging any window to snap into single tiles, auto-span across dividers and corners, or hold **`Option (⌥)`** to sweep across any multi-tile rectangle.
- **Live macOS Theme & Accessibility Support**: Frosted translucent overlays and editor tiles dynamically match macOS Light/Dark Mode, Accent Color, Reduce Motion, Reduce Transparency, Increase Contrast, and VoiceOver.
- **Universal macOS 15+ Support**: Builds as a Universal (`arm64` + `x86_64`) binary supporting both Apple Silicon and Intel Macs running macOS 15.0 (Sequoia) or later.
- **Window Gap & Screen Margin Controls**: Adjust spacing from the menu bar, Grid Editor, or Settings with instant realignment of snapped windows.
- **Live Linked Window Resizing**: Dragging an interior edge or corner of a snapped window automatically realigns neighboring snapped windows in real time.
- **Global Keyboard Shortcuts & Native Settings**: Carbon system-wide hotkeys (move, expand, shrink, full grid, undo, toggle editor, cycle presets), interactive shortcut recorder, Launch at Login (`SMAppService`), and an Excluded Apps list.
- **Unit Test Suite (`GridCore`)**: Pure Swift package with automated tests for grid math, multi-monitor coordinate conversion, hit-testing, linked resizing, dynamic mosaic trees, undo history, and JSON persistence.
- **Licensing**: Licensed under the GNU General Public License v3.0 ([LICENSE](LICENSE)).
