# MuseEQ

A native macOS app that finds what stands out in a song, helps you bring it out with EQ, and teaches you why it works.

**Status:** early. The app records what your Mac is playing, loops a section, and lets you adjust an EQ and switch it on and off instantly. Stand-outs are not built yet.

The full specification is in [docs/Requirements.md](docs/Requirements.md).

The clickable design is [design/standouts-main-screen.html](design/standouts-main-screen.html). Download it and open it in a browser.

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
