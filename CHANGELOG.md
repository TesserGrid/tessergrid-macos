# Changelog

All notable changes to **TesserGrid** will be documented in this file.

## [0.3.0] - 2026-12-30

### Added
- **Directional Window Focus** ([#11](https://github.com/TesserGrid/tessergrid-macos/pull/11), thanks `@edequalsawesome`): Focus adjacent visible, resizable standard windows on the current display (`Focus Left`, `Focus Right`, `Focus Up`, `Focus Down`) without rearranging any windows, via the **Snap Front Window → Focus Window** Menu Bar submenu or customizable shortcuts in **Settings → Shortcuts** (unassigned by default). Serializes rapid consecutive focus commands, skips empty grid gaps and excluded apps, tolerates minor 1–4 pt edge overlaps, and keeps front-to-back tie-breaking.
- **Tile Windows with Dwindle** ([#12](https://github.com/TesserGrid/tessergrid-macos/pull/12), thanks `@edequalsawesome`): One-shot action in **Snap Front Window → Tile Windows with Dwindle** and **Settings → Shortcuts → Quick Snap** (unassigned by default) that arranges eligible visible windows using alternating half-splits starting from the display's longer axis (left/right then top/bottom on landscape; top/bottom then left/right on portrait) without modifying your saved grid layout. Respects active margins and gaps, guards against `> 13` windows or tiles smaller than `80 × 80 pt`, preserves Undo history, and reports partial placement counts when apps refuse a move.
- **Opt-In Automatic Window Tiling** ([#13](https://github.com/TesserGrid/tessergrid-macos/pull/13), thanks `@edequalsawesome`): Added an **Automatically Tile Windows** toggle (off by default) in **Settings → General** and the Menu Bar that automatically reflows standard windows on each affected display into its active Desktop grid whenever windows open, close, minimize, hide (`⌘H`), or return. Preserves your current arrangement on enable, resume, cross-display moves, and Desktop switches until the next window change; defers while dragging, editing grids, or using the Quick Snap Overlay; skips excluded apps; and reserves tiles covered by per-app rules.

### Improved & Fixed
- **Directional Focus Reliability**: Distinguished no-neighbor edges (quiet no-op) from actual activation failures, added `AXFrontmost` fallback and multi-window re-raise support for macOS 14+ cross-app focus, extended focus settle verification with `AXMainWindow` and `CGWindowID` fallbacks, cancelled in-flight focus tasks on Pause, and placed the **Focus Window** shortcuts section below **Move Window**.
- **Automatic Tiling Performance & Exclusions**: Filtered `AXObserver` window lifecycle notifications to standard windows (`kAXStandardWindowSubrole`), deduplicated per-PID focus fallback observers, enforced short AX messaging timeouts on all observed windows/apps, eliminated duplicate subrole AX IPC lookups, added 4 pt edge-spillover tolerance for rule-reserved tiles, and unified case-insensitive bundle ID matching across all Excluded Apps checks.
- **Localization & Tests**: Added complete Brazilian Portuguese (`pt-BR`) translations for all new actions, settings, and toast notifications in `Localizable.xcstrings`, and expanded automated test coverage to **71 `GridCore` tests** and **31 app tests**.

## [0.2.2] - 2026-12-29

### Added
- **Move Windows to Specific Workspaces & Desktops** ([#6](https://github.com/TesserGrid/tessergrid-macos/issues/6)): Assign per-Desktop **Move Window** shortcuts and per-App Workspace **Send App** shortcuts in **Settings → Workspaces**, use relative **Move Window to Previous/Next Desktop** shortcuts, or pick any Desktop/App Workspace from the new **Move to Desktop / Workspace** Menu Bar submenu—with configurable *Follow window* and *Re-snap to destination Desktop's grid* options.
- **Per-App Auto-Snap Rules** ([#8](https://github.com/TesserGrid/tessergrid-macos/issues/8)): Automatically snap newly opened windows of chosen apps (with optional window title filtering, tile selection, grid override, and monitor override) via a new **App Rules** tab in Settings—respecting Excluded Apps and Pause mode without fighting manual repositions.
- **Auto-Tile All Open Windows** ([#9](https://github.com/TesserGrid/tessergrid-macos/issues/9)): Arrange all visible, resizable standard windows on the active display into the current regular or dynamic mosaic grid in one action via the Menu Bar or customizable global shortcut.
- **Swap Windows** ([#10](https://github.com/TesserGrid/tessergrid-macos/issues/10)): Swap the focused window's grid position with the adjacent window (Left, Right, Up, Down) via shortcuts or the **Swap Window** Menu Bar submenu with full undo support for both windows.
- **Quick Snap Overlay, Halves/Quarters, Center, Pause & More**: Added the interactive **Quick Snap Overlay** (`⌃⌥Space` — press `1`–`9`/`0`/`A`–`Z`, Arrows, or `⇧+Arrow/Key` to span), **Halves & Quarters** quick-snap actions, **Center Window** (`⌃⌥C`), **Cycle Previous Layout** (`⌃⌥[`), **Pause / Resume TesserGrid** master toggle, **Drag-to-Edge Snapping**, **Restore Original Window Size on Drag (Unsnap)**, **Auto-Realign on Display / Dock Change**, **Overlay Activation Delay**, **Overlay Opacity**, **Show Snap Flash & Toast HUDs**, opt-in daily automatic update checks, and function/numpad/navigation key shortcut support.
- **Full Localization Support (`Localizable.xcstrings`) with Brazilian Portuguese (`pt-BR`)** ([#7](https://github.com/TesserGrid/tessergrid-macos/issues/7)): Extracted all 586 user-facing strings across SwiftUI views, Menu Bar, `NSAlert` dialogs, tooltips, VoiceOver labels/announcements, and `GridCore` display names into an Xcode String Catalog with complete `pt-BR` translations, native pluralization/substitutions, and contributor docs in `README.md`.

### Improved & Fixed
- **Performance Optimizations**: Filtered idle modifier/Escape events directly at the `CGEventTap` when no mouse button is held, throttled high-frequency drag overlay updates with per-display session caching, cached `KeyboardLayoutTranslator` Carbon TIS lookups with input-source invalidation, memoized Settings app names/icons, guarded `@Observable` writes against redundant invalidations, debounced continuous Settings slider writes, bounded window tracking caches, and eliminated redundant AX IPC during window swaps and live linked resizes.
- **Multi-Monitor, Quick Snap, Updater & Reliability Fixes**:
  - Fixed moving windows to another monitor's active Space, cross-display coordinate projection across mixed Regular/Mosaic grids, `followWindow = false` return stepping when Mission Control direct shortcuts are disabled, and overlapping synthetic drag races.
  - Fixed `UpdateDownloadCoordinator` progress callback races, hardened download/release URL path validation against dot-segment traversal, and avoided suppressing automatic update retries after offline startup failures.
  - Fixed `WindowManager.swap` on multi-track spans and fixed-size windows, post-drop settle handling on non-resizable windows, `dragActivationDelayMs` reveal when pausing the mouse, `AXObserver` retries for late-initializing apps, smaller-monitor unsnap size clamping, and skipping minimized/full-screen windows during display realignments.
  - Fixed Quick Snap Overlay dismissal on focus loss/Settings open, AZERTY top-row digit key resolution, hover overwrite protection during Shift-spanning, and VoiceOver tile/navigation announcements.
  - Fixed Settings **General** toolbar icon stuck focus ring, Shortcut Recorder hotkeys staying paused on window focus loss, `BufferedTextField` commit-on-teardown & focused Reset (`×`), Pause mode Menu Bar/action gating, shared-Spaces Menu Bar deduplication, and synchronous flush of debounced settings on app quit.

## [0.2.1] - 2026-12-28

### Added
- **Update Progress Popup**: Clicking **Install & Relaunch** now opens a dedicated floating progress window displaying live download progress (loading bar, bytes downloaded, and percentage), a **Cancel** button, verification/installation status, and a **Relaunching TesserGrid…** message before restarting.

### Improved & Fixed
- **Updater Performance & Security**: Replaced byte-by-byte `@MainActor` download loops with chunked `URLSessionDownloadTask` streaming to disk (with a 100 MB cap and HTTPS-only redirects), moved SHA-256 verification off the main thread, added Team ID verification for signed builds, fixed stderr pipe draining in `runProcess`, and hardened the relaunch swap script.
- **Settings Responsiveness & Accessibility**: Added buffered text fields for Desktop and App Workspace names (fixing space entry and eliminating per-keystroke disk writes), cached running-app & Mission Control shortcut lookups, added VoiceOver phase announcements and readable SF Symbol names, expanded remove-chip hit targets, and improved Increase Contrast styling.
- **Workspace & Space Reliability**: Batched `AppleSymbolicHotKeys` checks, cancelled overlapping Space switches, cleared dangling layout IDs on layout reset, deduplicated default shortcuts on settings reset, included stale Desktop names/shortcuts in unused-override pruning, and prevented hiding all apps when no assigned workspace apps are running.

## [0.2.0] - 2026-12-28

### Added
- **Hybrid Named Workspaces & Desktops** ([#5](https://github.com/TesserGrid/tessergrid-macos/issues/5)): Added a new **Workspaces** tab in Settings combining two complementary workflows:
  - **App Workspaces**: Create named contexts (with starter templates like *Work* `⌥W` and *Comms* `⌥C`) that pair a grid layout, optional pinned apps (with optional *Hide other apps on switch* focus mode), and a 1-keystroke global shortcut with zero macOS Space animation delay.
  - **Desktops (Custom Names & Shortcuts)**: Rename your native macOS Mission Control Desktops (replacing generic `Desktop 1 / Desktop 2` labels across the Menu Bar, Drag-to-Snap HUD, Grid Editor, and Settings) and assign optional custom keyboard shortcuts to jump straight to them (with direct 1-hop switching via macOS Mission Control shortcuts and automatic Move Left/Right fallback).
- **Multi-Monitor Menu Bar Workspace Indicator**: Added a **Show Active Workspace Name in Menu Bar** option that displays your active App Workspace or every monitor's active Desktop side by side (e.g., `Work · Docs`) in left-to-right display order, plus a **Workspaces** switcher menu in the Menu Bar.
- **Schema v3 Persistence & Test Coverage**: Persisted custom Desktop names, Desktop shortcuts, App Workspaces, and Menu Bar indicator preferences with backwards-compatible v1/v2 JSON migration, safe layout deletion, stale Space pruning, cross-shortcut conflict deduplication, and expanded `GridCoreTests` (64 tests) and `TesserGridTests` (20 tests).

## [0.1.7] - 2026-12-26

### Fixed
- **Bundle Version Reporting After Updates**: Switched `CFBundleShortVersionString` and `CFBundleVersion` in `App/Resources/Info.plist` from hardcoded values to `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` so installed updates display the new version correctly and no longer re-prompt after **Install & Relaunch**.
- **Release Bundle Version Check**: Added an automated `Info.plist` version assertion to `.github/workflows/release.yml` so packaged releases always match their Git release tag.
- **Non-Finite Value Hardening (`GridCore`)**: Guarded `GridLayout`, `SplitNode`, `FrameCalculator`, `ZoneHitTester`, and `AppSettings` against `NaN` and `±Infinity` coordinates, ratios, snap steps, margins, and thresholds.
- **Release Code Signing Keychain**: Fixed temporary keychain search list handling in `.github/workflows/release.yml`.

### Improved
- **Expanded `GridCore` Test Suite**: Grew automated Swift Testing coverage from 36 to **63 tests across 9 suites** (including deterministic seeded property/invariant tests, multi-monitor coordinate involutions, and verbatim Linux/Windows JSON bundle interop) compiling cleanly under `-warnings-as-errors`.
- **CI & Release Tooling**: Upgraded GitHub Actions workflows to Node 24-compatible `actions/checkout@v7`.

## [0.1.6] - 2026-12-23

### Added
- **Default & Custom Grid Grouping**: Grouped grids into **Default** and **Custom** sections in **Settings → Grid & Spacing**, the Interactive Grid Editor preset picker, and the Menu Bar **Switch Layout** menu (with automatic migration for existing saved states). Editing and saving a built-in Default preset now automatically forks a new Custom grid so factory defaults stay intact.
- **Interactive Grid Editor Undo & Redo**: Added **Undo (`⌘Z`)** and **Redo (`⇧⌘Z`)** buttons and a 50-step edit history covering discrete actions and coalesced divider drags, spacing sliders, and layout renames.
- **Interactive Grid Editor Tooltips**: Added crisp, unclipped hover tooltips to all buttons, icons, menus, pickers, sliders, and tile controls in the Interactive Grid Editor.
- **Reset Options & Reset Grids**: Added **Reset Options…** in **Settings → General** (restoring all preferences, shortcuts, and excluded apps while keeping custom grids) and **Reset All Grids** in the Interactive Grid Editor (restoring factory presets while keeping preferences), both behind confirmation prompts.
- **Destructive & Unsaved-Edit Confirmations**: Added confirmation prompts before deleting a grid, before switching grids/monitors/templates or closing (`Cancel`/`Esc`/toggle shortcut) with unsaved edits in the Grid Editor, and before applying a grid from Settings or the Menu Bar while the editor has unsaved changes.
- **Shortcut Conflict Indicators & Spacing Note**: Surfaced global hotkey registration conflicts with warning indicators in **Settings → Shortcuts**, and clarified in **Settings → Grid & Spacing** that spacing applies per grid preset.

### Fixed
- **Multi-Monitor Assigned Grid Selection**: Fixed an issue in **Settings → Grid & Spacing** where selecting another monitor did not display its currently assigned grid (synchronously updates Space selection, refreshes displays/Spaces on reopen and live Mission Control changes, normalizes Display UUID lookups, and disambiguates duplicate monitor names).
- **Primary Monitor Default Isolation**: Changing the primary monitor's default grid no longer overwrites the fallback layout for unassigned secondary monitors.

## [0.1.5] - 2026-12-22

### Added
- **One-Click In-App Updates (`Install & Relaunch`)**: When **Check for Updates…** finds a newer GitHub Release, TesserGrid can now download the Universal ZIP directly, verify its `SHA-256` checksum, bundle identifier, and code signature, atomically swap `TesserGrid.app` with automatic rollback on failure, and relaunch itself — available from the update alert, Menu Bar, **Settings → General**, and **Settings → About**.
- **Persistent Code Signing Across Releases**: Added persistent certificate signing support in `.github/workflows/release.yml` (plus `scripts/setup-signing-cert.sh` and `scripts/sign-app.sh`) so macOS preserves Accessibility permissions across future app updates without re-prompting.

## [0.1.4] - 2026-12-22

### Added
- **Toggle Lock Grid Layout Shortcut (`⌃⌥L`)**: Added a customizable global shortcut to lock/unlock grid dividers on the fly with Liquid Glass toast feedback, plus a subtle lock badge in the drag-to-snap overlay HUD when locked.
- **Active Workspace Badge in Drag-to-Snap HUD**: Displays the active macOS Space name (e.g., `Desktop 2`) alongside the layout name in the bottom overlay HUD pill.
- **Custom Sweep-Span Modifier**: Added a **Sweep-Span Key** picker in **Settings → General** (`Automatic`, `Option`, `Shift`, `Control`, or `Command`) with automatic collision avoidance against the drag activation key.
- **Unused Workspace Override Cleanup**: Added a **Clear Unused Overrides** action in **Settings → Grid & Spacing** to prune persisted layout overrides belonging to deleted macOS Spaces.

## [0.1.3] - 2026-12-22

### Added
- **Per-Workspace (macOS Space) Grid Layouts** ([#4](https://github.com/TesserGrid/tessergrid-macos/issues/4)): Assign a distinct grid layout to each macOS Desktop Space on every monitor (with automatic fallback to monitor defaults). Includes Space-switch detection (`SpaceManager`), Space-scoped window realignment and linked resizing, active workspace indicators in the Menu Bar and Grid Editor HUD, and a **Workspace** selector with monitor-default inheritance/reset in **Settings → Grid & Spacing** (schema v2 with seamless v1 JSON migration).
- **Lock Grid Layout & Sweep Protection** ([#1](https://github.com/TesserGrid/tessergrid-macos/issues/1)): Added a persisted **Lock Grid Layout** toggle in the Menu Bar and **Settings → General** that blocks automatic grid divider resizing outside the Grid Editor while keeping Drag-to-Snap and sweep-spanning active. Mid-drag sweep/trigger modifiers also immediately block grid divider mutations.
- **Native macOS 26+ Liquid Glass Styling** ([#2](https://github.com/TesserGrid/tessergrid-macos/issues/2)): Adopted SwiftUI `.glassEffect` across floating HUD pills, snap badges, toast notifications, divider readout pills, and the Grid Editor toolbar on macOS 26+, with automatic `.regularMaterial` fallback on macOS 15 and full parity for Reduce Transparency and Increase Contrast.

### Fixed
- **Prevented Accidental Resizing While Sweeping / Dragging** ([#3](https://github.com/TesserGrid/tessergrid-macos/issues/3)): Tightened `DragMonitor.isAnchoredEdgeResize` to require non-resized axes to remain stationary, verified pointer proximity to the resized window border (`isPointerNearResizedEdge`), and suppressed `LinkedResizeSession` whenever drag-to-snap or sweep modifier keys are held.
- **Release Workflow Validation**: Removed invalid `secrets.*` expressions inside step-level `if:` clauses in `.github/workflows/release.yml`.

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
