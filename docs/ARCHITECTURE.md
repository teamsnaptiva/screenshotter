# Architecture

Screenshotter is a menu bar app (`LSUIElement`) made of a thin app target and a local Swift package,
`ScreenshotterKit`, split into focused modules.

```
App (Screenshotter.app)
 ├─ AppDelegate        launch, URL events, menu actions
 ├─ AppCoordinator     capture flows, after-capture pipeline, windows, history, URL commands
 ├─ MenuBarController  status item menu (rebuilt on open)
 ├─ MainMenu           menu bar shown while editor/history/settings windows are active
 └─ UpdaterController  Sparkle (only when a feed URL and public key are configured)

ScreenshotterKit
 ├─ AnnotationKit  Annotation model (Codable value types), geometry, hit testing, handles,
 │                 UndoHistory, BeautifyStyle and the Core Graphics AnnotationRenderer
 ├─ CaptureKit     ScreenCaptureService (ScreenCaptureKit), WindowList (CGWindowList), ScreenGeometry,
 │                 PixelSampler, ScrollStitcher, ScreenPermission
 ├─ ExportKit      ImageEncoder (ImageIO/PDF), FilenameTemplate, PasteboardWriter (lazy PNG/TIFF),
 │                 ProjectFile (.screenshotter packages), HistoryStore, TextRecognizer (Vision)
 ├─ RecordingKit   RecordingSession (ScreenCaptureKit stream, microphone and camera capture, MovieWriter on a
 │                 SharedTimeline), MovieFinalizer, studio projects (StudioProject, EventRecorder, CursorTrack,
 │                 ZoomPlanner), the Core Image StudioRenderer/StudioCompositor, MovieExporter and recovery
 ├─ SettingsKit    AppSettings (@Observable, UserDefaults-backed SettingsSnapshot), AnnotationTool,
 │                 keyboard shortcut names, CaptureMode, URLCommand
 └─ SharedUI       AnnotationEditorModel + AnnotationCanvasView (shared by overlay and editor),
                   OverlayController/OverlayView, toolbars, EditorWindowController, HUDs (toast, countdown,
                   all-in-one, quick access, pins, scrolling capture), history, settings and onboarding windows,
                   and Recording/ (RecordingController, live overlays, recording editor, trim window)
```

Screen recording has its own guide: [RECORDING.md](RECORDING.md).

## Capture flow (area)

1. A global shortcut (KeyboardShortcuts, Carbon hot keys — no Accessibility permission) calls
   `AppCoordinator.startCapture(.area)`.
2. `ScreenCaptureService.captureAllDisplays` grabs every display at once with `SCScreenshotManager`. Shareable content
   is cached for two seconds and refreshed when displays change, keeping hotkey-to-overlay latency low. The app's own
   windows are excluded, except pinned screenshots.
3. `OverlayController` shows one borderless panel per display. The frozen image is a `CALayer`; dimming, borders and
   handles are `CAShapeLayer`s, so moving the mouse never redraws the whole screen.
4. After a selection, an `AnnotationEditorModel` is created whose document is the full display image with
   `cropRect` = selection. Resizing the selection only changes the crop, so annotations stay attached to content.
5. Actions (`⌘C`, `⌘S`, `⌘E`, …) finish the overlay. `AnnotationRenderer.renderFlattened` produces the output at
   native pixel scale; the coordinator copies/saves/pins it, records history and shows the quick-access thumbnail.

## Annotation model

- `AnnotationDocument`: base `CGImage`, point scale, annotations, crop rect, beautify style, image-layer assets.
  Coordinates are points with a top-left origin.
- `Annotation`: `AnnotationShape` (enum with associated geometry) + `AnnotationStyle` + lock/hidden flags.
- Every mutation goes through `AnnotationEditorModel`, which records `DocumentState` snapshots in `UndoHistory`.
  Continuous edits (sliders, color panel) are coalesced into one undo step.
- The renderer draws redactions (blur/pixelate, from the base image only) first, then spotlights, then everything
  else in z-order. The same code renders the editor canvas and exported files.

## Persistence

| Data | Location |
|---|---|
| Settings | `UserDefaults` key `settings.v1` (JSON, unknown/missing keys fall back to defaults) |
| Shortcuts | KeyboardShortcuts' own `UserDefaults` keys |
| History | `~/Library/Application Support/Screenshotter/History` (`index.json` + one folder per capture) |
| Autosave | `~/Library/Application Support/Screenshotter/Autosave` (restored after a crash) |
| Projects | `.screenshotter` packages: `document.json` (versioned), `image.png`, `assets/` |
| Recordings | `.screenshotterrec` packages: `manifest.json` (versioned), `edit.json`, `screen.mov`, `camera.mov`, `events.jsonl`, `cursors/` |

## Testing

- `AnnotationKitTests`: geometry, hit testing, handles, document/undo, beautify layout and renderer snapshot tests
  (`__Snapshots__`, re-record with `RECORD_SNAPSHOTS=1`).
- `CaptureKitTests`: coordinate conversions, window parsing, pixel sampling, scroll stitching.
- `ExportKitTests`: filename templates, every image format, project round trips, history store, OCR.
- `SettingsKitTests`: persistence, forward-compatible decoding, import/export, URL commands.
- `RecordingKitTests`: timeline and pause math, size presets, movie writing and finalizing from synthetic media,
  zoom planning, pointer smoothing, studio layout, a rendered-frame snapshot, MP4/ProRes/GIF exports and recovery.
- `SharedUITests`: drives the overlay and editor with synthetic mouse and keyboard events; writes UI screenshots
  when `UI_SNAPSHOT_DIR` is set.
