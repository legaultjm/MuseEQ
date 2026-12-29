import SwiftUI

@main
struct MuseEQApp: App {
    @State private var recorder: RecorderModel
    @State private var loop: LoopModel
    @State private var finder: SoundFinder

    init() {
        let recorder = RecorderModel()
        let loop = LoopModel()
        let finder = SoundFinder()
        // Only one thing makes sound at a time.
        recorder.willUseSound = { [weak loop] in loop?.stop() }
        loop.willPlay = { [weak recorder] in recorder?.stopPlayback() }
        recorder.didRecord = { [weak finder] in if ModelFile.isInstalled { finder?.find(in: $0) } }
        _recorder = State(initialValue: recorder)
        _loop = State(initialValue: loop)
        _finder = State(initialValue: finder)
    }

    var body: some Scene {
        Window("MuseEQ", id: "main") {
            ContentView(model: recorder, loop: loop, finder: finder)
                .onReceive(
                    NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                ) { _ in
                    recorder.stopRecording()
                    loop.save()
                }
        }
        .defaultSize(width: 1280, height: 900)
        .commands {
            CommandGroup(replacing: .importExport) {
                Menu("Export EQ") { ExportChoices(model: loop, title: loop.recording.map(recorder.title) ?? "") }
                    .disabled(!loop.canExport)
            }
            CommandMenu("Loop") {
                Button(loop.isPlaying ? "Stop Loop" : "Play Loop", action: loop.togglePlayback)
                    .keyboardShortcut("l")
                    .disabled(loop.recording == nil || recorder.isRecording)
                Button(loop.curve == .none ? "Switch to Full EQ" : loop.headphone == nil ? "Switch to No EQ" : "Switch to Baseline") {
                    loop.curve = loop.curve == .none ? .full : .none
                }
                .keyboardShortcut("b")
                .disabled(loop.recording == nil)
                Divider()
                Button("Show Sound Log") { SoundLog.shared.show() }
            }
        }
    }
}
