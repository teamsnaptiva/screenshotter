# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org).

## [Unreleased]

### Added
- French interface (686 strings), using Apple's French macOS wording.

## [1.2.0] - 2026-12-22

### Added
- Studio editor timeline with tracks for zoom, camera layout, speed, overlays, captions and chapters. Blocks snap to the playhead and to each other, and the timeline can be magnified for long recordings.
- Backgrounds: eight built-in wallpapers, your blurred desktop picture or any image. Window recordings keep the window's rounded corners. Optional browser and laptop frames.
- Motion blur on zooms, pans and pointer moves. Clicks press the pointer down, and the click effect can be a ring, a pulse or nothing, in any color.
- Camera layouts that change over time: bubble, camera only, side by side or screen only.
- Speed changes from 0.5× to 8× with natural-sounding voices, and **Speed Up Pauses** to play quiet stretches at 4×.
- On-device captions from your voice, with editable text and a bar, pill or word-by-word look. Exports can burn them in, add a subtitle track and save SRT and WebVTT files.
- Overlays drawn with the annotation tools, which stay on the content when the view zooms.
- Intro and outro title cards with an optional logo, and chapters written into MP4 exports or copied as a list for video descriptions.
- Voice enhancement (rumble and noise reduction, compression, clarity) and loudness levelling to −14, −16 or −19 LUFS.
- Saved Studio styles that can be applied to any recording or used for every new one.
- Step counters can use uppercase letters, lowercase letters or Roman numerals. Choose a numbering style in the style bar or editor inspector. Existing projects keep their decimal numbers.

### Changed
- The recording editor's inspector is organized in collapsible sections, and the selected timeline block shows its settings at the top.
- The camera bubble stays inside the recorded area while you drag it. In Studio recordings it settles into the nearest corner, and the camera appears in that corner of the movie. The bubble returns to the same corner next time.

### Fixed
- The optional recording benchmark can now generate a five-minute movie when the encoder needs more audio before accepting another video frame.

## [1.1.0] - 2026-12-19

### Added
- Screen recording: record an area, a window or the whole screen at 30 or 60 fps with system audio and the microphone. Pause, resume, restart or discard from the floating controls or the menu bar timer. Recordings are hardware encoded and survive a crash.
- Instant recordings are ready as an MP4 the moment you stop, with an optional camera bubble, click ripples, pointer highlight and keystroke badges. Trim them or turn them into a GIF from the thumbnail.
- Studio recordings open in a new editor: zooms that follow your clicks, a smoothed and resizable pointer, backgrounds, camera shape and position, trimming and cuts. Export MP4 (H.264 or HEVC, 720p to 4K), GIF or ProRes 4444 with transparency.
- Recording shortcuts, a Record tile in the all-in-one HUD, Settings ▸ Recording and `screenshotter://record` URL commands.
- Recordings appear in the capture history.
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

[Unreleased]: https://github.com/teamsnaptiva/screenshotter/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/teamsnaptiva/screenshotter/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.3...v1.1.0
[1.0.3]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.2...v1.0.3
[1.0.2]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/teamsnaptiva/screenshotter/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/teamsnaptiva/screenshotter/releases/tag/v1.0.0
