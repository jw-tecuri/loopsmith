import Testing
import AVFoundation
import LoopsmithCore
@testable import Loopsmith

/// The editor model without a window: its invariants and asynchronous steps, driven the way the views do.
@MainActor struct EditorTests {
    let helper = ExportTests()

    /// Loads `url` and waits for the import to finish, as the window does while it shows "Reading video…".
    func loaded(_ url: URL) async throws -> Editor {
        let editor = Editor()
        editor.load(url)
        await editor.importTask?.value
        return editor
    }
    /// Polls until `condition` holds; players and seeks report back on the main queue.
    func eventually(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            try #require(Date() < deadline, "timed out waiting for \(what)")
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test func linkedOutputSizeFollowsTheModelsOwnCropChanges() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        #expect(editor.width == 80 && editor.height == 48)
        // No view observes the model here: a model crop operation keeps linked dimensions current by itself.
        editor.setPixelCrop(.width, 40)
        #expect(editor.width == 80 && editor.height == 96)
        editor.resetCrop()
        #expect(editor.width == 80 && editor.height == 48)
        // Turning the lock back on re-links the height from the width.
        editor.linked = false; editor.height = 10
        editor.linked = true
        #expect(editor.height == 48)
    }

    @Test func newerImportSupersedesOlderAndFailuresAreReported() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try await helper.fixture(in: folder), second = try await helper.fixture(in: folder, rotated: true)
        let editor = Editor()
        editor.load(first)
        editor.load(second)
        await editor.importTask?.value
        #expect(editor.info?.url == second && editor.info?.width == 48 && editor.error == nil && !editor.loading)
        // A file whose frames cannot be decoded is reported and leaves the loaded clip in place.
        editor.load(try await helper.undecodableFixture(in: folder))
        await editor.importTask?.value
        #expect(editor.error == LoopsmithError.undecodableVideo.errorDescription)
        #expect(editor.info?.url == second && !editor.loading)
    }

    /// Seeks to `seconds` and waits until the player has arrived (`seek` snaps to the nearest position).
    func show(_ editor: Editor, _ seconds: Double) async throws {
        let info = try #require(editor.info)
        editor.seek(seconds)
        let aim = info.frameTime(info.nearestPosition(seconds))
        try await eventually("the seek to \(seconds) s") { editor.player.currentTime() == aim }
    }

    @Test func positionsLandOnTheNearestFrameAndTheCounterNamesIt() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A plain 10 fps clip, and the same frames behind a 1/600 s lead-in on a 600 Hz movie clock.
        for (url, lead) in [(try await helper.fixture(in: folder), 0.0), (try await helper.offsetFixture(in: folder), 1.0 / 600)] {
            let editor = try await loaded(url)
            let info = try #require(editor.info)
            try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
            let frameStarts = (0..<20).map { Double($0) / 10 + lead }
            #expect(info.frameTimes.count == 20 && zip(info.frameTimes, frameStarts).allSatisfy { abs($0 - $1) < 1e-9 })
            for boundary in [1, 7] {
                let edge = frameStarts[boundary]
                // Each time lands on the nearest frame start; the player shows that frame and the counter names it.
                for (time, frame) in [(edge - 0.06, boundary - 1), (edge - 0.04, boundary), (edge - 4e-10, boundary),
                                      (edge, boundary), (edge + 0.04, boundary), (edge + 0.06, boundary + 1)] {
                    try await show(editor, time)
                    let shownTime = editor.player.currentTime().seconds
                    let shown = try #require(frameStarts.lastIndex { $0 <= shownTime + VideoInfo.roundingSlack })
                    #expect(abs(editor.playhead - frameStarts[frame]) < 1e-9, "lead \(lead): \(time) s should land on frame \(frame + 1)")
                    #expect(shown == frame && editor.currentFrame == frame + 1, "lead \(lead): at \(time) s")
                }
            }
            // Near the end, the nearest position is the clip end, which still shows (and counts) the last frame.
            try await show(editor, info.duration - 0.01)
            #expect(editor.playhead == info.duration && editor.currentFrame == 20)
        }
    }

    @Test func startAndEndLandOnFramesAndSetStartUsesTheFrameShown() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        // Typed or dragged values move to the nearest frame start (Start) or frame boundary (End).
        editor.setStart(0.066); #expect(near(editor.start, 0.1))
        editor.setStart(0.049); #expect(near(editor.start, 0))
        editor.setStart(1.99); #expect(near(editor.start, 1.9)) // the last frame's start; Start is never the clip end
        editor.setEnd(0); #expect(near(editor.end, 0.1))       // End always follows at least the first frame
        editor.setEnd(0.44); #expect(near(editor.end, 0.4))
        editor.setEnd(1.97); #expect(editor.end == info.duration)
        // Set Start and Set End take the frame on screen: Start includes it, End excludes it, and at the clip
        // end, End includes the last frame. Both are immediate.
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        try await show(editor, 0.33)
        editor.setSelectionEdge(.start)
        #expect(near(editor.start, 0.3))
        try await show(editor, 1.04)
        editor.setSelectionEdge(.end)
        #expect(near(editor.end, 1.0) && editor.canExport)
        try await show(editor, info.duration)
        editor.setSelectionEdge(.end)
        #expect(editor.end == info.duration)
        // After playback, the paused position is the start of the frame on screen.
        editor.setStart(0); editor.togglePlayback()
        try await Task.sleep(nanoseconds: 300_000_000)
        editor.togglePlayback()
        try await eventually("the paused seek") { !editor.playing && editor.player.currentTime() == info.frameTime(editor.playhead) }
        #expect(info.frameTimes.contains(editor.playhead))
    }
}
