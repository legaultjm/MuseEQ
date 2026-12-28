import SwiftUI

@main
struct MuseEQApp: App {
    @State private var model = RecorderModel()

    var body: some Scene {
        Window("MuseEQ", id: "main") {
            ContentView(model: model)
                .onReceive(
                    NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                ) { _ in model.stopRecording() }
        }
        .defaultSize(width: 760, height: 560)
    }
}
