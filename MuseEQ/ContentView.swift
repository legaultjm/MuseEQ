import SwiftUI

struct ContentView: View {
    @Bindable var model: RecorderModel
    @Bindable var loop: LoopModel
    let finder: SoundFinder
    @State private var selection: Recording.ID?

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                recorder.padding(16)
                Divider()
                recordings
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 310, max: 400)
        } detail: {
            if let recording = loop.recording {
                LoopView(
                    model: loop, finder: finder, recording: recording, isRecording: model.isRecording)
                    .id(recording.id)
            } else {
                ContentUnavailableView(
                    "No Recording Selected", systemImage: "repeat",
                    description: Text("Choose a recording to loop part of it and adjust its EQ."))
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .onAppear { selection = model.recordings.first?.id }
        .onChange(of: selection) {
            loop.open(model.recordings.first { $0.id == selection })
            finder.open(loop.recording)
        }
        .onChange(of: model.recordings.first?.id) { _, newest in selection = newest }
    }

    private var recorder: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Button(action: model.toggleRecording) {
                    Label(
                        model.isRecording ? "Stop" : "Record",
                        systemImage: model.isRecording ? "stop.fill" : "record.circle"
                    )
                    .frame(minWidth: 90)
                }
                .controlSize(.extraLarge)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut("r")

                Text(Self.time(model.elapsed))
                    .font(.system(size: 28, weight: .medium))
                    .monospacedDigit()
            }
            ProgressView(value: Self.meter(model.level))
                .accessibilityLabel("Sound level")
            Text(status).foregroundStyle(.secondary)

            if !model.exclusiveApps.isEmpty {
                Label(
                    "\(model.exclusiveApps.formatted()) is using an audio device in exclusive mode. Its sound may not be recorded. Turn exclusive mode off in that app if you get silence.",
                    systemImage: "exclamationmark.triangle"
                )
            }
            if let notice = model.notice {
                VStack(alignment: .leading) {
                    Label(notice.text, systemImage: "info.circle")
                    if notice.offersPrivacySettings {
                        Link(
                            "Open Privacy Settings",
                            destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: String {
        guard model.isRecording else { return "Records everything playing through your Mac's current sound output, except MuseEQ." }
        return model.hasHeardSound ? "Recording" : "Recording, but no sound yet. Start your music."
    }

    @ViewBuilder private var recordings: some View {
        if model.recordings.isEmpty {
            ContentUnavailableView(
                "No Recordings", systemImage: "waveform",
                description: Text("Press Record, then play something in TIDAL or a browser."))
            .frame(maxHeight: .infinity)
        } else {
            List(model.recordings, selection: $selection) { recording in
                HStack(spacing: 12) {
                    Button(
                        model.playing == recording ? "Stop" : "Play",
                        systemImage: model.playing == recording ? "stop.fill" : "play.fill"
                    ) { model.togglePlayback(recording) }
                    .labelStyle(.iconOnly)
                    .disabled(model.isRecording)
                    VStack(alignment: .leading) {
                        Text(recording.name)
                        Text(
                            "\(Self.time(recording.duration)), \((recording.sampleRate / 1000).formatted()) kHz"
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
                .contextMenu { Button("Show in Finder") { model.reveal(recording) } }
            }
        }
    }

    static func time(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    /// Maps -60...0 dBFS to 0...1.
    static func meter(_ level: Float) -> Double {
        guard level > 0 else { return 0 }
        return min(1, max(0, 1 + 20 * log10(Double(level)) / 60))
    }
}
