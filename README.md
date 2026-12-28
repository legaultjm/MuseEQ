# MuseEQ

A native macOS app that finds what stands out in a song, helps you bring it out with EQ, and teaches you why it works.

**Status:** early. The app records what your Mac is playing, loops a section, and lets you adjust an EQ and switch it on and off instantly. It also finds the sounds that lead a song and plays each one alone. The rest of the stand-outs design is not built yet.

The full specification is in [docs/Requirements.md](docs/Requirements.md).

The clickable design is [design/standouts-main-screen.html](design/standouts-main-screen.html). Download it and open it in a browser.

## Requirements

- Apple Silicon Mac, macOS 15 or later
- Xcode 16 or later, with its license accepted

## Build and test

Open `MuseEQ.xcodeproj` and press Run, or:

```bash
xcodebuild -project MuseEQ.xcodeproj -scheme MuseEQ -destination 'platform=macOS' -derivedDataPath build test
```

## Separation model

Finding leads needs the MVSep Mega 53 model, which is not part of this repository. Convert its checkpoint once, with Python, PyTorch and PyYAML installed:

```bash
python Tools/convert_model.py mega.ckpt mega.yaml ~/Library/Application\ Support/MuseEQ/Models/mega53.safetensors
```

## Layout

- `Tools/convert_model.py`: prepares the separation model for the app.
- `MuseEQ/`: app source. Files added here join the app target automatically.
- `MuseEQTests/`: unit tests, run inside the app.
- `Config/Info.plist`: Info.plist keys Xcode does not generate.
