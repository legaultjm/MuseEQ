import SwiftUI

@main
struct MuseEQApp: App {
    @State private var recorder: RecorderModel
    @State private var loop: LoopModel

    init() {
        let recorder = RecorderModel()
        let loop = LoopModel()
        // Only one thing makes sound at a time.
        recorder.willUseSound = { [weak loop] in loop?.stop() }
        loop.willPlay = { [weak recorder] in recorder?.stopPlayback() }
        _recorder = State(initialValue: recorder)
        _loop = State(initialValue: loop)
    }

    var body: some Scene {
        Window("MuseEQ", id: "main") {
            ContentView(model: recorder, loop: loop)
                .onReceive(
                    NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                ) { _ in
                    recorder.stopRecording()
                    loop.save()
                }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandMenu("Loop") {
                Button(loop.isPlaying ? "Stop Loop" : "Play Loop", action: loop.togglePlayback)
                    .keyboardShortcut("l")
                    .disabled(loop.recording == nil || recorder.isRecording)
                Button(loop.usesCurve ? "Switch to No Curve" : "Switch to Full Curve") {
                    loop.usesCurve.toggle()
                }
                .keyboardShortcut("b")
                .disabled(loop.recording == nil)
            }
        }
    }
}
