import Foundation
import Testing

/// These tests run inside the app, so `Bundle.main` is MuseEQ.app.
struct AppConfigurationTests {
    /// Without this key macOS never offers the System Audio Recording prompt.
    @Test func declaresSystemAudioCaptureUsage() throws {
        let text = try #require(
            Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") as? String
        )
        #expect(!text.isEmpty)
    }
}
