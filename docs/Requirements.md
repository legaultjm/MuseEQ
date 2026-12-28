# MuseEQ — Requirements Document

**Version:** 1.2 (Draft: see open decisions in section 11)  
**Date:** 2026-12-28  
**Target:** Native macOS app for interactive source-aware EQ on captured system audio  
**Use:** Personal, non-commercial. This permits models with non-commercial licenses.

## 1. Purpose and Goals

**The goal is to make a song more pleasurable to listen to, and to learn why while doing it.** The app finds what stands out in this particular recording (the kick drum's hit, this singer's voice, a sax line) and helps the user bring it out. It is not a set of generic EQ bands for generic instruments.

Create a native macOS application that:

- Intercepts live system audio output (Tidal desktop, YouTube/browser, any app).
- Records a session of the audio stream.
- Finds the song's stand-outs, and the instruments and voices they come from, on a timeline.
- Allows the user to bring out those stand-outs using a high-quality parametric EQ, with adjustments based on how each one actually sounds in the recording.
- Provides immediate comparison of no curve, the source curve and the full curve (A/B listening) of adjustable segments without manually restarting the original player.
- Helps the user learn the relationship between what they hear, the source of the sound, the relevant part of the EQ curve, and the type of parametric adjustment to make.
- Supports plain-language descriptive adjustments that map to obvious qualities of each source.
- Exports settings in formats compatible with external hardware EQ devices and provides a human-readable explanation of the changes.

The system is designed for an M5 Max (128 GB) but should run well on other Apple Silicon Macs.

## 2. Audio Capture and Session Recording

### Capture
- Use Core Audio Process Tap API (`AudioHardwareCreateProcessTap`) for driverless interception of system audio output. The app needs macOS 15 or later, for running the separation model.
- Requires the user to allow System Audio Recording in macOS. The app must declare `NSAudioCaptureUsageDescription`, and must explain what to do if permission is refused.
- Capture the output device's own stream, not a global stereo mix. In testing on macOS 27.3, the global mix was resampled even at matching sample rates, while the device stream was identical to what was played.
- Exclude MuseEQ's own output from the capture, so loop playback is never recorded into a session.
- Must capture from Tidal desktop and YouTube/browser (and any other system audio).
- High-fidelity path: no unnecessary resampling or quality loss in the capture itself. Record at the format the system is playing, and handle that format or output device changing mid-session.
- Separation models may need a different sample rate. Resample only a copy for analysis; All mode always plays the untouched recording.

### Session Recording
- User starts a **Session**. Recording begins.
- User starts the track in their player.
- System records the full session (support up to at least 5 minutes of stereo audio).
- While recording, the system identifies sources in near real-time (chunked analysis) and marks them on a timeline as provisional. If analysis cannot keep up, recording takes priority.
- Stand-outs are ranked after the session is stopped, because prominence, repetition and change can only be judged against the whole recording.
- User stops the session when sufficient material has been captured.
- The recorded session is the basis for all subsequent analysis, looping, and adjustment.
- Session can be retained for the duration of the adjustment workflow.

## 3. Stand-outs, Source Separation and Identification

### Stand-outs
A stand-out is a specific sound in this song that draws the ear and adds to the enjoyment. Stand-outs are the main thing the user sees and works with. Source separation exists to find and isolate them.

Each stand-out has:
- **What it is**, described for this song: "the kick's deep, short thump", not "drums".
- **When it happens** on the timeline, including its strongest moment, which becomes the suggested loop.
- **Why it stands out**, in plain language.
- **Where it lives on the EQ curve**, measured from the recording: for example this kick's own fundamental, or the range that gives this singer their character.
- **What gets in its way**: other sounds covering the same range at the same time.

Stand-outs are found from measurable cues, such as:
- **Prominence**: how clearly it is heard over everything else, using a model of human hearing (loudness and masking).
- **Impact**: sharp, strong hits.
- **Change**: entrances, solos, drops and builds.
- **Character**: voice or instrument tone, such as breathiness, vibrato, rasp or brightness.
- **Repetition**: a groove or hook that the song returns to.
- **Interplay**: parts that work together, such as a kick and bass line that answer each other. A stand-out may involve more than one source.
- **Evolution**: a sound that changes slowly, such as a filter opening over many bars.

Stand-outs must work for any style of music, including techno and other electronic music with no singer or acoustic instruments. There, typical stand-outs are the groove between kick and bass, an evolving synth line, a build and drop, or a texture. Every explanation must rest on something measured in the recording. The app does not state a reason it cannot support. Some stand-outs come from timing or silence and cannot be improved with EQ; the app says so rather than inventing an adjustment.

**Leads first.** Separation finds every sound it can, including minor ones the listener would never name, such as a faint cello or organ. The app shows up to four sounds that lead the song and keeps the rest under "More sounds". Loudness alone does not decide this: in one trial recording the leads were the vocals, piano and kick, although the bass was louder than both the piano and the kick.

**Drums are one lead that opens into its parts.** The listener tends to hear the kit as one groove, so kick, snare, toms, hi-hat and percussion share one entry named after the part that leads it, such as "drums, led by the kick". Each part can still be chosen on its own.

**Voices work the same way.** The lead and backing voices share one "Vocals" entry that opens into both.

**First version in the app**: sounds are ranked by the middle of their average level and their punch, and a lead must come within 12 dB of the most prominent one. The other cues above are not used yet.

**Punch counts, even when covered.** A kick is felt although the bass hides much of it, so the ranking includes how strong a sound is at its loudest moments, not only what stays audible.

First check, on nine clips labelled by one listener: with the drums as one lead, the top four held 26 of the 27 leads the listener chose, plus 3 they did not. Ranking by average loudness alone did equally well at four leads (26, plus 3), and slightly worse at three (21 and 2 wrong, against 23 and none wrong). So the grouping is what helped, and the hearing-based score is not yet proven better. Both must be compared on new recordings, especially busy songs and techno.

These cues predict what draws attention, not what a given person enjoys. The user can therefore mark a moment they love while listening, dismiss a suggestion, and rename any stand-out. The user's own marks rank first.

### Sources to Identify

Sources support the stand-outs and can be browsed when wanted. The source list is specific to the track: it shows only sources found in it. Sources are arranged in groups that expand into parts, and either level can be selected.

| Group | Parts |
|---|---|
| Drums | Kick, snare, toms, hi-hat, cymbals |
| Vocals | Male, female |
| Bass | Bass guitar, upright bass |
| Guitar | Acoustic, electric |
| Horns | Trumpet, trombone, saxophone, other brass |
| Piano and keys | None in V1 |
| Synths | Synth bass, lead or acid line, pads and textures, effects |
| Other | Anything not identified above |

### Models
- The separation layer must be modular / swappable, and may combine models.
- **Chosen: MVSep Mega 53 Stems** (BS-RoFormer), after a listening trial on nine of the user's recordings (December 2026). It found more separate sounds, including kick, snare, toms and hi-hat, and took about 12 seconds for 24 seconds of music. It has no cymbals or male/female stems. The release states no license for the weights, so this must be settled before the app is ever shared or sold.
- **Not chosen: DeFormer-M** (Meta, CC BY-NC 4.0). Slightly better sound on one recording, but only 12 stems and about 58 seconds for the same music.
- **One sound, one name**: MVSep Mega often returns one sound under several names (a saxophone also as clarinet and harmonica, a bass also as double bass). The app merges these before showing them, using the fullest track and the most likely name. Its lead vocal stem can come out louder than in the song, so the full vocal stem is used where possible. Merging could also hide two real instruments of the same family playing together, which is still to be tested.
- **Fallback**: HTDemucs 6-stem (`htdemucs_6s`), the original starting point.
- Still to be tried: a techno track, a male/female duet, and two wind instruments playing together.
- Known limits: electronic sounds are the hardest to divide, since available models offer broad synth or keys stems rather than separate lines and textures. Published scores for guitars and wind are much lower than for drums and bass, so more bleed is expected. No reliable male/female separation model has been found.

### Analysis Behavior
- Separation is performed on the recorded session audio (not continuous live inference during original playback).
- During the recording phase, run chunked separation so sources can be identified and marked on the timeline as the music plays.
- Timeline shows where in the audio stream each source is detected/active.
- **Source presence strength** is shown on the timeline (e.g. opacity, height, or intensity of markers) so the user can see when a stem is strongly present vs weakly detected.
- After the session is stopped, the user can jump to any part of the recorded session for detailed A/B work.
- Support for more than 6 stems is required, to cover the sources listed above.

### Performance Expectation (M5 Max 128 GB)

The app runs MVSep Mega itself, with Apple's MPSGraph in half precision. Its output matches the original PyTorch version to at least 50 dB below each sound. Measured on nine recordings:

- 20 seconds of music: 0.7 seconds of model time. PyTorch needed 2.3.
- A 2-minute song, including saving every sound: about 15 to 19 seconds. A 5-minute song is expected to take under a minute, which has not been measured.
- About 5 GB of memory for a 2-minute song. Recordings over 20 minutes are refused.
- Saved sounds take roughly 30 to 220 MB per recording, lossless and lined up with it sample for sample.
- The original target of a few seconds per session is not met.
- Leads are found automatically when recording stops. Analyzing while recording is still to come.

## 4. Interactive EQ Workflow and A/B Looping

### Workflow
1. Start Session recording.
2. Start track in player.
3. Observe real-time source identification and timeline markers.
4. Stop Session (and stop original track).
5. Review the stand-outs found in the session, and mark any others.
6. Choose a stand-out. Its strongest moment becomes the loop.
7. Optionally change the loop's start or length (10–30 seconds), or pick any other region.
8. Apply adjustments to the stand-out.
9. Instantly switch between No curve, Source curve and Full curve while the segment loops.
10. Iterate on multiple sources. EQ adjustments are additive / merged.
11. When satisfied, choose another stand-out or region and repeat.
12. Save or load EQ settings at any time.

### Listening Modes
- There is **one global EQ curve** for the whole track. Adjustments made while working on any source all go into that curve.
- **Source mode** plays only the selected source, for learning what a change does to it.
- **All mode** plays the whole segment, using the original recording rather than recombined stems. This is the reference for final judgments and matches what hardware EQ will do.
- Changing the listening mode does not change the EQ.

In this document, "selected source" means the selected stand-out, or an instrument or voice chosen from the source list. A stand-out plays as the separated instruments or voices it comes from. Source mode is not offered when there is nothing to isolate, such as a silence or the whole song.

### EQ Choices
A three-way switch sets which EQ is heard. It works in both Source and All modes:
- **No curve**: the unprocessed baseline (flat, 0 dB). This is "Before".
- **Source curve**: only the bands created for the selected source.
- **Full curve**: every band, as the hardware will apply it. This is "After".

The switch changes only what is heard. Export always uses the full curve.

### A/B Details
- The selected segment becomes a seamless loop: no click at the loop point, including from the EQ filters' own state.
- A stand-out shorter than 10 seconds loops with the music around it.
- Immediate switch between the three EQ choices without restarting the original player or seeking manually.
- **Pre-render the Source curve and Full curve buffers** for the active loop and listening mode so switching is sample-accurate and instantaneous, even with multiple bands and sources.
- User can pick different sources within the same loop period.
- Sample period is selectable from 10 to 30 seconds.
- **Solo / Mute** per source inside the A/B loop (core feature) for faster diagnosis and isolation.
- **Reset source** and **Reset all** actions available at any time (distinct from loading a saved preset).

### Learning / Interactive Aspect
- User can see the part of the EQ curve that is being adjusted.
- Clear visual connection between:
  - What is heard in the music
  - The stand-out and the instrument or voice it comes from
  - The relevant region of the EQ curve
  - The type of parametric adjustment being made
- Visual EQ (parametric) is always visible and compared to a 0 / flat baseline.

## 5. EQ Engine and DSP Requirements

### Quality Requirements (Audiophile / Zero Unintended Loss)
- Double-precision RBJ biquad coefficient calculation.
- Accelerate framework `vDSP_biquadD` for processing.
- 32-bit float for recording, storage and playback. `vDSP_biquadD` works on 64-bit samples, so EQ is processed in 64-bit and converted back once at the end.
- Exact sample-rate matching (no unnecessary resampling).
- Clean bypass path when EQ is flat or disabled — no residual processing or quality loss from the pipeline itself.
- Process Tap capture should introduce no measurable quality degradation beyond the inherent limits of the API.

### EQ Structure
- One global parametric EQ. Each band records which stand-out or source it was created for, but applies to the whole track.
- Global low-shelf and high-shelf (V1 feature, not future).
  - On ADI-2 Pro FS R: shelves are handled by the hardware (no reservation needed).
  - On FiiO QX13: reserve two parametric points for the shelves.
- All adjustments are additive / merged across sources.
- Support for plain-language descriptive commands that map to parametric moves:
  - Overall: “warmer”, “darker”, “brighter”.
  - Adjustments are written for the selected stand-out, and their frequency and width come from analyzing it in this recording, not from a fixed preset per instrument.
  - An adjustment can boost the stand-out, or cut what is covering it. Prefer whichever changes the rest of the song least.
  - Everyday language (examples: “make the bass drum hit harder”, “soften the vocals”, “add presence to the guitar”, etc.).
  - Descriptions should be understandable by anyone, not just audio engineers.

### Band Limits / Hardware Profiles
- Unlimited bands (pure software mode).
- 10-band profile (FiiO QX13) — reserve 2 bands for low/high shelves.
- 5-band profile (RME ADI-2 Pro FS R) — shelves handled by hardware.
- User can select the appropriate profile.
- To verify on each device before export is built: filter types, frequency, gain and Q limits, and whether it can import a file or needs values typed in.

## 6. Persistence, Export, and Compatibility

- **Native save/restore of the whole session** (core requirement): the recorded audio, timeline markers, source presence data, current EQ state, and A/B loop selections must be saveable and fully restorable as a session file.
- EQ settings can also be saved and reloaded independently at any time.
- On EQ export, produce two files:
  1. Parametric EQ text file (AutoEQ-style `ParametricEQ.txt` compatible) showing the final parametric settings.
  2. Markdown file that explains the settings in context of the session: song/source information, which sources were adjusted, and the descriptive changes applied.
- The exported file includes a preamp value low enough to prevent clipping from boosts.
- Low and high shelves are exported as shelf filters. For devices where shelves are set separately, the Markdown file says what to enter.
- File format should be compatible with external EQ tools that support ParametricEQ.txt.
- Ideal long-term: external EQ program with both macOS and iOS versions using the same file format (compatibility is the requirement; specific product is not mandated).

## 7. UI Layout Specifications

- **Top control bar**: Session transport (start/stop recording), model selector, band-limit / hardware profile selector, EQ choice switch (No curve / Source curve / Full curve), save/load.
- **Central workspace**:
  - Stand-outs marked on the timeline, listed most prominent first, with the user's own marks at the top.
  - A control for marking a moment the user loves while listening.
  - Timeline of the session with source markers showing when each source is active **and source presence strength**.
  - Always-visible parametric EQ curve compared against the flat (0) baseline.
  - Highlight or indication of the portion of the curve currently being adjusted.
- **Lower adjustment panel**:
  - Source / All listening switch.
  - Expandable list of sources detected in the current loop / selection, with Solo / Mute controls per source.
  - The selected stand-out: what it is, why it stands out, and what gets in its way.
  - Plain-language controls specific to that stand-out.
  - Detailed parametric view (frequency, gain, Q) for precise adjustment.
  - Ability to select different sources within the active period.
  - Reset source and Reset all controls.

### Design Status

The clickable design is [design/standouts-main-screen.html](../design/standouts-main-screen.html). It uses made-up songs and has no sound. It covers the main screen after a session has been analyzed.

Required but not yet designed:
- First launch, permission request and permission refused
- Recording in progress, and analysis in progress
- No stand-outs found, or low confidence
- Dismissing and renaming a stand-out
- Browsing all instruments and voices, and mute
- Opening a saved session, and saving or loading EQ settings alone
- Export
- Model selector

## 8. Technical Constraints and Implementation Notes

- Native macOS app written in Swift + SwiftUI.
- Process Tap for system audio capture.
- Local inference with MPSGraph for source separation on Apple Silicon (primary target M5 Max 128 GB).
- Session recording buffer must handle at least 5 minutes of stereo audio cleanly.
- High-quality DSP loop as specified above.
- Modular separation backend so any model can be replaced or supplemented with other well-supported models.

## 9. Future / Out of Scope for V1

- Import of a headphone adjustment / META target curve that becomes the protected baseline. The system should prefer to add creative adjustments on top without large disruption to the points used for the META alignment, but may adjust them when necessary given limited band counts.

## 10. Build Order

The riskiest parts come first, so problems appear before the interface depends on them.

1. **Capture**: record system audio from Tidal and a browser, save it, and play it back unchanged.
2. **Loop and EQ**: loop a region with an instant three-way switch between curves. Verify the EQ against its calculated curve.
3. **Separation trial** (done): run the candidate models on the user's own tracks. Compare by ear, and measure speed on the M5 Max.
4. **Stand-outs**: find them in those tracks and compare the results with the moments the user marked.
5. **Main screen**: connect the design to real sessions.
6. **Save and export**: session files, EQ settings and device export.

Steps 3 and 4 decide whether the central idea works. The design should not be treated as final until they are done.

## 11. Open Decisions and Suggestions

Proposed during design, not yet confirmed:

1. **Learning from the user's taste**: remember which stand-outs and adjustments the user keeps, and use that to rank suggestions in later songs.
2. **Teaching by ear**: let the user hear a change first and guess what moved before the curve is revealed.
3. **Male / female vocals**: label sections of the timeline in V1 (proposed), and separate the voices later if a model proves good enough.
4. **Loudness matching** (built, on by default): match levels across the EQ choices so louder does not simply sound better, with headroom to prevent clipping. The louder version is turned down, using the ITU-R BS.1770 loudness weighting. It can be turned off.
5. **Side effects**: show which other sources a change also affects, and warn when changes cancel each other out.
6. **Band limits**: continuously simplify the curve to fit the selected device, so Full curve plays what the device will play.
7. **Plain-language controls**: a few sliders per stand-out, such as "softer ↔ more forward", rather than typed phrases.
8. **Uncertain sources**: fall back to the group name when a part is not confidently identified, and let the user rename any source.
9. **Solo / Mute**: solo duplicates Source mode, and muting a source means playing recombined stems, which conflicts with All mode using the original recording. Proposed: Source mode replaces solo, and mute is clearly marked as a separated-audio preview.
10. **Tidal exclusive mode**: test whether it bypasses system audio capture.
11. **How explanations are written**: start with sentences built from the measurements (proposed), and consider an on-device language model later.
12. **Quick Analyze**: optionally separate only the selected 10–30 s region for faster iteration.

---

*This document consolidates all prior requirements into a single specification. Version 1.1 was titled "SourceEQ".*
