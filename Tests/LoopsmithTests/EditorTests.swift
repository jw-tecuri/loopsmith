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

    @Test func setStartAndSetEndUseTheFrameShownAndBlockExportWhilePending() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let info = try #require(editor.info)
        func show(_ seconds: Double) async throws {
            editor.seek(seconds)
            try await eventually("the seek to \(seconds) s") { editor.player.currentTime() == info.frameTime(seconds) }
        }
        try await eventually("the player item") { editor.player.currentItem?.status == .readyToPlay }
        // Inside frame 3 (0.3–0.4 s), Start is that frame's start; Export waits for the lookup.
        try await show(0.35)
        editor.setSelectionEdge(.start)
        #expect(editor.pendingLookups == [.start] && !editor.canExport)
        await editor.selectionLookups[.start]?.value
        #expect(abs(editor.start - 0.3) < 1e-9 && editor.pendingLookups.isEmpty && editor.canExport)
        // End excludes the frame shown; at the clip end it includes the last frame.
        try await show(1.05)
        editor.setSelectionEdge(.end)
        await editor.selectionLookups[.end]?.value
        #expect(abs(editor.end - 1.0) < 1e-9)
        try await show(info.duration)
        editor.setSelectionEdge(.end)
        await editor.selectionLookups[.end]?.value
        #expect(editor.end == info.duration)
        // A newer press for the same edge replaces a pending one; the other edge's lookup is unaffected.
        try await show(0.55)
        editor.setSelectionEdge(.start)
        editor.setSelectionEdge(.start)
        #expect(editor.pendingLookups == [.start])
        await editor.selectionLookups[.start]?.value
        #expect(abs(editor.start - 0.5) < 1e-9 && editor.end == info.duration)
    }
}
