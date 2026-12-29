import SwiftUI

struct ContentView: View {
    @Bindable var model: RecorderModel
    @Bindable var loop: LoopModel
    let finder: SoundFinder
    @State private var selection: Recording.ID?
    @State private var renaming: Recording.ID?

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                recorder.padding(12)
                Divider()
                recordings
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 310, max: 400)
        } detail: {
            if let recording = loop.recording {
                LoopView(
                    model: loop, finder: finder, recording: recording, title: model.title(of: recording), isRecording: model.isRecording)
                    .id(recording.id)
            } else {
                ContentUnavailableView(
                    "No Recording Selected", systemImage: "repeat",
                    description: Text("Choose a recording to loop part of it and adjust its EQ."))
            }
        }
        .frame(minWidth: 1040, minHeight: 880)
        .onAppear { selection = model.recordings.first?.id }
        .onChange(of: selection) {
            loop.open(model.recordings.first { $0.id == selection })
            finder.open(loop.recording)
        }
        .onChange(of: model.recordings.first?.id) { _, newest in selection = newest }
    }

    private var recorder: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button(action: model.toggleRecording) {
                    Label(model.isRecording ? "Stop" : "Record", systemImage: model.isRecording ? "stop.fill" : "record.circle")
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut("r")
                .help("Records everything playing through your Mac's current sound output, except MuseEQ")
                if model.isRecording {
                    Text(Self.time(model.elapsed)).font(.title2.weight(.medium)).monospacedDigit()
                    ProgressView(value: Self.meter(model.level)).accessibilityLabel("Sound level")
                }
            }
            if let status { Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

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

    /// Explains recording only until there is one.
    private var status: String? {
        guard model.isRecording else {
            return model.recordings.isEmpty ? "Records everything playing through your Mac's current sound output, except MuseEQ." : nil
        }
        return model.hasHeardSound ? nil : "No sound yet. Start your music."
    }

    @ViewBuilder private var recordings: some View {
        if model.recordings.isEmpty {
            ContentUnavailableView(
                "No Recordings", systemImage: "waveform",
                description: Text("Press Record, then play something in TIDAL or a browser."))
            .frame(maxHeight: .infinity)
        } else {
            List(model.recordings, selection: $selection) { recording in
                RecordingRow(model: model, recording: recording, isSelected: selection == recording.id, renaming: $renaming)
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
