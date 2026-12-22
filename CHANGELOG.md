# Changelog

All notable changes to **TesserGrid** will be documented in this file.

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
