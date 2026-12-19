# Contributing to Screenshotter

Thanks for helping make Screenshotter better! This guide explains how to get set up and what we look for in
contributions.

## Ground rules

- Be kind. Everyone participating agrees to the [Code of Conduct](CODE_OF_CONDUCT.md).
- **Privacy first.** Never add analytics, telemetry, crash uploaders or any network call other than the Sparkle
  update check.
- **Ship complete features.** No stubs, TODOs, placeholders or "coming soon" UI. If a feature is not finished, keep it
  on a branch. Ideas go in issues.
- Discuss big changes in an issue first so we can agree on the approach before you invest time.

## Getting started

```sh
make bootstrap   # XcodeGen, local signing (Config/Local.xcconfig), git hooks
make run         # build and launch
make test        # all tests
make lint        # swift-format check (also runs in the pre-commit hook)
make format      # fix formatting
```

The Xcode project is generated from `project.yml` — do not commit `Screenshotter.xcodeproj`. Open it with
`open Screenshotter.xcodeproj` after `make project`.

## Project layout

| Path | Contents |
|---|---|
| `App/` | App target: entry point, coordinator, menu bar, main menu, Sparkle |
| `Packages/ScreenshotterKit/Sources/AnnotationKit` | Annotation model, geometry, undo history, renderer |
| `Packages/ScreenshotterKit/Sources/CaptureKit` | ScreenCaptureKit capture, window list, coordinates, scroll stitching |
| `Packages/ScreenshotterKit/Sources/ExportKit` | Encoding, filenames, pasteboard, project files, history, OCR |
| `Packages/ScreenshotterKit/Sources/SettingsKit` | Preferences, shortcuts, URL scheme commands |
| `Packages/ScreenshotterKit/Sources/SharedUI` | Overlay, canvas, toolbars, editor, HUDs, settings, history, onboarding |

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Pull requests

1. Fork and create a branch from `main` (`feature/curved-text`, `fix/loupe-offset`).
2. Keep PRs focused. One feature or fix per PR.
3. Add or update tests:
   - Logic → unit tests in the matching `*Tests` target (Swift Testing).
   - Rendering → `RendererSnapshotTests`. Re-record intentionally changed snapshots with
     `RECORD_SNAPSHOTS=1 make test` and review the PNG diff in your PR.
   - Overlay/editor behaviour → `SharedUITests` (synthetic events). Run with
     `UI_SNAPSHOT_DIR=/tmp/ui make test` to get screenshots of the UI.
4. All user-facing strings go through `L("…")` (SharedUI) or `String(localized:)` (App). Run `Scripts/l10n.py` to
   add new keys to the string catalogs and provide translations you know (see [docs/LOCALIZATION.md](docs/LOCALIZATION.md)).
5. Add VoiceOver labels to new controls and make sure everything works with the keyboard.
6. Add an entry to the `Unreleased` section of [CHANGELOG.md](CHANGELOG.md).
7. `make ci` must pass: it runs lint, the localization check, all tests and a Release build — the same checks as CI. `make bootstrap` installs a pre-push hook that runs it for you.

## Coding style

- Swift 6 with strict concurrency; zero warnings.
- UI types are `@MainActor`. Pass images across tasks with `ImageBox`.
- Prefer small, focused types and value semantics. Document *why*, not *what*.
- Formatting is enforced by `swift format` with the repository's `.swift-format` configuration.

## Reporting bugs

Use the bug report template. Include macOS version, display setup (Retina, external monitors), steps to reproduce
and — if possible — a screenshot or screen recording.

## Security

Please do not open public issues for security problems. See [SECURITY.md](SECURITY.md).
