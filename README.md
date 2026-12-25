<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Screenshotter icon">
</p>

<h1 align="center">Screenshotter</h1>

<p align="center">
  Fast, private screenshots with powerful annotations — a native macOS app.<br>
  Open source (MIT). Nothing is ever uploaded.
</p>

<p align="center">
  <a href="https://github.com/teamsnaptiva/screenshotter/actions/workflows/ci.yml"><img src="https://github.com/teamsnaptiva/screenshotter/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License">
</p>

---

## Install

```sh
brew trust teamsnaptiva/tap        # Homebrew asks you to trust third-party taps once
brew install --cask teamsnaptiva/tap/screenshotter
```

Or download the latest notarized `.dmg` from [Releases](https://github.com/teamsnaptiva/screenshotter/releases).
Screenshotter updates itself with [Sparkle](https://sparkle-project.org) (you can turn this off in Settings ▸ Updates).

On first launch, allow **Screen Recording** in System Settings ▸ Privacy & Security — macOS requires it for any
screenshot app — then relaunch.

## Features

**Capture**
- Area capture with a frozen screen, pixel loupe with HEX and RGB color picking, size readout and 8 resize handles
- Separate area and window capture modes — press Space to switch between them
- Window capture with or without the window shadow
- Fullscreen, timed (3/5/10 s), repeat-last-region and **scrolling capture** (stitched automatically, sticky headers handled)
- **Text capture (OCR)** in many languages, plus QR/barcode detection — all on device
- All-in-one capture HUD, global shortcuts for everything, multi-display and Retina aware

**Annotate**
- Directly on the frozen screen, or in a full editor window
- Arrow (straight, curved, double, open), line, rectangle, ellipse, pen, highlighter, text (plain / outline / pill),
  numbered step counters (round or square, filled or outlined), blur, pixelate, spotlight, magnifier, emoji stamps, pixel ruler, image layers
- Everything stays editable: select, move, resize, restyle, reorder, lock, hide; snapping guides; full undo/redo
- Beautifier: gradient/solid backgrounds, padding, rounded corners, shadow and social aspect ratios
- Crop, zoom, re-editable `.screenshotter` project files, autosave and crash recovery

**Record**
- Record an area, a window (followed wherever it moves) or the whole screen at 30 or 60 fps, with system audio and
  your microphone (with Voice Isolation)
- **Instant** mode: the MP4 is ready the moment you stop. **Studio** mode: an editor with zooms that follow your clicks,
  a smoothed pointer, backgrounds, trimming and cuts
- Studio extras: wallpapers and your blurred desktop, window shadows and rounded corners, browser and laptop frames,
  motion blur, animated clicks, camera layouts over time, speed changes and automatic pause speed-up, on-device captions
  (burned in, subtitle track, SRT/VTT), annotation overlays, intro/outro cards, chapters, voice enhancement with
  loudness levelling, and reusable styles
- Camera bubble you can move, resize and shape (circle, rounded square, square), click ripples, pointer highlight
  and keystroke badges
- Export MP4 (H.264 or HEVC, from 720p to 4K), GIF, or ProRes 4444 with a transparent background
- Hardware encoding, pause/resume, restart, automatic recovery after a crash — see [docs/RECORDING.md](docs/RECORDING.md)

**Output**
- Copy, save (PNG, JPEG, HEIC, WebP, AVIF, TIFF, PDF), Save As, pin to screen, share, drag the floating thumbnail into any app
- Filename templates (`{date}`, `{time}`, `{app}`, `{counter}`, `{width}`, `{height}`), optional 1× downscaling
- Searchable local history (search the text inside your screenshots)

**Make it yours**
- Rebind every shortcut, reorder and hide tools, edit the color palette, choose what happens after each capture
- Light/dark/system appearance, compact or regular toolbars, menu bar icon styles
- English, French and Turkish, VoiceOver labels, full keyboard control

## Keyboard shortcuts

| Action | Default |
|---|---|
| Capture area | ⌘⇧2 |
| Capture fullscreen | ⌘⇧1 |
| Window, scrolling, text, repeat, record, all-in-one, history | assign in Settings ▸ Capture |

Press the recording shortcut again (or click the timer in the menu bar) to stop a recording.

While the loupe is visible, press `C` to copy the color as HEX (`#3A7BFF`) or `⇧C` to copy it as CSS RGB (`rgb(58, 123, 255)`).

In the capture overlay: `⌘C` copy · `⌘S` save · `⇧⌘S` save as · `⌘E` editor · `⌘P` pin · `⌘T` copy text ·
`⏎` default action · `Esc` cancel · `Space` switch between area and window capture · arrows move the selection (`⌥` resizes, `⇧` × 10) ·
`V A R O L P H T N B X S M E U` choose tools · `⌘Z / ⇧⌘Z` undo/redo.

## Automation (URL scheme)

Works with Raycast, Alfred, Shortcuts and shell scripts:

```sh
open "screenshotter://capture?mode=area"                       # area | window | fullscreen | scrolling | text
open "screenshotter://capture?mode=fullscreen&delay=3&action=copy,save"
open "screenshotter://capture?rect=0,0,1280,800&action=editor" # global points, top-left origin
open "screenshotter://capture?mode=scrolling&rect=0,80,900,700&duration=8&action=editor"  # scripted scrolling capture
open "screenshotter://repeat?action=pin"
open "screenshotter://all-in-one"
open "screenshotter://open?path=~/Desktop/image.png"
open "screenshotter://history"
open "screenshotter://settings"
```

`action` accepts `copy`, `save`, `editor` and `pin` (comma separated); without it your After Capture settings apply.

Recordings:

```sh
open "screenshotter://record"                                   # pick an area or window
open "screenshotter://record?mode=fullscreen&audio=system,mic"
open "screenshotter://record?rect=0,0,1280,720&duration=15"     # starts at once, stops after 15 s
open "screenshotter://record?mode=fullscreen&studio=1&camera=on&fps=60&size=1080"
open "screenshotter://record/pause"                             # pauses or resumes
open "screenshotter://record/stop"
open "screenshotter://record/cancel"
```

## Privacy

Screenshotter has no accounts, analytics or telemetry and never uploads images or recordings. Captures, recordings,
history and settings stay on your Mac. The only network request is the optional Sparkle update check. See [PRIVACY.md](PRIVACY.md).

## Building from source

Requirements: macOS 14+, Xcode 16 or later.

```sh
git clone https://github.com/teamsnaptiva/screenshotter.git
cd screenshotter
make bootstrap   # installs XcodeGen if needed, configures local signing, generates the project
make run         # builds and launches the app
make test        # runs unit, renderer snapshot and UI interaction tests
```

`make bootstrap` signs local builds with your Apple Development certificate when you have one, so macOS keeps the
Screen Recording permission between builds. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the code is organized.

## Contributing

Contributions are welcome — bug reports, translations, features and docs. Please read
[CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md). Good first issues are labeled
[`good first issue`](https://github.com/teamsnaptiva/screenshotter/labels/good%20first%20issue).

## License

[MIT](LICENSE) © The Screenshotter Contributors
