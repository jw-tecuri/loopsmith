import AppKit
import Testing
@testable import Loopsmith

@MainActor struct ButtonHoverTests {
    @Test func playbackRedrawsPreserveHoverAndLeavingDismissesHelp() async throws {
        let view = ButtonHoverView(frame: NSRect(x: 0, y: 0, width: 40, height: 22))
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: 0, context: nil,
                                                  eventNumber: 0, clickCount: 0, pressure: 0))
        var visible = false
        view.onVisibility = { visible = $0 }
        view.configure(text: "Pause", enabled: true)
        defer { view.dismiss() }
        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
        let entered = ContinuousClock.now
        view.mouseEntered(with: event)
        #expect(!visible)
        let tests = EditorTests()
        try await tests.eventually("help despite repeated updates") {
            view.configure(text: "Pause", enabled: true)
            return visible
        }
        #expect(entered.duration(to: .now) >= .seconds(1))
        view.mouseExited(with: event)
        try await tests.eventually("help dismissal") { !visible }
        view.mouseEntered(with: event)
        view.configure(text: "Pause", enabled: false)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(!visible)
    }
}
