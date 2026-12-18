<p align="center">
  <img src="https://emroy.github.io/logo.png" width="120" alt="Emroy">
</p>

# Robot

Teach it once. It repeats it.

A native macOS app (Swift + SwiftUI) for repetitive UI tasks:
demonstrate a task once, and the robot repeats it with new data.

## Stack

- **SwiftUI** — app UI
- **RobotCore** (this package) — routine model, variables, approval
  gates, anchor fallback, dry-run planner. Platform-neutral, tested.
- **Recorder** (next spike) — `CGEventTap` for clicks/typing,
  Accessibility API (`AXUIElement`) for element labels,
  ScreenCaptureKit for image-anchor screenshots.
- **Player** (next spike) — `CGEvent` replay, Vision OCR fallback,
  approval-gate pauses, global stop hotkey.

## Run

Open `Package.swift` in Xcode, or:

```sh
swift build
swift test
swift run RobotApp
```

macOS will ask for Accessibility, Screen Recording and Input
Monitoring permissions when recording/replay land.

## Status

Scaffold + core ported from the tested Python prototype.
Recorder/player spike is next.

## CI

GitHub Actions (`.github/workflows/swift.yml`) runs `swift build`
and `swift test` on a macOS runner on every push to `master`, so the
core is verified even without a local Mac build.
