import AppKit
import SwiftUI
import Testing

@testable import MuseEQ

struct PlaybackBarTests {
    @Test func saysWhatIsHeard() {
        func words(_ element: String?, _ isAlone: Bool, _ curve: Curve, headphone: Bool = false, device: String? = nil, hasElements: Bool = true) -> String {
            Listening.words(isPlaying: true, element: element, hasElements: hasElements, isAlone: isAlone, curve: curve, hasHeadphone: headphone, device: device)
        }
        #expect(words("Drums", true, .source) == "Playing: drums alone, with only the drums EQ")
        #expect(words("Drums", false, .full, device: "FiiO QX13") == "Playing: all elements, with the full EQ, as on the FiiO QX13")
        #expect(words("Drums", true, .none, headphone: true) == "Playing: drums alone, with only the headphone curve")
        #expect(words(nil, true, .none) == "Playing: all elements, without EQ")
        // Until its elements are found, there is only the song.
        #expect(words(nil, false, .none, hasElements: false) == "Playing: the whole song, without EQ")
    }

    @MainActor @Test func onlyAPressedChoiceCountsAsExpected() {
        let press = LastPress(), now = Date.now
        #expect(!press.isRecent(at: now))
        press.note(at: now)
        #expect(press.isRecent(at: now.addingTimeInterval(0.1)) && !press.isRecent(at: now.addingTimeInterval(1)))
    }

    @Test func knowsItsKeys() {
        #expect([" ", "s", "S", "1", "2", "3"].map { PlayerKey($0) } == [.play, .alone, .alone, PlayerKey.none, .source, .full])
        #expect(PlayerKey("4") == nil && PlayerKey("") == nil && PlayerKey(nil) == nil)
    }

    @MainActor @Test func theGraphLeavesRoomForTheSliders() {
        #expect(LoopView.graphHeight(in: 500) == 200)
        #expect(LoopView.graphHeight(in: 700) == 300)
        #expect(LoopView.graphHeight(in: 1_400) == 560)
    }

    @Test func buttonsWrapInsteadOfRunningOff() {
        let lines = Flow.lines(Array(repeating: CGSize(width: 100, height: 28), count: 5), width: 330, spacing: 8)
        #expect(lines.origins.map(\.y) == [0, 0, 0, 36, 36] && lines.origins.map(\.x) == [0, 108, 216, 0, 108])
        #expect(lines.size == CGSize(width: 316, height: 64))
        // One wider than the window still gets a place, and nothing takes no room.
        #expect(Flow.lines([CGSize(width: 500, height: 28)], width: 330, spacing: 8).origins == [.zero])
        #expect(Flow.lines([], width: 330, spacing: 8).size == .zero)
    }

    /// Typing "2" as a frequency must not switch the EQ, and clicking elsewhere must bring the keys back.
    @MainActor @Test func keysStayOutOfTheWayWhileTyping() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSHostingView(rootView: TextField("Frequency", text: .constant("71")).frame(width: 100).frame(width: 300, height: 200))
        window.contentView = content
        let listener = PlayerKeys.Listener()
        content.addSubview(listener)
        content.layoutSubtreeIfNeeded()
        var pressed: [PlayerKey] = []
        listener.press = { pressed.append($0) }

        func type(_ character: String, _ modifiers: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> Bool {
            listener.handles(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: repeats, keyCode: 0)))
        }
        func click(_ x: Double, _ y: Double) throws {
            _ = listener.handles(try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        func field(in view: NSView) -> NSTextField? { view as? NSTextField ?? view.subviews.lazy.compactMap { field(in: $0) }.first }

        window.makeFirstResponder(nil)
        #expect(try type("2") && pressed == [.source])
        #expect(try !type("s", .command) && !type("x") && pressed == [.source])
        #expect(try type("2", repeats: true) && pressed == [.source])

        window.makeFirstResponder(try #require(field(in: content)))
        #expect(window.firstResponder is NSText)
        #expect(try !type("2") && !type(" ") && pressed == [.source])
        try click(150, 100)
        #expect(window.firstResponder is NSText)
        try click(10, 10)
        #expect(try type("3") && pressed == [.source, .full])
    }
}
