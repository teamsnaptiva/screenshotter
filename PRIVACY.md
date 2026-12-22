# Privacy

Screenshotter is built to keep your screen content private.

- **No uploads.** Screenshots and screen recordings are never sent anywhere. There is no cloud feature.
- **No accounts, analytics or telemetry.** The app does not collect usage data or crash reports.
- **Local storage only.**
  - Saved screenshots go to the folder you choose (Desktop by default).
  - Capture history lives in `~/Library/Application Support/Screenshotter/History` and can be limited or cleared in
    Settings ▸ History.
  - Unsaved editor work is autosaved to `~/Library/Application Support/Screenshotter/Autosave` and deleted when you
    close the editor.
  - Recordings are written to `~/Library/Caches/<app identifier>/Recordings` while they run and moved to your save
    folder when you stop. If the app or the Mac stops unexpectedly, the unfinished recording is completed and offered
    at the next launch.
  - Studio recordings (`.screenshotterrec`) contain the screen and camera video, audio and a log of pointer
    positions, clicks and — only when you turn on keystroke badges — the shortcuts you pressed. They stay where you
    save them. Studio projects also keep what you add in the editor: captions, overlays, images you choose for
    backgrounds and logos, processed audio and, for the blurred-desktop background, a copy of your desktop picture.
  - Saved Studio styles (and the images they use) are kept in Application Support.
  - Preferences are stored in the app's user defaults.
- **Text recognition runs on device** using Apple's Vision framework.
- **Captions are transcribed on device** with Apple's Speech framework, which is required to recognize offline;
  languages that cannot be recognized on this Mac are not offered.
- **The only network request** is the Sparkle update check (`appcast.xml` on GitHub Pages, and the release download
  from GitHub when you install an update). It sends the standard Sparkle request with the app version and macOS
  version — no personal data. Turn it off in Settings ▸ Updates. Development builds contain no update feed and never
  connect to the network.
- **Permissions.** Screen Recording is required by macOS to capture the screen. The **microphone** and **camera** are
  requested only when you turn them on for a recording. **Speech Recognition** is requested only when you generate
  captions. **Input Monitoring** is requested only when you turn on
  keystroke badges; key presses are read by a listen-only event tap, are never stored except as the badges in a studio
  recording, and are never read while a password field has focus (secure input). Screenshotter does not request
  Accessibility or location access.
