import SwiftUI

/// One recording in the list. Its name is changed in place.
struct RecordingRow: View {
    let model: RecorderModel
    let recording: Recording
    let isSelected: Bool
    @Binding var renaming: Recording.ID?
    @State private var draft = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        let isPlaying = model.playing == recording
        HStack(spacing: 12) {
            Button(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill") { model.togglePlayback(recording) }
                .labelStyle(.iconOnly)
                .disabled(model.isRecording)
            VStack(alignment: .leading) {
                if renaming == recording.id {
                    TextField("Name", text: $draft, prompt: Text(recording.name))
                        .textFieldStyle(.roundedBorder)
                        .focused($isTyping)
                        .onAppear {
                            draft = model.title(of: recording)
                            isTyping = true
                        }
                        .onSubmit(finish)
                        .onExitCommand { renaming = nil }
                        .onChange(of: isTyping) { if !isTyping { finish() } }
                } else {
                    Text(model.title(of: recording)).lineLimit(1).truncationMode(.tail).help(model.title(of: recording))
                }
                Text(details).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isSelected, renaming != recording.id {
                Button { renaming = recording.id } label: {
                    Image(systemName: "pencil").frame(width: 26, height: 26).contentShape(.rect)
                }
                .accessibilityLabel("Rename")
                .buttonStyle(.borderless)
                .help("Rename this recording")
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Rename") { renaming = recording.id }
            Button("Show in Finder") { model.reveal(recording) }
        }
    }

    /// A named recording still says when it was made, which is also its file's name.
    private var details: String {
        let length = ContentView.time(recording.duration)
        return model.title(of: recording) == recording.name
            ? "\(length), \((recording.sampleRate / 1000).formatted()) kHz" : "\(length), \(recording.name)"
    }

    private func finish() {
        guard renaming == recording.id else { return }
        renaming = nil
        model.rename(recording, to: draft)
    }
}
