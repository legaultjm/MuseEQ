# SourceEQ — Requirements Document

**Version:** 1.1 (Canonical)  
**Date:** 2026-12-28  
**Target:** Native macOS app for interactive source-aware EQ on captured system audio

## 1. Purpose and Goals

Create a native macOS application that:

- Intercepts live system audio output (Tidal desktop, YouTube/browser, any app).
- Records a session of the audio stream.
- Identifies musical sources (instruments and vocals) in the stream against a timeline.
- Allows the user to interactively adjust the sound signature of those sources using a high-quality parametric EQ.
- Provides immediate Before/After (A/B) listening of adjustable segments without manually restarting the original player.
- Helps the user learn the relationship between what they hear, the source of the sound, the relevant part of the EQ curve, and the type of parametric adjustment to make.
- Supports plain-language descriptive adjustments that map to obvious qualities of each source.
- Exports settings in formats compatible with external hardware EQ devices and provides a human-readable explanation of the changes.

The system is designed for an M5 Max (128 GB) but should run well on other Apple Silicon Macs.

## 2. Audio Capture and Session Recording

### Capture
- Use Core Audio Process Tap API (`AudioHardwareCreateProcessTap`) for driverless interception of system audio output on macOS 14.2+.
- Requires System Audio Recording entitlement.
- Must capture from Tidal desktop and YouTube/browser (and any other system audio).
- High-fidelity path: no unnecessary resampling or quality loss in the capture itself.

### Session Recording
- User starts a **Session**. Recording begins.
- User starts the track in their player.
- System records the full session (support up to at least 5 minutes of stereo audio).
- While recording, the system identifies sources in near real-time (chunked analysis) and marks them on a timeline.
- User stops the session when sufficient material has been captured.
- The recorded session is the basis for all subsequent analysis, looping, and adjustment.
- Session can be retained for the duration of the adjustment workflow.

## 3. Source Separation and Identification

### Model
- **Default / starting model**: HTDemucs 6-stem (`htdemucs_6s` or best available fine-tuned equivalent).
  - Stems: vocals, drums, bass, guitar, piano, other.
- Separation layer must be modular / swappable.
- Open to well-supported, higher-quality alternatives that remain practical (fast enough) on the target hardware:
  - BS-RoFormer or Mel-Band RoFormer multi-stem checkpoints.
  - Future models (e.g. DeFormer-style with more stems) when they have solid MLX/Apple Silicon support.
- Prefer models with good real-time or near-real-time performance on M5 Max for the intended segment lengths.

### Analysis Behavior
- Separation is performed on the recorded session audio (not continuous live inference during original playback).
- During the recording phase, run chunked separation so sources can be identified and marked on the timeline as the music plays.
- Timeline shows where in the audio stream each source is detected/active.
- **Source presence strength** is shown on the timeline (e.g. opacity, height, or intensity of markers) so the user can see when a stem is strongly present vs weakly detected.
- After the session is stopped, the user can jump to any part of the recorded session for detailed A/B work.
- Support for more than 4 stems is required (6-stem is the V1 target).

### Performance Expectation (M5 Max 128 GB)
- 10–30 second segments: well under 1 second once model is warm.
- Full 5-minute session: a few seconds.
- Compute and memory are not limiting factors.

## 4. Interactive EQ Workflow and A/B Looping

### Workflow
1. Start Session recording.
2. Start track in player.
3. Observe real-time source identification and timeline markers.
4. Stop Session (and stop original track).
5. Jump to the desired region of the session.
6. Select start point and loop period (selectable 10–30 seconds).
7. Enter A/B Loop mode for that segment.
8. Select sources active in the period and apply adjustments.
9. Instantly switch between Before (original) and After (EQ applied) while the segment loops.
10. Iterate on multiple sources. EQ adjustments are additive / merged.
11. When satisfied, pick a new segment within the same session and repeat.
12. Save or load EQ settings at any time.

### A/B Details
- The selected segment becomes a seamless loop.
- Immediate A/B switch (Before vs After) without restarting the original player or seeking manually.
- **Pre-render the After buffer** for the active loop so switching is sample-accurate and instantaneous, even with multiple bands and sources.
- User can pick different sources within the same loop period.
- Sample period is selectable from 10 to 30 seconds.
- **Solo / Mute** per source inside the A/B loop (core feature) for faster diagnosis and isolation.
- **Reset source** and **Reset all** actions available at any time (distinct from loading a saved preset).

### Learning / Interactive Aspect
- User can see the part of the EQ curve that is being adjusted.
- Clear visual connection between:
  - What is heard in the music
  - The identified source (instrument / voice)
  - The relevant region of the EQ curve
  - The type of parametric adjustment being made
- Visual EQ (parametric) is always visible and compared to a 0 / flat baseline.

## 5. EQ Engine and DSP Requirements

### Quality Requirements (Audiophile / Zero Unintended Loss)
- Double-precision RBJ biquad coefficient calculation.
- Accelerate framework `vDSP_biquadD` for processing.
- 32-bit float audio path.
- Exact sample-rate matching (no unnecessary resampling).
- Clean bypass path when EQ is flat or disabled — no residual processing or quality loss from the pipeline itself.
- Process Tap capture should introduce no measurable quality degradation beyond the inherent limits of the API.

### EQ Structure
- Per-source parametric EQ bands.
- Global low-shelf and high-shelf (V1 feature, not future).
  - On ADI-2 Pro FS R: shelves are handled by the hardware (no reservation needed).
  - On FiiO QX13: reserve two parametric points for the shelves.
- All adjustments are additive / merged across sources.
- Support for plain-language descriptive commands that map to parametric moves:
  - Overall: “warmer”, “darker”, “brighter”.
  - Source-specific obvious qualities with everyday language (examples: “make the bass drum hit harder”, “soften the vocals”, “add presence to the guitar”, etc.).
  - Descriptions should be understandable by anyone, not just audio engineers.

### Band Limits / Hardware Profiles
- Unlimited bands (pure software mode).
- 10-band profile (FiiO QX13) — reserve 2 bands for low/high shelves.
- 5-band profile (RME ADI-2 Pro FS R) — shelves handled by hardware.
- User can select the appropriate profile.

## 6. Persistence, Export, and Compatibility

- **Native save/restore of the whole session** (core requirement): the recorded audio, timeline markers, source presence data, current EQ state, and A/B loop selections must be saveable and fully restorable as a session file.
- EQ settings can also be saved and reloaded independently at any time.
- On EQ export, produce two files:
  1. Parametric EQ text file (AutoEQ-style `ParametricEQ.txt` compatible) showing the final parametric settings.
  2. Markdown file that explains the settings in context of the session: song/source information, which sources were adjusted, and the descriptive changes applied.
- File format should be compatible with external EQ tools that support ParametricEQ.txt.
- Ideal long-term: external EQ program with both macOS and iOS versions using the same file format (compatibility is the requirement; specific product is not mandated).

## 7. UI Layout Specifications

- **Top control bar**: Session transport (start/stop recording), model selector, band-limit / hardware profile selector, Before/After toggle, save/load.
- **Central workspace**:
  - Timeline of the session with source markers showing when each source is active **and source presence strength**.
  - Always-visible parametric EQ curve compared against the flat (0) baseline.
  - Highlight or indication of the portion of the curve currently being adjusted.
- **Lower adjustment panel**:
  - List of sources detected in the current loop / selection, with Solo / Mute controls per source.
  - Plain-language controls for the selected source.
  - Detailed parametric view (frequency, gain, Q) for precise adjustment.
  - Ability to select different sources within the active period.
  - Reset source and Reset all controls.

## 8. Technical Constraints and Implementation Notes

- Native macOS app written in Swift + SwiftUI.
- Process Tap for system audio capture.
- Local MLX inference for source separation on Apple Silicon (primary target M5 Max 128 GB).
- Session recording buffer must handle at least 5 minutes of stereo audio cleanly.
- High-quality DSP loop as specified above.
- Modular separation backend so HTDemucs 6-stem can be replaced or supplemented with other well-supported models.

## 9. Future / Out of Scope for V1

- Import of a headphone adjustment / META target curve that becomes the protected baseline. The system should prefer to add creative adjustments on top without large disruption to the points used for the META alignment, but may adjust them when necessary given limited band counts.
- Support for models providing significantly more than 6 stems once practical and well-supported on MLX.

## 10. Open Suggestions

- Optional “Quick Analyze” mode that only separates the currently selected 10–30 s region for faster iteration.

---

*This document consolidates all prior requirements into a single cohesive specification. HTDemucs 6-stem is the recommended starting point; the separation layer remains open to higher-quality, well-supported alternatives that meet the performance needs of the session + A/B workflow.*
