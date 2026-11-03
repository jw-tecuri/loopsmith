import Testing
import AVFoundation
import QuartzCore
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

    /// The player shows the raster position `seconds` (seeks aim `positionAim` past it).
    func showing(_ editor: Editor, _ seconds: Double) -> Bool {
        guard let info = editor.info else { return false }
        return abs(editor.player.currentTime().seconds - seconds - info.positionAim) < 2e-6
    }
    /// Seeks to `seconds` and waits until the player has arrived (`seek` snaps to the nearest position).
    func show(_ editor: Editor, _ seconds: Double) async throws {
        let info = try #require(editor.info)
        editor.seek(seconds)
        try await eventually("the seek to \(seconds) s") { showing(editor, info.nearestFrameStart(seconds)) }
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
            // The step controls move exactly one frame, and stop at the first and last frames.
            try await show(editor, frameStarts[1])
            for (direction, frame) in [(1.0, 2), (1, 3), (-1, 2), (-1, 1), (-1, 0), (-1, 0)] {
                editor.step(direction)
                try await eventually("the step to frame \(frame + 1)") { showing(editor, frameStarts[frame]) }
                #expect(abs(editor.playhead - frameStarts[frame]) < 1e-9 && editor.currentFrame == frame + 1)
            }
            // Positions are frame starts, up to the last frame's.
            try await show(editor, info.duration)
            #expect(abs(editor.playhead - frameStarts[19]) < 1e-9 && editor.currentFrame == 20)
        }
    }

    @Test func startAndEndLandOnFramesAndSetStartUsesTheFrameShown() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        // Typed or dragged values move to the nearest frame start; End names the last frame, so the exclusive
        // end the export uses is that frame's end.
        editor.setStart(0.066); #expect(near(editor.start, 0.1))
        editor.setStart(0.049); #expect(near(editor.start, 0))
        editor.setStart(1.99); #expect(near(editor.start, 1.9))
        editor.setLastFrame(0); #expect(near(editor.end, 0.1) && near(editor.lastFrame, 0)) // a one-frame selection
        editor.setLastFrame(0.44); #expect(near(editor.end, 0.5) && near(editor.lastFrame, 0.4))
        editor.setLastFrame(1.97); #expect(editor.end == info.duration && near(editor.lastFrame, 1.9))
        // Set Start and Set End take the frame on screen, and both include it.
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        try await show(editor, 0.33)
        editor.setSelectionEdge(.start)
        #expect(near(editor.start, 0.3))
        try await show(editor, 1.04)
        editor.setSelectionEdge(.end)
        #expect(near(editor.end, 1.1) && near(editor.lastFrame, 1.0) && editor.canExport)
        try await show(editor, info.duration)
        editor.setSelectionEdge(.end)
        #expect(editor.end == info.duration)
        // After playback, the paused position is the start of the frame on screen.
        editor.setStart(0); editor.togglePlayback()
        try await Task.sleep(nanoseconds: 300_000_000)
        editor.togglePlayback()
        try await eventually("the paused seek") { !editor.playing && showing(editor, editor.playhead) }
        #expect(info.nearestFrameStart(editor.playhead) == editor.playhead)
    }

    @Test func frameStepSetsTheRateAndTheNoteSaysHowTheExportMeetsTheSelection() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        // The 10 fps fixture starts at a step of 1 (about 15 fps is the default target).
        #expect(editor.frameStep == 1 && editor.outputFrameRate == 10 && editor.maximumFrameStep == 10)
        #expect(editor.selectionFitNote == "Loops evenly")
        editor.frameStep = 2
        #expect(editor.outputFrameRate == 5 && editor.settings.fps == 5)
        // Frames 4–8 (0.3–0.7 s, five frames) at every 2nd frame: samples 4, 6, 8.
        editor.setStart(0.3); editor.setLastFrame(0.7)
        #expect(editor.sampleTimes.count == 3 && abs(editor.sampleTimes[2] - 0.7) < 1e-9)
        // Looping: five frames are not a whole number of 2-frame steps, so the step back to the start is 1.
        #expect(editor.selectionFitNote == "Uneven loop: the step back to the start is 1 frame instead of 2; select a multiple of 2 frames (now 5) to loop evenly")
        // A single play ends on End, a single reverse play starts on it, and a palindrome turns around on it.
        editor.loopCount = 1
        #expect(editor.selectionFitNote == "Ends on End (frame 8)")
        editor.loopType = .reverse
        #expect(editor.selectionFitNote == "Starts on End (frame 8)")
        editor.loopType = .palindrome; editor.loopCount = 0
        #expect(editor.selectionFitNote == "Turns around on End (frame 8)")
        // Six frames (4–9): an even loop of three steps; the last sample is frame 8, one before End.
        editor.setLastFrame(0.8)
        #expect(editor.selectionFitNote == "Turns around on frame 8, 1 before End")
        editor.loopType = .normal
        #expect(editor.selectionFitNote == "Loops evenly (3 steps of 2 frames)")
        editor.loopCount = 1
        #expect(editor.selectionFitNote == "Ends on frame 8, 1 before End")
    }

    @Test func playbackLoopsExactlyTheSelectedFrames() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        // Frames 3 to 5 of the 10 fps clip: 0.3 s up to (not including) 0.6 s.
        editor.setStart(0.3); editor.setLastFrame(0.5)
        editor.togglePlayback()
        // The frames delivered for display, by presentation time, from every item the looper queued. The
        // player's clock may run a moment past End at the wrap; the frame at End must never be shown.
        var outputs: [ObjectIdentifier: AVPlayerItemVideoOutput] = [:]
        var shown: [Double] = [], clock: [Double] = []
        func wraps() -> Int { zip(clock, clock.dropFirst()).filter { $1 < $0 - 0.1 }.count }
        // Until every selected frame was seen and the loop wrapped twice; slower under a loaded test run.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && (Set(shown.map { Int(($0 * 10).rounded()) }).count < 3 || wraps() < 2) {
            for item in editor.player.items() where outputs[ObjectIdentifier(item)] == nil {
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                item.add(output); outputs[ObjectIdentifier(item)] = output
            }
            if let item = editor.player.currentItem, let output = outputs[ObjectIdentifier(item)] {
                let now = output.itemTime(forHostTime: CACurrentMediaTime())
                var display = CMTime.invalid
                if output.hasNewPixelBuffer(forItemTime: now), output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &display) != nil,
                   display.isNumeric { shown.append(display.seconds) }
            }
            clock.append(editor.player.currentTime().seconds)
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        editor.togglePlayback()
        #expect(shown.allSatisfy { $0 >= 0.3 - VideoInfo.roundingSlack && $0 < 0.6 - VideoInfo.roundingSlack }, "\(shown.filter { $0 >= 0.6 - 1e-6 || $0 < 0.3 - 1e-6 })")
        #expect(Set(shown.map { Int(($0 * 10).rounded()) }) == [3, 4, 5], "every selected frame is shown")
        #expect(wraps() >= 2, "the selection should have looped")
        // After the loop, the paused item still seeks and steps anywhere in the clip.
        try await eventually("the paused seek") { !editor.playing && showing(editor, editor.playhead) }
        try await show(editor, 1.5)
        editor.step(1)
        try await eventually("the step past the selection") { showing(editor, info.nearestFrameStart(1.6)) }
        #expect(editor.currentFrame == 17)
    }
}
