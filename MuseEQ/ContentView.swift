import SwiftUI

struct ContentView: View {
    var body: some View {
        ContentUnavailableView(
            "No Session",
            systemImage: "waveform",
            description: Text("Session recording is not built yet.")
        )
        .frame(minWidth: 900, minHeight: 600)
    }
}

#Preview {
    ContentView()
}
