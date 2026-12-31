import Testing
import Foundation
import AppKit
import SwiftUI
import AVFoundation
import Combine
import Observation
import os
import QuartzCore
import LoopsmithCore
@testable import Loopsmith

/// The editor model without a window: its invariants and asynchronous steps, driven the way the views do.
// MainActor tasks interleave at every await. Run one editor case at a time
// so other players cannot starve the main queue while playback clocks advance.
@Suite(.serialized)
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
    func eventually(_ what: @autoclosure () -> String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            try #require(Date() < deadline, "timed out waiting for \(what())")
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test func playheadChangesOnlyNotifyPositionReaders() {
        let editor = Editor()
        let positionChanged = OSAllocatedUnfairLock(initialState: false)
        let editorChanged = OSAllocatedUnfairLock(initialState: false)
        let subscription = editor.objectWillChange.sink { editorChanged.withLock { $0 = true } }
        defer { subscription.cancel() }
        withObservationTracking {
            _ = editor.playhead
        } onChange: {
            positionChanged.withLock { $0 = true }
        }
        editor.playhead = 1
        #expect(positionChanged.withLock { $0 })
        #expect(!editorChanged.withLock { $0 })
        editor.playing = true
        #expect(editorChanged.withLock { $0 })
    }

    @Test func slowFrameTimingReadoutNeverSaysZeroFPS() {
        let latin = Locale(identifier: "en_US_POSIX")
        #expect(ContentView.frameTimingReadout(delay: 480, locale: latin) == "480 s per frame")
        #expect(ContentView.frameTimingReadout(delay: 0.125, locale: latin) == "8 fps · 125 ms per frame")

        let arabic = Locale(identifier: "ar_SA")
        #expect(ContentView.frameTimingReadout(delay: 480, locale: arabic) == "٤٨٠ s per frame")
        #expect(ContentView.frameTimingReadout(delay: 0.125, locale: arabic) == "٨ fps · ١٢٥ ms per frame")
    }

    @Test func editorDisclosesStillExportButClearsItForAnAnimation() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        editor.format = .webp
        editor.frameStep = 1
        let still = folder.appendingPathComponent("still.webp")
        editor.setEnd(0.1)
        editor.export { _, _ in still }
        await editor.exportTask?.value
        #expect(editor.exported == still)
        #expect(editor.exportOutcome == .stillImage)
        #expect(editor.exportStatus?.hasPrefix("Still image saved:") == true)
        #expect(editor.error == nil)

        let animated = folder.appendingPathComponent("animated.webp")
        editor.setEnd(0.5)
        editor.export { _, _ in animated }
        #expect(editor.exportOutcome == nil)
        await editor.exportTask?.value
        #expect(editor.exported == animated)
        #expect(editor.exportOutcome == .asRequested)
        #expect(editor.exportStatus?.hasPrefix("Saved ") == true)
        #expect(editor.error == nil)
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

    @Test func cropSteppersRespectOffsetsAndLockedDimensions() {
        let editor = Editor()
        editor.info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1, width: 80, height: 48, fps: 10, frameTimes: [0])
        #expect(!editor.canStepCrop(.x, by: 1) && !editor.canStepCrop(.y, by: 1))
        #expect(!editor.canStepCrop(.x, by: -1) && !editor.canStepCrop(.y, by: -1))
        editor.setPixelCrop(.width, 1)
        #expect(!editor.canStepCrop(.width, by: -1))
        editor.setPixelCrop(.width, 40)
        editor.setPixelCrop(.height, 30)
        #expect(editor.canStepCrop(.x, by: 1) && editor.canStepCrop(.y, by: 1))
        editor.setPixelCrop(.x, 40)
        editor.setPixelCrop(.y, 18)
        #expect(!editor.canStepCrop(.width, by: 1) && !editor.canStepCrop(.height, by: 1))
        editor.setPixelCrop(.x, 0)
        editor.setCropAspect(.square)
        #expect(!editor.canStepCrop(.width, by: 1))
        editor.setPixelCrop(.height, 29)
        #expect(editor.canStepCrop(.width, by: 1) && editor.canStepCrop(.height, by: 1))

        // At 16:9, 53 and 54 pixels both round to 30 pixels high.
        editor.setCropAspect(.wide)
        editor.setPixelCrop(.y, 18)
        editor.setPixelCrop(.width, 53)
        #expect(editor.canStepCrop(.width, by: 1))
        editor.setPixelCrop(.width, 54)
        #expect(editor.pixelCrop(.width) == 54 && editor.pixelCrop(.height) == 30)
        #expect(!editor.canStepCrop(.width, by: 1))
    }

    @Test func reapplyingRoundedCropPresetsKeepsTheSamePixels() {
        let editor = Editor()
        editor.info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1,
                                width: 641, height: 479, fps: 10, frameTimes: [0])
        for preset in [CropAspectPreset.wide, .tall] {
            editor.resetCrop()
            editor.setCropAspect(preset)
            editor.setPixelCrop(preset == .wide ? .width : .height, 102)
            let before = editor.crop
            editor.setCropAspect(.free)
            editor.setCropAspect(preset)
            #expect(editor.crop == before)
        }
    }

    @Test func cropEditsAndModeChangesPreservePlayback() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        editor.togglePlayback()
        defer { editor.pause() }
        try await eventually("source playback") { editor.player.rate > 0 && editor.playhead > 0 }
        let item = try #require(editor.player.currentItem)
        let before = editor.playhead
        editor.cropping = true
        editor.crop = Crop(width: 0.5)
        #expect(editor.playing && editor.pixelCrop(.width) == 40)
        try await eventually("playback during crop editing") { editor.playhead > before }
        editor.setPixelCrop(.width, 32)
        editor.setCropAspect(.square)
        editor.cropping = false
        #expect(editor.playing && editor.player.rate > 0)
        #expect(editor.player.currentItem === item && editor.width == editor.height)
        editor.resetCrop()
        #expect(editor.playing && editor.crop == Crop())
        editor.pause()
        editor.cropping = true
        editor.crop = Crop(width: 0.5)
        editor.cropping = false
        #expect(!editor.playing && editor.player.rate == 0)
    }

    @Test func cancelledImportKeepsThePreviousClipUsable() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let previous = try #require(editor.info)
        let summary = editor.status
        let clip = try #require(editor.clipID)
        editor.load(folder.appendingPathComponent("cancelled.mov"))
        editor.importTask?.cancel()
        await editor.importTask?.value
        #expect(editor.info?.url == previous.url && editor.status == summary)
        #expect(editor.clipID == clip)
        editor.seek(0.5)
        editor.seek(1)
        editor.load(previous.url)
        await editor.importTask?.value
        #expect(editor.clipID != clip)
        try await eventually("the reloaded clip starts at its first frame") {
            editor.currentFrame == 1 && showing(editor, previous.firstFrameTime)
        }
        #expect(editor.canExport && editor.error == nil)
    }

    private func heldSample() throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        let pixel = try #require(buffer)
        return try #require(OpeningFrame.immediateSample(pixel))
    }

    @Test func heldFrameKeepsItsOwnCropUntilReplacementOrTimeout() async throws {
        let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        defer { view.clearHeldFrame() }
        view.sourceSize = CGSize(width: 640, height: 360)
        view.crop = Crop(x: 0.25, y: 0, width: 0.5, height: 0.5)
        view.layout()
        let sample = try heldSample()
        func heldLayer() -> AVSampleBufferDisplayLayer? {
            view.viewport.layer?.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first
        }

        view.holdFrame(sample)
        view.previewIncludesCrop = true
        view.frame.size = CGSize(width: 160, height: 90)
        view.layout()
        // No player is attached. The old 250 ms timer would expose a blank view.
        try await Task.sleep(for: .milliseconds(350))
        let first = try #require(heldLayer())
        view.holdFrame(nil)
        #expect(heldLayer() === first)
        #expect(first.frame == CGRect(x: -80, y: -90, width: 320, height: 180))
        #expect(view.playerLayer.frame == CGRect(x: 0, y: 0, width: 160, height: 90))

        view.zoom.zoomIn()
        view.layout()
        #expect(first.frame == CGRect(x: -120, y: -123.75, width: 400, height: 225))
        #expect(view.playerLayer.frame == CGRect(x: -20, y: -11.25, width: 200, height: 112.5))
        view.zoom = VideoZoom()
        view.layout()

        view.holdFrame(sample)
        #expect(first.superlayer == nil)
        view.previewIncludesCrop = false
        view.frame.size = CGSize(width: 320, height: 180)
        view.layout()
        let second = try #require(heldLayer())
        #expect(second.frame == CGRect(x: 0, y: 0, width: 320, height: 180))
        try await eventually("release the held frame even if the player never becomes ready") {
            heldLayer() == nil
        }
    }

    @Test func videoZoomStepsAreReversibleAndBounded() {
        var zoom = VideoZoom()
        var scales = [zoom.scale]
        for _ in 0..<20 where zoom.canZoomIn {
            zoom.zoomIn()
            scales.append(zoom.scale)
        }
        zoom.zoomIn()
        #expect(scales[1] == 1.25)
        #expect(zoom.scale == 16)
        for previous in scales.dropLast().reversed() {
            zoom.zoomOut()
            #expect(zoom.scale == previous)
        }
        zoom.zoomOut()
        #expect(zoom == VideoZoom())
    }

    @Test func videoShortcutsWorkBeforeOpeningTheViewMenu() throws {
        let view = PlayerView()
        // Simulate several shortcuts before the next SwiftUI layout.
        var changes: [CGFloat] = []
        view.onZoom = { changes.append($0.scale) }
        func key(_ character: String, _ flags: NSEvent.ModifierFlags = .command) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                      timestamp: 0, windowNumber: 0, context: nil,
                                                      characters: character, charactersIgnoringModifiers: character,
                                                      isARepeat: false, keyCode: 0))
            return view.performKeyEquivalent(with: event)
        }
        #expect(try key("+", [.command, .shift]))
        #expect(try key("="))
        #expect(try key("-"))
        #expect(view.zoom.scale == 1.25)
        #expect(try key("0"))
        #expect(view.zoom.scale == 1)
        #expect(try !key("+", []))
        #expect(try !key("=", [.command, .option]))
        #expect(changes == [1.25, 1.5625, 1.25, 1])
    }

    func cropEvent(_ type: NSEvent.EventType, at point: CGPoint, in overlay: NSView,
                           flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: overlay.convert(point, to: nil),
                                        modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test func zoomedVideoPansWithinBoundsAndKeepsCropCoordinates() throws {
        let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let overlay = view.overlay
        view.sourceSize = CGSize(width: 400, height: 225)
        overlay.sourceSize = view.sourceSize
        view.zoom.zoomIn()
        view.layout()
        func drag(_ start: CGPoint, _ end: CGPoint, _ flags: NSEvent.ModifierFlags = []) throws {
            overlay.mouseDown(with: try cropEvent(.leftMouseDown, at: start, in: overlay, flags: flags))
            overlay.mouseDragged(with: try cropEvent(.leftMouseDragged, at: end, in: overlay, flags: flags))
            overlay.mouseUp(with: try cropEvent(.leftMouseUp, at: end, in: overlay, flags: flags))
            view.layout()
        }
        #expect(view.playerLayer.frame == CGRect(x: -40, y: -22.5, width: 400, height: 225))
        try drag(CGPoint(x: 50, y: 50), CGPoint(x: 220, y: 130))
        #expect(view.playerLayer.frame == CGRect(x: 0, y: -45, width: 400, height: 225))
        view.editing = true
        view.layout()
        try drag(CGPoint(x: 220, y: 130), CGPoint(x: 50, y: 50))
        #expect(view.playerLayer.frame == CGRect(x: -80, y: 0, width: 400, height: 225))
        #expect(overlay.crop == Crop())
        // A subpixel inset still covers every source pixel and cannot move.
        let full = Crop(x: 0.001, width: 0.999)
        overlay.crop = full
        try drag(CGPoint(x: 50, y: 50), CGPoint(x: 220, y: 130))
        #expect(view.playerLayer.frame == CGRect(x: 0, y: -45, width: 400, height: 225))
        #expect(overlay.crop == full)
        try drag(CGPoint(x: 220, y: 130), CGPoint(x: 50, y: 50))
        let crop = Crop(x: 0.25, y: 50.0 / 225, width: 0.45, height: 100.0 / 225)
        overlay.crop = crop
        // Start outside and cross the crop without moving it.
        try drag(CGPoint(x: 5, y: 5), CGPoint(x: 120, y: 90))
        #expect(view.playerLayer.frame == CGRect(x: 0, y: -45, width: 400, height: 225))
        #expect(overlay.crop == crop)
        try drag(CGPoint(x: 150, y: 120), CGPoint(x: 50, y: 50), .command)
        #expect(view.playerLayer.frame == CGRect(x: -80, y: 0, width: 400, height: 225))
        #expect(overlay.crop == crop)
        try drag(CGPoint(x: 100, y: 50), CGPoint(x: 110, y: 60))
        try drag(CGPoint(x: 215, y: 65), CGPoint(x: 225, y: 65))
        #expect(overlay.crop.pixelRect(width: 400, height: 225) == CGRect(x: 110, y: 60, width: 190, height: 100))
        view.zoom = VideoZoom()
        view.layout()
        #expect(view.playerLayer.frame == view.bounds)
        view.zoom.zoomIn()
        view.layout()
        #expect(view.playerLayer.frame.origin == CGPoint(x: -40, y: -22.5))
    }

    @Test func changingZoomOrLeavingCropCancelsAnUnfinishedCropDrag() throws {
        for changeZoom in [true, false] {
            let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
            view.editing = true
            view.layout()
            let overlay = view.overlay
            overlay.mouseDown(with: try cropEvent(.leftMouseDown, at: .zero, in: overlay, flags: []))
            overlay.mouseDragged(with: try cropEvent(.leftMouseDragged, at: CGPoint(x: 32, y: 18), in: overlay, flags: []))
            let resized = overlay.crop
            #expect(resized != Crop())
            if changeZoom { view.zoom.zoomIn() } else { view.editing = false }
            view.layout()
            overlay.mouseDragged(with: try cropEvent(.leftMouseDragged, at: CGPoint(x: 200, y: 150), in: overlay, flags: []))
            #expect(overlay.crop == resized)
        }
    }

    @Test func narrowOutputPreviewKeepsTheExportAspect() {
        let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 500, height: 512))
        view.outputRatio = 1.0 / 4096
        view.layout()
        #expect(view.viewport.frame.width == 0.125)
        #expect(view.viewport.frame.height == 512)
    }

    @Test func newerImportSupersedesOlderAndFailuresAreReported() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try await helper.fixture(in: folder), second = try await helper.fixture(in: folder, rotated: true)
        let editor = Editor()
        editor.videoZoom.zoomIn()
        editor.load(first)
        editor.load(second)
        await editor.importTask?.value
        #expect(editor.videoZoom == VideoZoom())
        #expect(editor.info?.url == second && editor.info?.width == 48 && editor.error == nil && !editor.loading)
        // A file whose frames cannot be decoded is reported and leaves the loaded clip in place.
        editor.videoZoom.zoomIn()
        editor.load(try await helper.undecodableFixture(in: folder))
        await editor.importTask?.value
        #expect(editor.error == LoopsmithError.undecodableVideo.errorDescription)
        #expect(editor.info?.url == second && !editor.loading)
        #expect(editor.videoZoom.scale == 1.25)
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

    /// A positive rate can precede playback while AVPlayer waits for media.
    /// Capture the first playing clock synchronously so a superseded seek
    /// cannot run into the expected frame before the test samples it.
    func expectPlaybackStart(_ editor: Editor, at target: Double) async throws {
        let player = editor.player
        let first = OSAllocatedUnfairLock(initialState: Double?.none)
        let observation = player.publisher(for: \.timeControlStatus)
            .first { $0 == .playing }
            .sink { _ in
                let clock = player.currentTime().seconds
                first.withLock { $0 = clock }
            }
        defer { observation.cancel() }
        editor.togglePlayback()
        #expect(editor.currentFrame == editor.frameNumber(at: target))
        #expect(editor.playing && player.rate == 0) // The seek completion starts playback.
        func playbackState() -> String {
            "playback at \(target) s, clock \(player.currentTime().seconds), rate \(player.rate), "
                + "status \(player.timeControlStatus.rawValue), waiting \(player.reasonForWaitingToPlay?.rawValue ?? "no"), "
                + "seeking \(editor.seekID != nil), playing \(editor.playing), error \(editor.error ?? "none")"
        }
        try await eventually(playbackState()) { first.withLock { $0 != nil } }
        let clock = try #require(first.withLock { $0 })
        #expect(((target - VideoInfo.roundingSlack)..<(target + 0.1)).contains(clock))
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

    @Test func startAndEndControlsUseTheSnappedFrames() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        // A step of one makes each source frame an End tick.
        editor.setStart(0.066); #expect(near(editor.start, 0.1))
        editor.setStart(0.049); #expect(near(editor.start, 0))
        editor.setStart(1.99); #expect(near(editor.start, 1.9))
        editor.setStart(0)
        editor.setEnd(0)
        #expect(near(editor.selectionEnd, 0.1) && near(editor.endMarker, 0) && !editor.endIsBoundary)
        editor.setEnd(0.44)
        #expect(near(editor.selectionEnd, 0.4) && near(editor.endMarker, 0.4) && editor.endIsBoundary)
        editor.setEnd(1.97)
        #expect(editor.endMarker == info.duration && editor.selectionEnd == info.duration && editor.sampleTimes.count == 20)
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        try await show(editor, editor.endMarker) // Go to End displays the last raster frame.
        #expect(editor.currentFrame == 20)
        editor.setSelectionEdge(.end)
        #expect(editor.endMarker == info.duration && editor.endIsBoundary && editor.sampleTimes.count == 20)
        try await show(editor, 0.33)
        editor.setSelectionEdge(.start)
        #expect(near(editor.start, 0.3))
        try await show(editor, 1.04)
        editor.setSelectionEdge(.end)
        #expect(near(editor.selectionEnd, 1.0) && near(editor.endMarker, 1.0) && editor.canExport)
        editor.loopCount = 1
        #expect(near(editor.selectionEnd, 1.1) && near(editor.endMarker, 1.0) && !editor.endIsBoundary)
        try await show(editor, info.duration)
        editor.setSelectionEdge(.end)
        #expect(near(editor.selectionEnd, info.duration) && near(editor.endMarker, 1.9))
        // After playback, the paused position is the start of the frame on screen.
        editor.setStart(0); editor.togglePlayback()
        try await Task.sleep(nanoseconds: 300_000_000)
        editor.togglePlayback()
        try await eventually("the paused seek") { !editor.playing && showing(editor, editor.playhead) }
        #expect(info.nearestFrameStart(editor.playhead) == editor.playhead)
    }

    @Test func endSnapsToTheGridAndLoopTypeControlsWhichSamplesAreExported() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        // The 10 fps fixture starts at a step of 1 (about 15 fps is the default target).
        #expect(editor.frameStep == 1 && editor.outputFrameRate == 10 && editor.maximumFrameStep == 10)
        #expect(editor.selectionFitNote == "Loops evenly")
        editor.frameStep = 4
        #expect(editor.outputFrameRate == 2.5 && editor.settings.fps == 2.5)
        // Frame 12 snaps to the tick at frame 13. Repeating Normal and Reverse use frames 1, 5 and 9.
        editor.setEnd(1.1)
        #expect(abs(editor.endMarker - 1.2) < 1e-9 && editor.endIsBoundary)
        #expect(editor.settings.frameIndices == [0, 1, 2] && editor.sampleTimes.count == 3)
        #expect(editor.selectionFitNote == "Loops evenly (3 steps of 4 frames)")
        editor.loopType = .reverse; editor.loopCount = 3
        #expect(editor.settings.frameIndices == [2, 1, 0] && editor.endIsBoundary)
        editor.loopType = .palindrome
        #expect(editor.settings.frameIndices == [0, 1, 2, 3, 2, 1] && !editor.endIsBoundary)
        #expect(editor.sampleTimes.count == 4 && abs(editor.sampleTimes[3] - editor.endMarker) < 1e-9)
        #expect(editor.selectionFitNote == "Turns around on End (frame 13)")
        editor.loopCount = 1
        #expect(editor.settings.frameIndices == [0, 1, 2, 3, 2, 1, 0])
        editor.loopType = .reverse
        #expect(editor.settings.frameIndices == [3, 2, 1, 0] && editor.selectionFitNote == "Starts on End (frame 13)")
        editor.loopType = .normal
        #expect(editor.settings.frameIndices == [0, 1, 2, 3] && editor.selectionFitNote == "Ends on End (frame 13)")
        // Changes to Start and Frame step keep the marker at the chosen time.
        editor.setStart(0.3)
        #expect(abs(editor.endMarker - 1.2) < 1e-9)
        #expect(editor.selectionFitNote == "Ends on frame 12, 1 before End")
        editor.frameStep = 3
        #expect(abs(editor.endMarker - 1.2) < 1e-9)
        editor.setEnd(1.99)
        #expect(abs(editor.endMarker - 1.8) < 1e-9 && !editor.endIsBoundary)
        editor.setEnd(2)
        #expect(editor.endMarker == editor.info?.duration && editor.endIsBoundary)
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        try await show(editor, 1.12)
        editor.setSelectionEdge(.end)
        #expect(abs(editor.endMarker - 1.2) < 1e-9)
    }

    @Test func offGridClipBoundaryKeepsTheLastExportSample() {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 2.0504, width: 80, height: 48, fps: 10,
                             frameTimes: (0..<21).map { Double($0) / 10 })
        editor.info = info
        editor.frameStep = 1
        editor.setEnd(2.0)
        #expect(editor.endMarker == 2.0 && editor.settings.sourceFrameCount == 20)
        editor.setEnd(2.05) // A model request short of the actual duration still snaps.
        #expect(editor.endMarker == 2.0 && editor.settings.sourceFrameCount == 20)
        editor.setEnd(info.duration)
        #expect(editor.endMarker == info.duration && editor.selectionEnd == info.duration && editor.endIsBoundary)
        #expect(editor.settings.sourceFrameCount == 21 && editor.sampleTimes.last == 2.0)
        let partialSeam = 0.5.formatted(.number)
        #expect(editor.selectionFitNote == "Uneven loop seam (\(partialSeam) of 1 source frame)")

        editor.frameStep = 4
        editor.setEnd(info.duration)
        #expect(editor.endMarker == info.duration && editor.settings.sourceFrameCount == 6)
        #expect(editor.sampleTimes.last == 2.0)
    }

    @Test func loopSeamAllowsClipDurationRoundingAtTheToleranceLimit() {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 0.998, width: 80, height: 48, fps: 30,
                             frameTimes: (0..<30).map { Double($0) / 30 })
        editor.info = info
        editor.frameStep = 1
        editor.setEnd(info.duration)
        #expect(editor.settings.sourceFrameCount == 30)
        #expect(editor.selectionFitNote == "Loops evenly")
    }

    @Test func draggingEndToTheClipDurationSelectsTheBoundary() {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 2.0515, width: 80, height: 48, fps: 10,
                             frameTimes: (0..<21).map { Double($0) / 10 })
        editor.info = info
        editor.frameStep = 4
        editor.setEnd(2.051)
        #expect(editor.endMarker == 2.0 && editor.settings.sourceFrameCount == 5)
        editor.setEnd(info.duration)
        #expect(editor.endMarker == info.duration && editor.settings.sourceFrameCount == 6)
    }

    @Test func endSnappingKeepsTheBoundaryAtTheRoundingTolerance() {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 0.562, width: 80, height: 48, fps: 25,
                             frameTimes: (0..<14).map { Double($0) / 25 })
        editor.info = info
        editor.frameStep = 1
        editor.setEnd(0.560)
        #expect(editor.endMarker == info.duration)
        #expect(editor.settings.sourceFrameCount == 14)
    }

    @Test func selectionReadoutUsesSourceFramesAndEndSemantics() throws {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 2, width: 80, height: 48,
                             fps: 10, frameTimes: (0..<20).map { Double($0) / 10 })
        editor.info = info
        editor.frameStep = 2
        editor.setEnd(info.duration)
        editor.setStart(0.5)
        editor.setEnd(1.5)
        editor.playhead = editor.start
        let first = try #require(editor.selectionPosition)
        #expect(first.frame == 1 && first.count == 10)
        #expect(first.seconds == 0 && first.duration == 1)
        editor.playhead = 0.4
        #expect(editor.selectionPosition?.frame == -1)
        #expect((editor.selectionPosition?.seconds ?? 0) < 0)
        editor.playhead = 1.5
        #expect(editor.selectionPosition?.frame == 11)
        editor.loopCount = 1
        let included = try #require(editor.selectionPosition)
        #expect(included.count == 11 && abs(included.duration - 1.1) < 1e-8)
        editor.setEnd(info.duration)
        #expect(editor.selectionPosition?.count == 15)
        editor.setEnd(editor.start)
        #expect(editor.selectionPosition?.count == 1)
        #expect(editor.frameNumber(at: editor.start) == 6)
    }

    @Test func markerFrameNumbersMatchTheCounterThroughTheClipBoundary() {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1.0004, width: 80, height: 48, fps: 10,
                             frameTimes: (0...10).map { Double($0) / 10 })
        editor.info = info
        editor.frameStep = 1
        let tick = info.rasterTime(info.frameCount - 1)
        let timeline = TimelineView(frame: NSRect(x: 0, y: 0, width: 220, height: 36))
        timeline.duration = info.duration
        #expect(editor.frameNumber(at: editor.start) == 1)
        editor.setEnd(tick)
        #expect(editor.endMarker == tick && editor.settings.sourceFrameCount == 10)
        #expect(editor.frameNumber(at: editor.endMarker) == 11)
        editor.setEnd(info.duration)
        #expect(editor.endMarker == info.duration && editor.settings.sourceFrameCount == 11)
        #expect(editor.frameNumber(at: editor.endMarker) == 11)
        editor.setStart(tick)
        editor.setEnd(tick)
        timeline.start = editor.start
        timeline.endMarker = editor.endMarker
        #expect(timeline.marker(at: NSPoint(x: 188, y: 5)) == .start)
        #expect(timeline.marker(at: NSPoint(x: 213, y: 5)) == .end)
        #expect(editor.frameNumber(at: editor.start) == 11)
    }

    @Test func endStaysFixedWhenStartOrFrameStepChanges() {
        let editor = Editor()
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 2, width: 80, height: 48, fps: 10,
                             frameTimes: (0..<20).map { Double($0) / 10 })
        editor.info = info
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        editor.setEnd(info.duration)
        let fullEnd = editor.endMarker
        #expect(fullEnd == info.duration)
        editor.frameStep = 3
        editor.loopCount = 1
        #expect(editor.endMarker == fullEnd && editor.endIsBoundary && editor.selectionEnd == fullEnd)
        #expect(editor.selectionFitNote == "Ends on frame 19")
        editor.setStart(1.9)
        #expect(editor.endMarker == fullEnd && editor.settings.sourceFrameCount == 1)
        editor.setStart(0)

        editor.loopCount = 0
        editor.frameStep = 4
        editor.setEnd(1.1) // snaps to 1.2 s
        let chosenEnd = editor.endMarker
        #expect(near(chosenEnd, 1.2))
        editor.setStart(0.3)
        #expect(editor.endMarker == chosenEnd && editor.endIsBoundary)
        #expect(editor.selectionFitNote == "Uneven loop seam (1 of 4 source frames)")
        editor.setStart(0)
        editor.frameStep = 5
        #expect(editor.endMarker == chosenEnd && editor.endIsBoundary)
        #expect(editor.selectionFitNote == "Uneven loop seam (2 of 5 source frames)")
        editor.loopType = .palindrome
        #expect(editor.endMarker == chosenEnd && !editor.endIsBoundary)
        #expect(editor.selectionFitNote == "Turns around on frame 11, 2 before End")
        editor.loopType = .normal
        editor.setStart(1.9)
        #expect(editor.start == chosenEnd && editor.endMarker == chosenEnd && !editor.endIsBoundary)
        #expect(editor.settings.sourceFrameCount == 1 && editor.selectionFitNote == "One-frame loop")
    }

    @Test func frameSteppingContinuesThroughAHeldSourceFrame() {
        let editor = Editor()
        editor.info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1, width: 80, height: 48, fps: 10,
                                frameTimes: [0, 0.1, 0.2, 0.9])
        editor.seek(0.2)
        for frame in 4...10 {
            editor.step(1)
            #expect(editor.currentFrame == frame)
        }
        editor.step(1)
        #expect(editor.currentFrame == 10)
        editor.step(-1)
        #expect(editor.currentFrame == 9)
    }

    @Test func outsideDragsAtFitLeaveCropUntouchedAndMovingKeepsPixelSize() throws {
        let overlay = CropOverlay(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
        overlay.sourceSize = overlay.bounds.size
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, option: Bool = false) throws -> NSEvent {
            try cropEvent(type, at: CGPoint(x: x, y: y), in: overlay, flags: option ? .option : [])
        }
        let crop = Crop(x: 81.0 / 960, y: 80.0 / 540, width: 522.0 / 960, height: 283.0 / 540)
        overlay.crop = crop
        for option in [false, true] {
            overlay.mouseDown(with: try mouse(.leftMouseDown, 10, 10, option: option))
            overlay.mouseDragged(with: try mouse(.leftMouseDragged, 300, 300, option: option))
            overlay.mouseUp(with: try mouse(.leftMouseUp, 300, 300, option: option))
            #expect(overlay.crop == crop)
        }
        overlay.mouseDown(with: try mouse(.leftMouseDown, 200, 200))
        overlay.mouseDragged(with: try mouse(.leftMouseDragged, 206, 203))
        #expect(overlay.crop.pixelRect(width: 960, height: 540) == CGRect(x: 87, y: 83, width: 522, height: 283))
        overlay.mouseUp(with: try mouse(.leftMouseUp, 206, 203))

        // Even when every handle is close to the center, moving and
        // resizing must remain separate gestures.
        overlay.crop = Crop(x: 100.0 / 960, y: 100.0 / 540, width: 20.0 / 960, height: 20.0 / 540)
        overlay.mouseDown(with: try mouse(.leftMouseDown, 110, 110))
        overlay.mouseDragged(with: try mouse(.leftMouseDragged, 116, 113))
        overlay.mouseUp(with: try mouse(.leftMouseUp, 116, 113))
        #expect(overlay.crop.pixelRect(width: 960, height: 540) == CGRect(x: 106, y: 103, width: 20, height: 20))
        overlay.mouseDown(with: try mouse(.leftMouseDown, 126, 113))
        overlay.mouseDragged(with: try mouse(.leftMouseDragged, 136, 113))
        overlay.mouseUp(with: try mouse(.leftMouseUp, 136, 113))
        #expect(overlay.crop.pixelRect(width: 960, height: 540) == CGRect(x: 106, y: 103, width: 30, height: 20))
    }

    @Test func numericFieldsDiscardDraftsAndOnlyCommitChangedIntegers() {
        let editor = Editor()
        editor.loopCount = 40_000
        let field = IntegerField.Field()
        field.value = Binding(get: { editor.loopCount }, set: {
            editor.loopCount = min(ExportSettings.maximumAutomaticGIFLoopCount, max(0, $0))
        })
        field.stringValue = "7"
        field.discard()
        #expect(field.stringValue == "40000" && editor.loopCount == 40_000)
        field.commit()
        #expect(editor.loopCount == 40_000)
        field.stringValue = "invalid"
        field.commit()
        #expect(editor.loopCount == 40_000 && field.stringValue == "40000")
        field.stringValue = "50000"
        field.commit()
        #expect(editor.loopCount == 32_767 && field.stringValue == "32767")
        field.stringValue = "12"
        field.commit()
        #expect(editor.loopCount == 12)
    }

    @Test func timelineFitClampsToTheVideoAndShowsAtLeastFourFrames() throws {
        let full = TimelineScale(duration: 3600, frameInterval: 1.0 / 30, window: nil)
        #expect(full.fit(start: 0, end: 3600) == nil)
        #expect(full.fit(start: 100, end: 102) == 99.75...102.25)
        #expect(full.fit(start: 0, end: 2) == 0...2.5)
        #expect(full.fit(start: 3598, end: 3600) == 3597.5...3600)
        let closest = try #require(full.fit(start: 900, end: 900.01))
        let zoomed = TimelineScale(duration: full.duration, frameInterval: full.frameInterval, window: closest)
        #expect(abs(closest.upperBound - closest.lowerBound - 4.0 / 30) < 1e-9)
        #expect(zoomed.handle(.end, start: 900, end: 2100, playhead: 900, width: 820) == nil)
    }

    @Test func scrollingOnlyPansAnAlreadyZoomedTimeline() {
        let view = TimelineView(frame: NSRect(x: 0, y: 0, width: 220, height: 36))
        view.duration = 100
        var interacting = false
        view.onInteraction = { interacting = $0 }
        #expect(!view.scroll(at: .zero, deltaX: 20, precise: true, phase: .began))
        #expect(view.visibleWindow == nil && !interacting)
        view.visibleWindow = 40...60
        #expect(!view.scroll(at: .zero, deltaX: 0, precise: true, phase: .changed))
        #expect(view.visibleWindow == 40...60 && !interacting)
        #expect(view.scroll(at: .zero, deltaX: 20, precise: true, phase: .changed))
        #expect(view.visibleWindow == 38...58 && interacting)
        #expect(!view.scroll(at: .zero, deltaX: 0, precise: true, phase: .ended))
        #expect(!interacting)
        #expect(view.scroll(at: .zero, deltaX: -20, precise: true, phase: .began))
        view.visibleWindow = nil
        #expect(!view.scroll(at: .zero, deltaX: 0, precise: true, phase: .cancelled))
        #expect(!interacting)
        view.visibleWindow = 38...58
        view.enabled = false
        #expect(!view.scroll(at: .zero, deltaX: 20, precise: true, phase: .began))
        #expect(view.visibleWindow == 38...58 && !interacting)
    }

    @Test func zoomedTimelineFollowsOnlyWhenThePlayheadLeavesTheWindow() {
        let scale = TimelineScale(duration: 100, frameInterval: 0.1, window: 40...50)
        #expect(scale.following(45, forward: true) == scale.window)
        #expect(scale.following(50, forward: true) == scale.window)
        #expect(scale.following(51, forward: true) == 50...60)
        #expect(scale.following(39, forward: false) == 30...40)
        #expect(scale.following(10, forward: true) == 9...19)
        #expect(scale.following(0, forward: false) == 0...10)
        #expect(scale.following(99.9, forward: true) == 90...100)
        let full = TimelineScale(duration: 100, frameInterval: 0.1, window: nil)
        #expect(full.following(50, forward: true) == nil)
    }

    @Test func zoomButtonRefitsBeforeShowingTheFullVideo() {
        func target(_ window: ClosedRange<Double>?) -> ClosedRange<Double>? {
            TimelineScale(duration: 100, frameInterval: 1.0 / 30, window: window)
                .zoomButtonTarget(start: 40, end: 60)
        }
        let fitted = target(nil)
        #expect(fitted == 37.5...62.5)
        #expect(target(50...75) == fitted)
        #expect(target(45...55) == fitted)
        #expect(target(fitted) == nil)
    }

    @Test func zoomedTimelineSeeksAndPansWithoutChangingZoomOrMarkers() throws {
        let timeline = TimelineView(frame: NSRect(x: 0, y: 0, width: 220, height: 36))
        timeline.duration = 100
        timeline.visibleWindow = 40...60
        timeline.start = 45; timeline.endMarker = 55
        var seek: Double?, editedStart: Double?
        timeline.onSeek = { seek = $0 }
        timeline.onStart = { editedStart = $0 }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) throws -> NSEvent {
            let point = timeline.convert(NSPoint(x: x, y: y), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        var tooltip: TimelineMarker?
        timeline.onMarkerChange = { tooltip = $0 }
        timeline.playhead = timeline.start
        timeline.mouseMoved(with: try mouse(.mouseMoved, 60, 6))
        #expect(tooltip == .start)
        timeline.mouseMoved(with: try mouse(.mouseMoved, 60, 26))
        #expect(tooltip == .playhead)
        timeline.mouseDown(with: try mouse(.leftMouseDown, 60, 26))
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, 110, -5))
        timeline.mouseExited(with: try mouse(.leftMouseDragged, 110, -5))
        #expect(tooltip == .playhead && seek == 50)
        timeline.mouseUp(with: try mouse(.leftMouseUp, 110, -5))
        #expect(tooltip == nil)
        timeline.mouseDown(with: try mouse(.leftMouseDown, 110, 34))
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, 230, 34))
        timeline.mouseUp(with: try mouse(.leftMouseUp, 230, 34))
        #expect(timeline.visibleWindow == 80...100)
        #expect(seek == 50 && editedStart == nil)
        timeline.mouseDown(with: try mouse(.leftMouseDown, 110, 20, clicks: 2))
        timeline.mouseUp(with: try mouse(.leftMouseUp, 110, 20, clicks: 2))
        #expect(timeline.visibleWindow == 80...100 && seek == 90)
        timeline.visibleWindow = nil
        timeline.start = 50; timeline.endMarker = 50
        #expect(timeline.marker(at: NSPoint(x: 98, y: 6)) == .start)
        #expect(timeline.marker(at: NSPoint(x: 122, y: 6)) == .end)
        timeline.mouseDown(with: try mouse(.leftMouseDown, 98, 6))
        #expect(editedStart == nil)
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, 96, 6))
        #expect(editedStart == 49)
    }

    @Test func timelineZoomShowsTicksForLongSelections() {
        let editor = Editor()
        editor.info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 3000, width: 80, height: 48, fps: 10,
                                frameTimes: (0..<30000).map { Double($0) / 10 })
        editor.frameStep = 1
        editor.setEnd(3000)
        #expect(editor.sampleTimes.isEmpty)
        let ticks = editor.sampleTimes(in: 2000...2001)
        #expect(ticks.count == 11 && ticks.first == 2000 && ticks.last == 2001)
        #expect(editor.sampleTimes(in: 2000.09...2000.11) == [2000.1])
    }

    @Test func clickingAMarkerGrabsItWithoutChangingTheSelection() throws {
        let timeline = TimelineView(frame: NSRect(x: 0, y: 0, width: 220, height: 35))
        timeline.duration = 2
        timeline.start = 0.5; timeline.endMarker = 1.2
        var editedStart: Double?, editedEnd: Double?, seek: Double?
        timeline.onStart = { editedStart = $0 }
        timeline.onEnd = { editedEnd = $0 }
        timeline.onSeek = { seek = $0 }
        func mouse(_ type: NSEvent.EventType, at x: CGFloat, y: CGFloat = 5) throws -> NSEvent {
            let point = timeline.convert(NSPoint(x: x, y: y), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        var tooltip: TimelineMarker?
        timeline.onMarkerChange = { tooltip = $0 }
        timeline.mouseMoved(with: try mouse(.mouseMoved, at: 60))
        #expect(tooltip == .start)
        timeline.mouseMoved(with: try mouse(.mouseMoved, at: 100))
        #expect(tooltip == nil)
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 122))
        #expect(tooltip == .end)
        #expect(editedEnd == nil)
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 123, y: -30))
        timeline.mouseExited(with: try mouse(.leftMouseDragged, at: 123, y: -30))
        #expect(tooltip == .end)
        #expect(editedEnd == 1.21 && editedStart == nil)
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 123, y: -30))
        #expect(tooltip == nil)
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 67))
        #expect(editedStart == nil)
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 65))
        #expect(editedStart == 0.48 && editedEnd == 1.21)
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 65))
        #expect(tooltip == .start)
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 100, y: 20))
        #expect(seek == 0.9)
        timeline.duration = 0.0005
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 110, y: 20))
        #expect(seek == 0.00025)
    }

    @MainActor private struct PlaybackFrames {
        var outputs: [AVPlayerItem: AVPlayerItemVideoOutput] = [:]

        private mutating func attach(to player: AVQueuePlayer) {
            let items = Set(player.items())
            outputs = outputs.filter { items.contains($0.key) }
            for item in items where outputs[item] == nil {
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                item.add(output); outputs[item] = output
            }
        }

        mutating func next(in player: AVQueuePlayer) -> Double? {
            attach(to: player)
            guard let item = player.currentItem, let output = outputs[item] else { return nil }
            let now = output.itemTime(forHostTime: CACurrentMediaTime())
            var display = CMTime.invalid
            guard output.hasNewPixelBuffer(forItemTime: now),
                  output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &display) != nil, display.isNumeric else { return nil }
            return display.seconds
        }
    }

    @Test func playbackUsesRoundedPresentationTimesAtTheSeam() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, timescale: 1000) { @Sendable index in
            CMTime(value: Int64((Double(index) * 1000 / 30).rounded()), timescale: 1000)
        })
        let info = try #require(editor.info)
        editor.frameStep = 1
        editor.setStart(info.rasterTime(2)) // raster 66.667 ms, stored as 67 ms
        editor.setEnd(info.rasterTime(7)) // raster 233.333 ms, stored as 233 ms
        #expect(editor.settings.sourceFrameCount == 5)
        try await show(editor, editor.start)
        editor.togglePlayback()
        defer { editor.pause() }
        try await eventually("the looper item") { editor.player.currentItem?.forwardPlaybackEndTime.isNumeric == true }
        let cut = try #require(editor.player.currentItem?.forwardPlaybackEndTime.seconds)
        #expect(cut < info.frameTimes[7] && info.frameTimes[7] - cut < 1e-5)

        var output = PlaybackFrames(), order: [Int] = []
        var lastClock = 0.0, wraps = 0, completeCycles = 0
        let expected = [67, 100, 133, 167, 200]
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline && completeCycles < 2 {
            if let time = output.next(in: editor.player) {
                // The first buffer can be delivered with a time inside its display interval.
                let tick = time * 1000 + 1e-6
                let frame = [67, 100, 133, 167, 200, 233].last { Double($0) <= tick } ?? Int(tick)
                if order.last != frame {
                    order.append(frame)
                    if order.suffix(expected.count).elementsEqual(expected) { completeCycles += 1 }
                }
            }
            let clock = editor.player.currentTime().seconds
            if clock < lastClock - 0.05 { wraps += 1 }
            lastClock = clock
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        #expect(completeCycles >= 2, "displayed order: \(order), wraps: \(wraps)")
        #expect(order.allSatisfy(expected.contains), "displayed order: \(order)")

        editor.setEnd(info.rasterTime(3))
        var trimmed: [Double] = []
        lastClock = 0; wraps = 0
        let trimDeadline = Date().addingTimeInterval(10)
        while Date() < trimDeadline && (trimmed.count < 3 || wraps < 3) {
            if let time = output.next(in: editor.player) { trimmed.append(time) }
            let clock = editor.player.currentTime().seconds
            if clock < lastClock - 0.015 { wraps += 1 }
            lastClock = clock
            #expect(editor.currentFrame == 3)
            editor.setSelectionEdge(.start)
            #expect(editor.start == info.rasterTime(2))
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        #expect(wraps >= 3 && trimmed.count >= 3)
        #expect(trimmed.allSatisfy { $0 >= 0.067 - 1e-9 && $0 < 0.100 }, "trimmed output: \(trimmed)")
        editor.pause()
        #expect(editor.currentFrame == 3)
        // A pause during the one-picture wrap can settle inside the picture.
        // Check the decoded frame and raster position independently.
        let interval = info.frameTimes[2]..<info.frameTimes[3]
        var display = CMTime.invalid
        try await eventually(
            "paused rounded frame, clock \(editor.player.currentTime().seconds), display \(display.seconds), "
                + "seeking \(editor.seekID != nil), playhead \(editor.playhead)"
        ) {
            guard editor.seekID == nil, editor.player.rate == 0,
                  let item = editor.player.currentItem, let frames = output.outputs[item] else { return false }
            let now = item.currentTime()
            return interval.contains(now.seconds)
                && frames.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &display) != nil
                && interval.contains(display.seconds)
        }
        #expect(editor.playhead == info.rasterTime(2))
    }

    @Test func activePlaybackFailureStopsTheLoopButRetiredItemsAreIgnored() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let original = try #require(editor.player.currentItem)
        editor.setStart(0.3); editor.setEnd(1.5)
        let start = editor.start, end = editor.endMarker
        editor.togglePlayback()
        #expect(editor.player.currentItem === original)
        try await eventually("the first wrap retires the original item") {
            editor.player.currentItem != nil && editor.player.currentItem !== original
        }
        let replica = try #require(editor.player.currentItem)

        func fail(_ item: AVPlayerItem, message: String) {
            let error = NSError(domain: "PlaybackTest", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
        }
        let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        view.layout()
        editor.playerView = view
        view.holdFrame(try heldSample())
        let held = try #require(view.viewport.layer?.sublayers?.first { $0 is AVSampleBufferDisplayLayer })
        fail(original, message: "Retired item")
        fail(replica, message: "Active decoder failed")
        try await eventually("the active playback error") { editor.error != nil }
        #expect(held.superlayer == nil)
        #expect(editor.error == "The video cannot be played: Active decoder failed")
        #expect(!editor.playing && editor.player.rate == 0)
        #expect(editor.start == start && editor.endMarker == end && editor.info != nil)

        #expect(editor.player.currentItem == nil)
        editor.error = nil
        editor.togglePlayback()
        try await eventually("playback retry") { editor.player.currentItem != nil && editor.player.rate > 0 }
        let retried = try #require(editor.player.currentItem)
        #expect(retried !== replica)
        fail(replica, message: "Late failure from the retired replica")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(editor.playing && editor.error == nil)

        let beforePause = try #require(editor.player.currentItem)
        fail(beforePause, message: "Failure from a playback session replaced by Pause")
        editor.pause()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!editor.playing)
        #expect(editor.error == nil, "Pause error \(editor.error ?? "none")")
    }

    @Test func failureFromActiveItemSurvivesQueueAdvance() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await helper.fixture(in: folder)
        let editor = try await loaded(url)
        let first = try #require(editor.player.currentItem)
        let next = AVPlayerItem(url: url)
        editor.player.insert(next, after: first)
        let error = NSError(domain: "PlaybackTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Active item before advance"])
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: first,
                                        userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
        editor.player.advanceToNextItem()
        #expect(editor.player.currentItem === next)
        try await eventually("the active item failure after queue advance") { editor.error != nil }
        #expect(editor.error == "The video cannot be played: Active item before advance")
    }

    @Test func playerItemStatusFailureAfterImportIsReported() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let item = AVPlayerItem(url: folder.appendingPathComponent("missing.mov"))
        editor.player.replaceCurrentItem(with: item)
        try await eventually("a failed playback item and alert") { item.status == .failed && editor.error != nil }
        #expect(editor.error?.hasPrefix("The video cannot be played:") == true)
        #expect(!editor.playing && editor.info != nil)
    }

    /// Wait for a displayed interior frame on the next replica. The queue
    /// can change items before the new clock starts. Let playback reach
    /// the frame naturally so no setup seek races the first real seek.
    private func waitForReplica(_ editor: Editor, layer: AVPlayerLayer, in interval: Range<Double>) async throws {
        let player = editor.player
        let previous = try #require(player.currentItem)
        try await eventually(
            "playback on a new replica in \(interval), clock \(player.currentTime().seconds), "
                + "same item \(player.currentItem === previous), ready \(layer.isReadyForDisplay), "
                + "status \(player.timeControlStatus.rawValue), error \(editor.error ?? "none")"
        ) {
            player.currentItem != nil && player.currentItem !== previous
                && player.timeControlStatus == .playing && layer.isReadyForDisplay
                && interval.contains(player.currentTime().seconds)
        }
    }

    @Test(arguments: [-1.0, 1.0]) func steppingAcrossMarkersAfterLoopingKeepsThePicture(direction: Double) async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        editor.setStart(0.5); editor.setEnd(0.9)
        let layer = AVPlayerLayer(player: editor.player)
        editor.togglePlayback()
        defer { editor.pause() }
        try await eventually("the first loop picture") { layer.isReadyForDisplay && editor.player.rate > 0 }
        for _ in 0..<2 {
            try await waitForReplica(editor, layer: layer, in: 0.61..<0.74)
        }
        // Adding an output to a playing replica can stall its clock. Prime
        // only the next item and follow another if we miss its time window.
        var item = try #require(editor.player.items().dropFirst().first)
        var output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        defer { item.remove(output) }
        try await eventually(
            "decoded picture between markers, clock \(editor.player.currentTime().seconds), "
                + "current \(editor.player.currentItem === item), ready \(layer.isReadyForDisplay)"
        ) {
            guard editor.player.currentItem === item else {
                if let next = editor.player.items().dropFirst().first, next !== item {
                    item.remove(output)
                    item = next
                    output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                    item.add(output)
                }
                return false
            }
            let now = item.currentTime()
            return layer.isReadyForDisplay && (0.61..<0.74).contains(now.seconds)
                && output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) != nil
        }
        try await show(editor, direction < 0 ? editor.start : 0.8)
        let lostFrame = OSAllocatedUnfairLock(initialState: false)
        let observation = layer.publisher(for: \.isReadyForDisplay).sink { ready in
            if !ready { lostFrame.withLock { $0 = true } }
        }
        let info = try #require(editor.info)
        func waitForPicture(_ seconds: Double) async throws {
            var lastDisplayTime: Double?
            try await eventually("decoded picture at \(seconds) s, last display time \(String(describing: lastDisplayTime))") {
                // Paused seeks need the picture at the settled item time, even
                // when the output has already delivered that frame.
                guard editor.seekID == nil, showing(editor, seconds) else { return false }
                var display = CMTime.invalid
                guard output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &display) != nil,
                      display.isNumeric else { return false }
                let time = display.seconds
                lastDisplayTime = time
                // The first buffer may carry a time inside the frame interval.
                return info.frameIndex(at: time) == info.frameIndex(at: seconds)
            }
        }
        try await waitForPicture(direction < 0 ? 0.5 : 0.8)
        editor.step(direction)
        try await waitForPicture(direction < 0 ? 0.4 : 0.9)
        #expect(editor.player.currentItem === item)
        #expect(!editor.playing && editor.currentFrame == (direction < 0 ? 5 : 10))
        if direction > 0 {
            editor.step(1)
            try await waitForPicture(1.0)
            #expect(editor.player.currentItem === item)
        }
        #expect(!lostFrame.withLock { $0 })
        let outside = editor.playhead
        editor.togglePlayback()
        #expect(editor.playhead == outside)
        try await eventually("resuming outside the loop") {
            editor.player.rate > 0 && editor.player.currentTime().seconds >= outside - VideoInfo.roundingSlack
        }
        observation.cancel()
        #expect(!lostFrame.withLock { $0 })
        try await eventually("wrapping again at End") {
            editor.player.currentItem !== item && (0.5..<0.9).contains(editor.player.currentTime().seconds)
        }
    }

    @Test(arguments: [false, true])
    func jumpingAcrossEndAndPlayingKeepsThePictureUntilTheLoopWraps(afterWrap: Bool) async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        editor.setStart(1); editor.setEnd(4)
        let layer = AVPlayerLayer(player: editor.player)
        if afterWrap {
            try await show(editor, 3.5)
            editor.togglePlayback()
            try await waitForReplica(editor, layer: layer, in: 1.5..<1.7)
        }
        let original = try #require(editor.player.currentItem)
        try await eventually("the first picture") { layer.isReadyForDisplay }
        let lostFrame = OSAllocatedUnfairLock(initialState: false)
        let observation = layer.publisher(for: \.isReadyForDisplay).sink { ready in
            if !ready { lostFrame.withLock { $0 = true } }
        }
        defer { observation.cancel(); editor.pause() }
        for time in [2.4, 1.2, 5.7, 4.6, 0.3, 4.0, 1.8] {
            editor.seek(time)
            try await expectPlaybackStart(editor, at: time)
            try await eventually("advancing from \(time)") {
                editor.player.rate > 0 && ((time + 0.05)..<(time + 1.25)).contains(editor.player.currentTime().seconds)
            }
            #expect(editor.player.currentItem === original)
            #expect(abs(original.forwardPlaybackEndTime.seconds - (time >= 4 ? 8 : 4)) < 1e-5)
        }
        #expect(!lostFrame.withLock { $0 })
        try await eventually("wrapping at the restored End") {
            editor.player.currentItem !== original && (1..<4).contains(editor.player.currentTime().seconds)
        }
    }

    @Test(arguments: [-1.0, 1.0])
    func seekBurstsRespectDirectionChangesAndImmediatePlay(direction: Double) async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        defer { editor.pause() }
        editor.togglePlayback()
        try await eventually("a running loop") { editor.player.rate > 0 }
        try await show(editor, 4)
        editor.step(direction)
        let inFlight = try #require(editor.seekID)
        for _ in 1..<20 { editor.step(direction) }
        #expect(editor.currentFrame == 41 + 20 * Int(direction))
        editor.step(-direction)
        #expect(editor.seekID == inFlight)
        try await eventually("the reverse step supersedes the pending target") {
            showing(editor, 4 + 1.9 * direction)
        }
        editor.seek(4)
        editor.seek(4 + 0.5 * direction)
        editor.seek(4 + direction)
        try await eventually("the last scrub target") { showing(editor, 4 + direction) }
        editor.seek(4 + 1.5 * direction)
        let target = 4 + 2.5 * direction
        editor.seek(target)
        try await expectPlaybackStart(editor, at: target)
    }

    @Test(arguments: [true, false])
    func failedSeekRetainsPlayOnceAndIgnoresStaleReplies(retryFinishes: Bool) async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        try await show(editor, 0.5)
        editor.seek(1)
        editor.playing = true
        let target = info.frameTime(1, aim: info.positionAim)
        let first = try #require(editor.seekID)
        editor.completeSeek(id: first, time: target, finished: false, retry: false)
        let second = try #require(editor.seekID)
        #expect(first != second && editor.playing)
        editor.completeSeek(id: first, time: target, finished: true, retry: false)
        #expect(editor.seekID == second)
        if retryFinishes {
            defer { editor.pause() }
            try await eventually("the retried seek starts playback") {
                editor.seekID == nil && editor.player.rate > 0
            }
            #expect(editor.playing && editor.error == nil)
        } else {
            editor.completeSeek(id: second, time: target, finished: false, retry: true)
            #expect(editor.seekID == nil && !editor.playing && editor.error != nil)
        }
    }

    @Test func pendingDropCannotReplaceClipWhileChoosingExportDestination() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await helper.fixture(in: folder)
        let other = try await helper.fixture(in: folder)
        let editor = try await loaded(source)
        let finish = editor.beginDrop()
        editor.export { proposedSource, _ in
            #expect(proposedSource == source)
            finish(other, nil)
            #expect(!editor.loading)
            return nil
        }
        await editor.importTask?.value
        #expect(editor.info?.url == source)
        #expect(editor.canExport && editor.exportTask == nil)
    }

    @Test func droppedFileErrorsAreReportedAndStaleResultsIgnored() {
        let editor = Editor()
        let stale = editor.beginDrop()
        let current = editor.beginDrop()
        stale(URL(fileURLWithPath: "/stale.mov"), nil)
        #expect(editor.importTask == nil)
        current(nil, "Provider failed")
        #expect(editor.error == "Provider failed")
        editor.error = nil
        editor.beginDrop()(nil, nil)
        #expect(editor.error != nil)
    }

    @Test func repeatedPlayPauseKeepsTheDecodedItemAttached() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        editor.setStart(0.3); editor.setEnd(7.5)
        let layer = AVPlayerLayer(player: editor.player)
        try await show(editor, 1)
        editor.togglePlayback()
        defer { editor.pause() }
        try await eventually("video ready") { layer.isReadyForDisplay && editor.player.currentTime().seconds > 1.1 }
        let lostFrame = OSAllocatedUnfairLock(initialState: false)
        let observation = layer.publisher(for: \.isReadyForDisplay).sink { ready in
            if !ready { lostFrame.withLock { $0 = true } }
        }
        let item = try #require(editor.player.currentItem)
        for _ in 0..<10 {
            editor.togglePlayback()
            #expect(!editor.playing && editor.player.currentItem === item)
            editor.togglePlayback()
            #expect(editor.playing && editor.player.currentItem === item)
        }
        let position = editor.playhead
        try await eventually("playback after rapid toggles") { editor.playhead > position }
        editor.pause()
        try await eventually("the paused frame") { showing(editor, editor.playhead) }
        #expect(editor.player.currentItem === item)
        observation.cancel()
        #expect(!lostFrame.withLock { $0 })
        let paused = editor.playhead
        editor.setStart(3)
        editor.togglePlayback()
        #expect(editor.playhead == paused)
        try await eventually("playback before the changed selection") {
            editor.player.currentItem === item && editor.player.rate > 0 && editor.playhead < editor.start
        }
    }

    @Test(arguments: [0.2, 3.2, 3.4]) func playFromOutsideThenLoopOnlyTheSelection(position: Double) async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 60))
        editor.setStart(2.8); editor.setEnd(3.2)
        try await show(editor, position)
        editor.togglePlayback()
        defer { editor.pause() }
        #expect(abs(editor.playhead - position) < VideoInfo.roundingSlack)
        try await eventually("the frame counter advancing outside the selection") {
            editor.playhead > position + 0.05 && (position < 2.8 ? editor.playhead < 2.8 : editor.playhead > 3.2)
        }
        editor.pause()
        let paused = editor.playhead
        #expect(position < 2.8 ? paused < 2.8 : paused > 3.2)
        try await eventually("paused outside") { showing(editor, paused) }
        editor.togglePlayback()
        #expect(editor.playhead == paused)
        let first = try #require(editor.player.currentItem)
        let firstEnd = position < 2.8 ? 3.2 : 6.0
        #expect(abs(first.forwardPlaybackEndTime.seconds - firstEnd) < 1e-5)
        try await eventually("the end of the first pass") {
            editor.player.currentItem !== first && (2.8..<3.2).contains(editor.player.currentTime().seconds)
        }
        let second = try #require(editor.player.currentItem)
        #expect(abs(second.forwardPlaybackEndTime.seconds - 3.2) < 1e-5)
        try await eventually("the selected loop wrapping again") {
            editor.player.currentItem !== second && (2.8..<3.2).contains(editor.player.currentTime().seconds)
        }
        #expect(editor.settings.sourceFrameCount == 4)
    }

    @Test func changingTheSelectionDuringAPausedTailReplacesTheQueuedLoop() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 60))
        editor.setStart(0.5); editor.setEnd(1.5)
        try await show(editor, 0.5)
        let original = try #require(editor.player.currentItem)
        editor.togglePlayback()
        defer { editor.pause() }
        try await eventually("a playing loop replica") {
            editor.player.rate > 0 && editor.player.currentItem != nil && editor.player.currentItem !== original
        }
        try await show(editor, 3)
        let item = try #require(editor.player.currentItem)
        editor.togglePlayback()
        try await eventually("playing past End") { editor.playhead > 3 }
        editor.pause()
        editor.setStart(0.2); editor.setEnd(0.8)
        editor.togglePlayback()
        try await eventually("resuming the tail") { editor.player.rate > 0 && editor.playhead > 3 }
        #expect(editor.player.currentItem === item)
        try await eventually("the replacement selection after the tail") {
            editor.player.currentItem !== item && (0.2..<0.8).contains(editor.player.currentTime().seconds)
        }
        let loopItem = try #require(editor.player.currentItem)
        #expect(abs(loopItem.forwardPlaybackEndTime.seconds - 0.8) < 1e-5)
    }

    @Test func playbackResumesFromInsideTheSelection() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        editor.setStart(0.3); editor.setEnd(7.5)
        try await show(editor, 3.0)
        // This case resumes a settled position. The burst tests exercise Play
        // with a pending seek and use the same first-frame assertion.
        try await eventually("the paused seek to finish") {
            editor.seekID == nil && showing(editor, 3.0)
        }
        defer { editor.pause() }
        try await expectPlaybackStart(editor, at: 3)
    }

    @Test func playbackLoopsExactlyTheSelectedFrames() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        // Frames 4 through 6 of the 10 fps clip, spanning [0.3, 0.6) s.
        editor.setStart(0.3); editor.setEnd(0.6)
        try await show(editor, editor.start)
        editor.togglePlayback()
        // The frames delivered for display, by presentation time, from every item the looper queued. The
        // player's clock may run a moment past End at the wrap; the frame at End must never be shown.
        var output = PlaybackFrames()
        var shown: [Double] = [], clock: [Double] = []
        func wraps() -> Int { zip(clock, clock.dropFirst()).filter { $1 < $0 - 0.1 }.count }
        // Until every selected frame was seen and the loop wrapped twice; slower under a loaded test run.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && (Set(shown.map { Int(($0 * 10).rounded()) }).count < 3 || wraps() < 2) {
            if let time = output.next(in: editor.player) { shown.append(time) }
            clock.append(editor.player.currentTime().seconds)
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        #expect(shown.allSatisfy { $0 >= 0.3 - VideoInfo.roundingSlack && $0 < 0.6 - VideoInfo.roundingSlack }, "\(shown.filter { $0 >= 0.6 - 1e-6 || $0 < 0.3 - 1e-6 })")
        #expect(Set(shown.map { Int(($0 * 10).rounded()) }) == [3, 4, 5], "every selected frame is shown")
        #expect(wraps() >= 2, "the selection should have looped")
        // Reverse uses the same source range. A single play includes the frame at End.
        let queue = editor.player.items()
        editor.loopType = .reverse
        #expect(editor.player.items().contains { queue.contains($0) })
        editor.loopCount = 1
        #expect(editor.playing && abs(editor.selectionEnd - 0.7) < 1e-9)
        try await eventually("the source loop including the End frame") {
            guard let time = output.next(in: editor.player) else { return false }
            return abs(time - 0.6) < VideoInfo.roundingSlack
        }
        editor.togglePlayback()
        // After the loop, the paused item still seeks and steps anywhere in the clip.
        try await eventually("the paused seek (playhead: \(editor.playhead), player: \(editor.player.currentTime().seconds), playing: \(editor.playing))") {
            !editor.playing && showing(editor, editor.playhead)
        }
        try await show(editor, 1.5)
        editor.step(1)
        try await eventually("the step past the selection") { showing(editor, info.nearestFrameStart(1.6)) }
        #expect(editor.currentFrame == 17)
    }
}
