# Screen recording

Screenshotter records the screen with ScreenCaptureKit and encodes with the Mac's hardware video encoder, so a
recording uses little CPU and never uploads anything.

## Starting a recording

- **Record Screen…** (menu bar, all-in-one HUD or its shortcut) shows the capture overlay:
  - drag to record an **area**
  - click a highlighted **window** to record that window (it is followed wherever it moves, even when covered)
  - press Space to turn window highlighting off, then click to record the **whole display**
- **Record Fullscreen** records the display under the pointer.
- A bar appears next to what you record. Choose the microphone, system audio, camera, pointer effects and the mode,
  then press **Record** (Return). Esc cancels.
- While recording, the bar shows the time and lets you stop, pause, mute the microphone, hide the camera, restart or
  discard. The menu bar shows a timer; click it, or press the recording shortcut again, to stop.

## Instant and Studio

| | Instant | Studio |
|---|---|---|
| Result | An MP4, ready when you stop | A `.screenshotterrec` project that opens in the recording editor |
| Camera | A bubble on screen, recorded as you see it | Recorded separately; drop the bubble in a corner to place it there, and change shape, size and corner in the editor |
| Clicks, pointer highlight, keystrokes | Drawn on screen while recording | Recorded as events and drawn when exporting |
| Pointer | The real pointer | Smoothed, resizable, hidden when idle |
| Zoom | — | Suggested from your clicks and typing; add, move, resize or pin each zoom |
| Editing | Trim, export as GIF | Trim, cut, speed, camera layouts, captions, overlays, title cards, chapters, background, frame, audio |

When you record a **window** in Instant mode with the camera or effects turned on, Screenshotter records the window,
camera and events separately and combines them into the MP4 when you stop, because a window stream contains only
the window itself.

## Formats and sizes

- **MP4 (H.264)** plays everywhere. **MP4 (HEVC)** is about a third smaller; Macs without an HEVC hardware encoder
  use H.264.
- **GIF** uses a palette per frame and only stores what changed between frames, so screen recordings stay small.
  Choose 10–24 fps and a width up to 1280 px; turn on dithering for gradients and video.
- **ProRes 4444** keeps transparency, for video editors. Pick the transparent background in the editor to export a
  window floating on nothing.
- Sizes: Native (Retina), 4K, 1440p, 1080p and 720p. Instant recordings are never upscaled. Studio exports are
  scaled to the chosen size, so "1080p" gives 1920 × 1080 for a 16:9 frame.
- Quality levels set the bitrate per pixel: Standard (smaller files), High, Maximum.

## Performance

- ScreenCaptureKit delivers 4:2:0 frames straight to the hardware encoder. Nothing is copied, and a still screen
  sends no frames at all.
- Scaling to the chosen size happens on the GPU inside ScreenCaptureKit.
- Instant recordings are finished by copying the video as is. Only the audio tracks are mixed into one AAC track,
  so stopping stays quick even for long recordings.
- Studio exports render on the GPU (Core Image) with several frames in flight, straight into the encoder's
  YUV format. The background and its shadow are drawn once per export.
- When the Mac gets hot (thermal state serious or critical) a 60 fps recording drops to 30 fps, and returns to 60 fps
  when it cools down. Recording stops by itself if free disk space falls below 512 MB.
- Movies are written in two-second fragments. If the app or the Mac stops unexpectedly, the recording is completed
  at the next launch with everything up to the last fragment.

Measured on an M1 Pro (`RECORDING_BENCHMARKS=1 swift test --filter PerformanceBenchmarks`):

| Task | Time |
|---|---|
| Finish a 5-minute 1080p30 instant recording with two audio tracks | 2.8 s |
| Export a 30 s studio recording, 1080p30 source → 1080p | 4.6 s (6.5× real time) |
| Export a 30 s studio recording, 1440p60 Retina source → 1080p | 9.2 s (3.3× real time; a plain transcode of the same file takes 12.9 s) |

Measured live on the same Mac (built-in 3456 × 2234 Retina display):

| Recording | Result |
|---|---|
| Area 800 × 500 pt (1600 × 1000 px) at 60 fps | 0 dropped frames, movie ready 50 ms after stopping |
| Full screen at native 3456 × 2234, 60 fps, system audio, 30 s | 12.5 % CPU on average, about 74 MB of memory, 0 dropped frames, ready 330 ms after stopping |
| Studio, 5 s, exported to 1080p60 | Export took 1.9 s |

## The Studio editor

The editor has a preview, a multi-track timeline and an inspector of collapsible sections. The block selected on the
timeline shows its own settings at the top of the inspector. Every change can be undone and is saved into the project
as you work.

**Timeline.** Tracks for the recording (trim handles, cuts, waveform), zoom, camera layout, speed, overlays,
captions and chapters. Drag blocks to move them and drag their edges to resize them; edges snap to the playhead and to
other blocks. Drag across the recording to select a part, then cut it or use **Add** to put a block exactly over it.
Magnify the timeline with ⌘+ / ⌘−, the slider or a pinch; playback scrolls along with it.

**Look**
- Backgrounds: colors, gradients, eight built-in wallpapers, your blurred desktop picture (saved when the recording
  starts) or any image.
- Window recordings keep the window's real rounded corners (captured with transparency in HEVC, or ProRes on Macs
  without an HEVC encoder). Optional browser or laptop frames are drawn around the recording.
- Motion blur on fast zooms, pans and pointer moves, with an amount slider.
- Clicks: the pointer presses down on each click; the click effect is a ring, a pulse or nothing, in any color.

**Camera layouts.** Switch between a bubble, camera only, side by side and screen only at any point; changes animate
over 0.4 s.

**Speed.** Play any part from 0.5× to 8× with voices at their normal pitch. **Speed Up Pauses** finds stretches longer
than 2 seconds without pointer movement, clicks, keys or voice and plays them at 4×.

**Captions.** **Generate Captions** transcribes the microphone on this Mac with on-device speech recognition (nothing is
uploaded; the first time, macOS asks for Speech Recognition access). Captions are split into readable lines of up to
42 characters and two lines, at natural pauses. Fix the text in the inspector, drag captions on the timeline, and pick a
bar, pill or word-by-word look, position and size. Exports can show captions in the video, add a subtitle track that
players can turn on, and save `.srt` and `.vtt` files next to the movie.

**Overlays.** **Add Overlay…** opens the frame under the playhead in the annotation tools: arrows, shapes, text,
highlighter, step counters, spotlight and stamps. Overlays stay on the content when the view zooms and fade in and out.
Double-click an overlay on the timeline to edit it.

**Title cards and chapters.** An optional intro and outro with a title, subtitle and logo on the recording's
background, 1–5 seconds each. Chapters are added at the playhead, appear as flags on the timeline, are written into MP4
exports, and **Copy Chapter List** copies `0:00 Title` lines for a video description.

**Audio.** **Enhance voice** removes rumble and room noise, evens out the level and adds clarity, then levels the
microphone to a loudness target: −14 LUFS for social media, −16 LUFS (default) or −19 LUFS for podcasts. System audio
can be levelled to the same target. Processing runs once on this Mac and is kept in the project.

**Styles.** **Style ▸ Save Style…** keeps the background, frame, camera, pointer, captions look, audio and title cards
under a name. Apply a style to any recording, or choose one under **Use for New Recordings** so every new Studio
recording starts with it.

## Privacy and permissions

Microphone, camera and Input Monitoring are only requested when a recording needs them; Speech Recognition only when
you generate captions, and recognition always runs on this Mac. Keystroke badges never show
typing in password fields. See [PRIVACY.md](../PRIVACY.md).

## Automation

```sh
open "screenshotter://record?mode=area|window|fullscreen"
open "screenshotter://record?rect=x,y,width,height&duration=seconds"   # global points, top-left origin
open "screenshotter://record?audio=system,mic&camera=on&fps=30|60&codec=h264|hevc&size=native|2160|1440|1080|720&studio=1"
open "screenshotter://record/pause"     # pauses or resumes
open "screenshotter://record/stop"
open "screenshotter://record/cancel"
```

A `rect` or `duration` starts at once without the setup bar. Options you leave out use Settings ▸ Recording.

## For developers

- `RecordingKit` has no UI. `RecordingRequest` describes a recording and `RecordingResult` describes the outcome.
  Both are `Codable`, so the planned command-line tool and MCP server can use the same contract.
- `RecordingSession` runs the sources: `ScreenSource` (SCStream video and system audio), `MicrophoneSource` and
  `CameraSource` (AVCaptureSession), plus `EventRecorder` for studio recordings. They write through
  `MovieWriter`s that share one `SharedTimeline`. The timeline converts host-clock timestamps to movie time and
  removes paused stretches from every track at once.
- Studio projects play and export through `StudioPlayable`. It is an `AVComposition` of the kept ranges with a
  custom `StudioCompositor` that calls `StudioRenderer` (Core Image on Metal). The editor preview and every export
  use the same renderer.
