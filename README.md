# MuseEQ

A native macOS app for source-aware EQ: record what your Mac is playing, identify the instruments and vocals, and adjust them in an A/B loop.

**Status:** project skeleton. The app opens an empty window; no features are built yet.

The full specification is in [docs/Requirements.md](docs/Requirements.md), written under the earlier name "SourceEQ".

## Requirements

- Apple Silicon Mac, macOS 14.2 or later
- Xcode 16 or later, with its license accepted

## Build and test

Open `MuseEQ.xcodeproj` and press Run, or:

```bash
xcodebuild -project MuseEQ.xcodeproj -scheme MuseEQ -destination 'platform=macOS' -derivedDataPath build test
```

## Layout

- `MuseEQ/`: app source. Files added here join the app target automatically.
- `MuseEQTests/`: unit tests, run inside the app.
- `Config/Info.plist`: Info.plist keys Xcode does not generate.
