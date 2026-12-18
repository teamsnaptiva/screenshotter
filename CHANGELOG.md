# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org).

## [Unreleased]

### Added
- Press ⇧C while the loupe is visible to copy the color as CSS RGB. C still copies HEX.
- Four directional arrows, a magnifying glass and a bullseye in the stamp menu and editor inspector.
- Step counter badges can be a circle, rounded square or square, and filled, outlined or just the number. Pick them in the style bar or the editor inspector; older projects keep their round filled badges.

## [1.0.3] - 2026-12-16

### Fixed
- Only formats this Mac can write are offered. AVIF is hidden on Macs whose ImageIO cannot encode it, and a previously chosen unsupported format falls back to PNG instead of failing to save.

## [1.0.2] - 2026-12-16

### Changed
- Area and window capture are now clearly separate: area mode shows only the crosshair, window mode highlights windows, and Space switches between them. Highlighting windows in area mode is an option in Settings › Capture.

### Fixed
- The app no longer quits when a click finishes the overlay (window capture, text capture and scrolling-capture area selection).
- Window capture and window snapping no longer pick the Dock's invisible full-screen window instead of the window under the pointer.
- Removed layout constraint warnings from the overlay labels.

## [1.0.1] - 2026-12-16

### Added
- WebP (lossy, or lossless at 100 % quality) and AVIF output formats.
- Project website at https://teamsnaptiva.github.io/screenshotter/.

### Fixed
- The editor inspector no longer grows wider than its panel and covers the zoom controls.
- Copy Text no longer fails with `CRImageReaderError` on macOS releases whose accurate text recognizer stops working after its first use; recognition falls back to the fast recognizer automatically.
- A "Recognizing text…" notice is shown while text recognition runs.

### Changed
- The accurate text recognizer runs in a short-lived helper process with a four-second budget; if macOS is slow or fails, the fast recognizer answers immediately and the app never stalls.
- History search indexing uses the fast recognizer, keeping the Neural Engine free for interactive recognition.
- The editor shows the compact style bar only when the inspector is hidden, so style controls are not duplicated.

## [1.0.0] - 2026-12-16

### Added
- Area capture on a frozen screen with pixel loupe, HEX color picker, size readout, handles, keyboard nudging and window snapping.
- Window (with optional shadow), fullscreen, timed, repeat-last-region and scrolling capture with automatic stitching.
- On-device text recognition (OCR) and QR/barcode detection.
- In-place annotation toolbar and a full editor: arrows (curved, double, open), lines, rectangles, ellipses, pen,
  highlighter, text styles, step counters, blur, pixelate, spotlight, magnifier, emoji stamps, pixel ruler and image layers.
- Selection, transform handles, snapping guides, layers with lock/hide, undo/redo, copy/paste of annotations.
- Beautifier with gradient and solid backgrounds, padding, rounded corners, shadow and aspect ratios.
- Crop, zoom, re-editable `.screenshotter` projects, autosave and crash recovery.
- Copy, save (PNG/JPEG/HEIC/TIFF/PDF), Save As, pin to screen, share, quick-access thumbnail with drag and drop.
- Searchable local capture history.
- `screenshotter://` URL scheme for automation, including scripted scrolling capture.
- Fully configurable shortcuts, toolbar, palette, after-capture actions, appearance and filename templates.
- English and Turkish localization, VoiceOver labels and keyboard control.
- Sparkle updates, notarized DMG and Homebrew cask.

[Unreleased]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.3...HEAD
[1.0.3]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.2...v1.0.3
[1.0.2]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/teamsnaptiva/screenshotter/releases/tag/v1.0.0
