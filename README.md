# MuseEQ

**Hear what makes a song great, bring it out, and learn why it works.**

MuseEQ is a native macOS app that records whatever your Mac is playing, pulls the song apart into its elements (vocals, drums, bass, synth, guitar), and shows where each one lives. It explains why an element can stand out in the part you are looping, suggests EQ changes measured from *that recording*, and lets you compare the result instantly.

![MuseEQ showing a rock song: every element color-coded on one frequency graph, brackets marking each range, and the whole EQ as sliders](docs/images/whole-eq.png)

> Swift 6 · SwiftUI · Core Audio · Metal Performance Shaders Graph · Accelerate · no third-party packages

## Why

Most equalizers ask you to know that "presence" is around 3 kHz. MuseEQ starts from the other end: pick the thing you love in the song, and it shows you where that sound is, what is covering it, and which change would help. The aim is to enjoy the song more and come away understanding why.

## Features

### Pick an element, hear it alone

Choose the synth and it plays by itself. The graph shows its frequencies and the notes it plays, and dashed cards suggest points you can add with a click. Every suggestion and explanation is worked out from the recording, not taken from a preset per instrument.

![The synth chosen in a techno track: its notes, two suggested EQ points, and an explanation of why it can stand out](docs/images/element-alone.png)

### Three ways to look at the sound

- **Whole section**: how strong each frequency is across the loop.
- **Most heard**: what stays with the listener, using a model of hearing that accounts for loudness, masking and held notes.
- **Live**: the spectrum moving with the music.

The brackets under the graph always follow the view you are in, so each one fits the shape above it.

![Live view while a loop plays, with a bracket following each element](docs/images/live.png)

### Open the drums or vocals into parts

A drum kit is one element until you want more. Open it to work on the kick, snare, toms or hi-hat separately. Vocals open into lead and backing in the same way.

![A drum kit opened into kick, toms, snare, hi-hat and other drums](docs/images/drum-parts.png)

### Compare instantly

Loop any section and switch between **no EQ**, **one element's EQ** and the **full EQ** without a gap, on one element or on everything. Loudness matching is there for when you want to be sure that better isn't just louder.

### Fit it to real hardware

Load a headphone correction curve, combine it with your song's EQ, and fit both to the limits of a real device. MuseEQ looks for the closest settings within its bands, ranges and step sizes, and tells you how far off they are.

<img src="docs/images/device-fit.png" width="620" alt="A headphone curve and the song's EQ combined into the ten bands of a FiiO QX13">

### Take it with you

Export the full EQ as:

- a settings file for the **FiiO QX13** or **RME ADI-2 Pro FS R**
- `ParametricEQ.txt`, the text format used by AutoEq and Equalizer APO
- a readable page listing every change, which element it was for, and how to load it

## How it works

```mermaid
flowchart LR
    A[System audio] -->|Core Audio process tap| B[Lossless recording]
    B -->|MPSGraph separation| C[Elements]
    C --> D[Hearing model and note detection]
    D --> E[Explanations and suggestions]
    E --> F[Parametric EQ]
    F --> G[Loop and compare]
    F --> H[Device fit and export]
```

Some of the parts that were interesting to build:

- **Unaltered capture.** A Core Audio process tap reads the output device's own stream. The more common global mix turned out to be resampled even when the sample rates matched.
- **Source separation on the GPU, in Swift.** The app runs a band-split RoFormer model with MPSGraph in half precision. Its output matches the PyTorch original to at least 50 dB below each sound, and 20 seconds of music takes 0.7 seconds of model time instead of 2.3 (measured on an M5 Max).
- **A picture of what you hear, not just what is there.** "Most heard" uses equal-loudness contours, masking between sounds and the build-up of loudness over time. It also credits a note's overtones to the pitch you actually hear.
- **EQ maths in 64-bit.** Filters run as double-precision biquads through Accelerate, and a flat EQ skips processing entirely.
- **Constrained fitting.** Bands from the song and the headphone curve are merged and refined to stay as close as possible to the target within a device's limits.
- **An interface that teaches.** One color per element everywhere, and a small animation whenever a selection changes, larger when the app made the change for you.

About 7,400 lines of Swift, with more than 100 automated tests covering the filters, analysis, device fitting, export files and interface logic.

## Status

Working today: recording, separation, looping, element-by-element EQ, all three views, headphone curves, device fitting and export.

Still to come:

- marking a song's standout moments on a timeline
- saving a whole session, and reusing an EQ on another song
- loading the exported files on both devices (the FiiO file has been read correctly by FiiO's own web code, but neither device has been tried)

This is a personal project. The full specification is in [docs/Requirements.md](docs/Requirements.md), and an early clickable design is in [design/standouts-main-screen.html](design/standouts-main-screen.html) (download it and open it in a browser).

## Build it

You need an Apple Silicon Mac with macOS 15 or later, and Xcode 16 or later.

Open `MuseEQ.xcodeproj` and press Run, or build and test from a terminal:

```bash
xcodebuild -project MuseEQ.xcodeproj -scheme MuseEQ -destination 'platform=macOS' -derivedDataPath build test
```

macOS asks for permission to record system audio the first time you record.

### Separation model

Finding elements needs the MVSep Mega 53 model, which is **not included**: its weights were released without a stated license. Without it you can still record, loop and use the EQ on the whole song.

If you have the checkpoint, convert it once with Python, PyTorch and PyYAML installed:

```bash
python Tools/convert_model.py mega.ckpt mega.yaml ~/Library/Application\ Support/MuseEQ/Models/mega53.safetensors
```

### Project layout

| Folder | What's in it |
|---|---|
| `MuseEQ/Capture`, `MuseEQ/Recorder` | Recording system audio, and the list of recordings |
| `MuseEQ/Separation` | The separation model, and what it says about each element |
| `MuseEQ/EQ` | Filters, spectrum and hearing analysis, device fitting, export |
| `MuseEQ/Loop` | The main screen: graph, element bar, player |
| `MuseEQTests` | Tests |
| `Tools` | Converts the separation model |

## License

MuseEQ's code is available under the [MIT License](LICENSE). The separation model is a separate work, is not part of this repository, and is not covered by it.

MuseEQ is not affiliated with FiiO, RME or any other company named here.
