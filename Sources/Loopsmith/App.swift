import SwiftUI
import Combine
import Observation
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import LoopsmithCore

@main
struct LoopsmithApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = Editor()
    var body: some Scene {
        Window("Loopsmith", id: EditorWindow.id) {
            EditorWindow(model: model, appDelegate: appDelegate)
                .frame(minWidth: 990, minHeight: 480)
        }
        .defaultSize(width: 1120, height: 790)
        .commands {
            CommandGroup(after: .toolbar) { VideoZoomCommands(model: model) }
            FilterCommands(model: model)
            CommandGroup(replacing: .appInfo) {
                Button("About Loopsmith") {
                    AppDelegate.applyIdentity()
                    let style = NSMutableParagraphStyle()
                    style.alignment = .center
                    let credits = NSAttributedString(
                        string: """
                        Graphics Interchange Format
                        © CompuServe Incorporated.
                        GIF is a service mark of
                        CompuServe Incorporated.
                        """,
                        attributes: [.paragraphStyle: style, .foregroundColor: NSColor.labelColor,
                                     .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
                    )
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationIcon: NSApp.applicationIconImage as Any,
                        .credits: credits
                    ])
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Video…") {
                    appDelegate.showEditor()
                    model.open()
                }.keyboardShortcut("o").disabled(model.busy)
            }
        }
        // A separate window rather than a sheet: AppKit refuses to quit (⌘Q, Dock, logout) while a
        // window has a sheet attached, and a preview should never block that.
        Window("Export Preview", id: ExportPreviewWindow.id) {
            ExportPreviewWindow(model: model)
        }
        .defaultSize(width: 560, height: 480)
    }
}

private struct EditorWindow: View {
    static let id = "editor"
    @ObservedObject var model: Editor
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView(model: model)
            .onAppear {
                AppDelegate.applyIdentity()
                appDelegate.editor = model
                // Stored so windows can still be opened after this one closed: the preview for a finished
                // export, and this window for an export error, a Dock reopen, or Open Video.
                model.openWindow = { openWindow(id: $0) }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opens (or brings back) the editor through the model's stored scene action.
    @MainActor func showEditor() { editor?.openWindow?(EditorWindow.id) }
    weak var editor: Editor?
    private var terminationPending = false

    /// Cancel a running export first so its temporary file is removed before the app exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let task = editor?.exportTask else { return .terminateNow }
        // A repeated Quit while waiting must not register a second reply.
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        task.cancel()
        Task { @MainActor in
            await task.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Bring the editor back when it is closed or minimized, even if the Export Preview window is
    /// showing; leave a visible editor alone so activation does not dismiss an open menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let editorVisible = sender.windows.contains { $0.identifier?.rawValue.hasPrefix(EditorWindow.id) == true && $0.isVisible }
        if editorVisible { return true }
        showEditor()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyIdentity()
    }
    @MainActor static func applyIdentity() {
        NSApp.setActivationPolicy(.regular)
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        if let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
            NSApp.dockTile.display()
        }
    }
}

/// Only views that read the playhead need to update at playback frequency.
@Observable private final class PlaybackPosition {
    var seconds = 0.0
}

@MainActor
final class Editor: ObservableObject {
    @Published var info: VideoInfo?
    let player = AVQueuePlayer()
    weak var playerView: PlayerView?
    @Published var videoZoom = VideoZoom()
    /// Compositions and item replacements need a bounded queue. Plain playback can use AVPlayerLooper.
    private var looper: AVPlayerLooper?
    private var queuedRange: CMTimeRange?
    private var loopObservation: AnyCancellable?
    private var loopRange: Range<Double>?
    /// Keep the displayed item and its original owner until the queued loop takes over.
    private var firstPass: (item: AVPlayerItem, owner: AVPlayerLooper?, isTail: Bool)?
    private var onFirstPass: Bool { firstPass != nil && player.currentItem === firstPass?.item }
    private var playingTail: Bool { onFirstPass && firstPass?.isTail == true }
    private let playbackFilters = PlaybackFilters()
    private var refreshTask: Task<Void, Never>?
    private var openingSource: CGImage?
    private var openingFrameTask: Task<Void, Never>?
    private var openingRenderTask: Task<Void, Never>?
    @Published private(set) var previewIncludesCrop = false
    @Published var sidebar: SidebarTab = .export
    @Published var layers: [OverlayLayer] = [] { didSet { schedulePreview() } }
    @Published var selectedLayer: UUID?
    @Published var overlayImport: Task<Void, Never>?
    @Published var captionFocus: UUID?
    @Published var filters: [VideoFilter] = [] { didSet { schedulePreview() } }
    @Published private(set) var openingFrame: OpeningFrame?
    private var asset: AVURLAsset?
    /// Reset timeline navigation only when a new clip actually replaces the old one.
    var clipID: ObjectIdentifier? { asset.map(ObjectIdentifier.init) }
    private var timeObserver: Any?
    /// Identifies the single in-flight player seek. New manual targets share it
    /// until completion, and replacing the queue invalidates it.
    private(set) var seekID: UUID?
    private var seeking: Bool { seekID != nil }
    /// Latest manual target in either direction. A paused report of exactly that time is
    /// the player confirming the seek (it can arrive after the completion handler, e.g. right after a
    /// new item loads) and must not replace the requested time.
    private var aimedTime: CMTime?
    private var playbackSessionID = UUID()
    private var itemStatus: AnyCancellable?
    private var itemPlaybackFailure: AnyCancellable?
    @Published private(set) var start = 0.0
    /// End lands on a Frame step tick when edited and stays there when the grid changes.
    @Published private(set) var endMarker = 1.0
    private let position = PlaybackPosition()
    /// The raster frame start for the displayed or pending position.
    var playhead: Double {
        get { position.seconds }
        set {
            position.seconds = newValue
            if sidebar == .overlays { playerView?.canvas.needsDisplay = true }
        }
    }
    /// Linked output sizes follow the crop without interrupting source playback.
    @Published var crop = Crop() {
        didSet {
            guard crop != oldValue else { return }
            let fitted = layout.fitting(croppedSize)
            if fitted != layout { layout = fitted }
            else { geometryChanged() }
        }
    }
    @Published var width = 640 { didSet { if width != oldValue { schedulePreview() } } }
    @Published var height = 360 { didSet { if height != oldValue { schedulePreview() } } }
    /// Export every Nth raster frame: the output rate is the raster rate / N, sampled by time.
    @Published var frameStep = 2
    @Published var loopCount = 0 {
        didSet { if endIsBoundary != isEndBoundary(for: loopType, loopCount: oldValue) { selectionChanged() } }
    }
    @Published var loopType = ExportSettings.defaultLoopType {
        didSet { if endIsBoundary != isEndBoundary(for: oldValue, loopCount: loopCount) { selectionChanged() } }
    }
    @Published var loopDelayMS = 0
    @Published var speedPercent = 100.0
    @Published var colorMode: GIFColorMode = .custom
    @Published var linked = true { didSet { if linked && !oldValue { updateWidth() } } }
    private var outputAnchor = OutputSizeAnchor.width(640)
    @Published var layout = CanvasLayout() {
        didSet {
            guard layout != oldValue else { return }
            geometryChanged()
        }
    }
    @Published var canvasOptions = false
    @Published var canvasMode = false { didSet { if canvasMode != oldValue && editingGeometry { schedulePreview() } } }
    @Published var editingGeometry = false { didSet { if !canvasMode && editingGeometry != oldValue { schedulePreview() } } }
    var editingCanvas: Bool { canvasMode && editingGeometry }
    var cropping: Bool {
        get { !canvasMode && editingGeometry }
        set {
            if newValue { canvasMode = false }
            editingGeometry = newValue
        }
    }
    @Published var confirmingCropReset = false
    @Published var cropAspectPreset: CropAspectPreset = .free
    var keepCropRatio: Bool { cropAspectPreset != .free }
    @Published var cropAspect = 16.0 / 9
    @Published var playing = false
    @Published var loading = false
    @Published var exporting = false
    @Published var progress = 0.0
    @Published var status = "Open a video to get started."
    @Published var exportStatus: String?
    @Published var error: String?
    @Published var exported: URL?
    @Published var exportedFormat: OutputFormat = .gif
    @Published private(set) var exportOutcome: AnimationExportOutcome?
    /// Increments after each successful export, giving the preview a fresh view (even when the same
    /// path is exported again).
    @Published var exportSerial = 0
    /// Opens a window by scene id; set by the editor window. Opens the preview after an export and the
    /// editor for an export error, a Dock reopen, or Open Video (`AppDelegate.showEditor`).
    var openWindow: ((String) -> Void)?
    @Published var format = ExportSettings.defaultFormat
    @Published var colors = ExportSettings.defaultColors
    @Published var apngShades = ExportSettings.defaultAPNGShades
    @Published var optimizePalette = true
    @Published var optimizeGrayscalePalette = false
    @Published var grayscale = false
    @Published var dither = ExportSettings.defaultDither
    @Published var compression = ExportSettings.Compression()
    @Published var webpLossless = false
    @Published var webpQuality = ExportSettings.defaultWebPQuality
    @Published var reduceAPNGColors = false
    var exportTask: Task<Void, Never>?
    private(set) var importTask: Task<Void, Never>?
    private var importID = UUID()
    private var pendingDrop: UUID?
    init() {
        player.isMuted = true
        observePlaybackSession()
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.seeking else { return }
                if self.firstPass != nil && !self.onFirstPass { self.firstPass = nil }
                let time = self.player.currentTime()
                guard time.seconds.isFinite, self.playing || time != self.aimedTime else { return }
                let position = self.playing ? self.shownTime : self.info?.frameStart(at: time.seconds) ?? time.seconds
                if self.playhead != position { self.playhead = position }
                // The paused player never rests in an empty edit before the first frame (a backward step
                // can land there); no frame-rate grid is needed to tell.
                if !self.playing, let info = self.info, time.seconds < info.firstFrameTime - VideoInfo.timeTolerance {
                    self.seek(info.firstFrameTime)
                }
            }
        }
    }
    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }
    private func observePlaybackSession() {
        let session = UUID(); playbackSessionID = session
        let report: (String?) -> Void = { [weak self] detail in
            Task { @MainActor [weak self] in
                guard let self, self.playbackSessionID == session else { return }
                self.playbackFailed(detail)
            }
        }
        itemStatus = player.publisher(for: \.currentItem)
            .map { [weak player] item -> AnyPublisher<String?, Never> in
                guard let item else { return Empty().eraseToAnyPublisher() }
                return item.publisher(for: \.status)
                    .filter { [weak item] status in status == .failed && item != nil && player?.currentItem === item }
                    .map { [weak item] _ in item?.error?.localizedDescription }
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .sink(receiveValue: report)
        itemPlaybackFailure = NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)
            .sink { [weak player] notification in
                guard let item = notification.object as? AVPlayerItem, player?.currentItem === item else { return }
                let detail = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
                report(detail ?? item.error?.localizedDescription)
            }
    }
    private func playbackFailed(_ detail: String?) {
        if playing { playhead = shownTime }
        playing = false; player.pause()
        playerView?.clearHeldFrame()
        discardLoop()
        player.removeAllItems()
        observePlaybackSession()
        error = "The video cannot be played: \(detail ?? "unknown error")"
    }
    func addFilter(_ kind: VideoFilter.Kind) {
        guard info != nil, !busy else { return }
        sidebar = .filters
        filters.append(VideoFilter(kind))
    }

    private func makeItem(_ asset: AVAsset) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        if let composition = playbackFilters.composition { item.videoComposition = composition }
        return item
    }

    // Combine paired width/height edits and limit slider updates to 30 Hz.
    private func schedulePreview() {
        guard refreshTask == nil, renderCanvas != nil || !filters.isEmpty || !layers.isEmpty || playbackFilters.current != nil else { return }
        refreshTask = Task { [weak self] in
            // Installing a composition during a scrub can interrupt the seek.
            // Keep coalescing edits until the player reaches its latest target.
            repeat {
                try? await Task.sleep(for: .milliseconds(33))
            } while self?.seeking == true
            guard let self else { return }
            refreshTask = nil
            guard let asset, let info else { return }
            let next = FilterPreview(editor: self, info: info)
            guard next != playbackFilters.current else { return }
            previewIncludesCrop = next?.editing == false
            if playing, let next, playbackFilters.updateInPlace(next) {
                openingFrame = nil
                updateOpeningFrame()
                return
            }
            if playing {
                // Changing a running item's composition can leave its clock
                // stuck at rate 1. Prepare the replacement before switching.
                let resume = shownTime
                playbackFilters.configure(next, asset: asset, info: info, pausedItem: nil)
                loopSelection(resumingAt: resume, replaceCurrent: true)
                checkReplacementProgress()
            } else {
                // Keep the exact paused picture and rebuild the queue on Play.
                playbackFilters.configure(next, asset: asset, info: info, pausedItem: player.currentItem)
                loopRange = nil
                discardOpeningFrame()
            }
        }
    }

    // A replacement can show its first picture and report rate 1 without
    // advancing. Rebuild once, only if the same session is still stuck.
    private func checkReplacementProgress() {
        guard let item = firstPass?.item else { return }
        let session = playbackSessionID
        Task { [weak self, weak item] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let time = item?.currentTime(), time.isNumeric else { return }
            try? await Task.sleep(for: .seconds(1))
            guard let self, let item, playbackSessionID == session, playing, !seeking,
                  player.currentItem === item, item.status == .readyToPlay,
                  playerView?.playerLayer.isReadyForDisplay == true,
                  item.currentTime() == time else { return }
            loopSelection(resumingAt: shownTime, replaceCurrent: true)
        }
    }

    private func updateOpeningFrame() {
        guard let source = openingSource else { return }
        let preview = playbackFilters.current
        if preview == nil && info?.isHDR != true {
            openingFrame = .image(source)
            return
        }
        // Render at most one still at a time. If the stack changed during
        // rendering, skip intermediate slider values and render the latest.
        guard openingRenderTask == nil else { return }
        let time = start
        openingRenderTask = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { OpeningFrame.make(source, preview: preview, time: time) }.value
            guard let self, !Task.isCancelled else { return }
            openingRenderTask = nil
            if preview == playbackFilters.current {
                openingFrame = image
            } else {
                updateOpeningFrame()
            }
        }
    }

    /// Stops playback on the frame on screen, moving the playhead to that frame's start like every paused
    /// position (the player already shows that frame).
    func pause() {
        if playing { seek(shownTime) }
        else { player.pause() }
    }
    func togglePlayback() {
        guard let info, !busy else { return }
        if playing { pause(); return }
        guard start >= 0, selectionEnd > start, selectionEnd <= info.duration + 0.001 else { return }
        playing = true
        let afterEnd = playhead >= selectionEnd
        if loopRange == start..<selectionEnd, player.currentItem != nil, looper?.status != .failed,
           playingTail == afterEnd {
            if !seeking { player.play() }
        } else {
            loopSelection(resumingAt: playhead)
        }
    }
    /// Only the first pass may start outside the selection. All queued replicas
    /// start at Start and wrap at the exclusive end, without a seek at the seam.
    private func loopSelection(resumingAt time: Double?, replaceCurrent: Bool = false) {
        guard let info, let asset else { return }
        let end = selectionEnd
        let cutStart = info.playbackBoundary(at: start), cutEnd = info.playbackBoundary(at: end)
        // An exact cut can decode the preceding picture on a queued item.
        // Aim just inside the first frame, as on a manual seek.
        let firstTime = info.frameTime(cutStart, before: cutEnd)
        let range = CMTimeRange(start: firstTime, end: info.frameTime(cutEnd, before: cutEnd))
        let pendingSeek = seeking
        player.pause()
        if replaceCurrent { playerView?.holdDisplayedFrame() }
        var seekAfterQueue: CMTime?
        // A disabled looper can detach its current replica on deinit. Keep
        // that owner alive and queue the new loop behind the visible picture.
        let owner = onFirstPass ? firstPass?.owner : looper
        discardLoop()
        if let time {
            let playTail = time >= end
            let resume = info.playbackBoundary(at: time)
            let target = info.frameTime(resume, before: playTail ? info.duration : cutEnd)
            let item = replaceCurrent ? makeItem(asset) : player.currentItem ?? makeItem(asset)
            if replaceCurrent {
                // Seeking the player after swapping compositions can leave its
                // clock frozen at rate 1. Set the new item's start before enqueueing.
                item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            } else if playbackFilters.composition == nil || pendingSeek || item.currentTime() != target {
                // A redundant seek after queuing filtered items can stall the
                // clock on the paused picture even though the rate is 1.
                seekAfterQueue = target
            }
            item.forwardPlaybackEndTime = playTail ? info.time(info.duration) : range.end
            if item !== player.currentItem { player.replaceCurrentItem(with: item) }
            firstPass = (item, replaceCurrent ? nil : owner, playTail)
            let limit = playTail ? info.duration : end
            playhead = info.playbackFrameStart(at: resume, in: info.firstFrameTime..<limit)
        } else {
            // A live trim excluded the displayed picture. Start with a fresh
            // loop replica so the old frame cannot leak into the new range.
            player.removeAllItems()
            playhead = start
        }
        observePlaybackSession()
        // Removing the last filter can replace the visible item just before
        // End. Preloading a full looper then can stall at the first native wrap.
        if playbackFilters.composition == nil && !replaceCurrent {
            startNativeLoop(asset, range: range)
        } else {
            queuedRange = range
            fillPlaybackQueue()
            loopObservation = player.publisher(for: \.currentItem, options: [.new]).sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.fillPlaybackQueue() }
            }
        }
        loopRange = start..<end
        // AVPlayerLayer can hold the previous item's last picture throughout the first
        // frame of its successor. Keep one still for that interval across all wraps.
        let first = info.frameTime(start, before: end, aim: info.positionAim)
        openingFrameTask = Task { [weak self] in
            let generator = VideoInfo.frameGenerator(for: asset)
            if #available(macOS 15, *), info.isHDR {
                generator.dynamicRangePolicy = .matchSource
            }
            let image = try? await generator.image(at: first).image
            guard !Task.isCancelled else { return }
            self?.openingSource = image
            self?.updateOpeningFrame()
        }
        if let seekAfterQueue { seekPlayer(to: seekAfterQueue) }
        else { player.play() }
    }

    // A short AVPlayerLooper selection can preload dozens of compositions.
    // The clock then advances while the player layer holds a stale picture.
    // Prepare one successor, positioned before it enters the queue.
    private func fillPlaybackQueue() {
        guard let range = queuedRange, let asset else { return }
        let count = player.items().count
        let queueDepth = 2
        guard count < queueDepth else { return }
        for _ in count..<queueDepth {
            let item = makeItem(asset)
            item.forwardPlaybackEndTime = range.end
            item.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            player.insert(item, after: nil)
        }
        // A very short selection can drain while the main thread is busy.
        if count == 0, playing, loopObservation != nil { player.play() }
    }

    private func startNativeLoop(_ asset: AVAsset, range: CMTimeRange) {
        let loop = AVPlayerLooper(player: player, templateItem: makeItem(asset), timeRange: range,
                                  existingItemsOrdering: .loopingItemsFollowExistingItems)
        looper = loop
        loopObservation = loop.publisher(for: \.status).sink { [weak self, weak loop] status in
            guard status == .failed else { return }
            Task { @MainActor [weak self, weak loop] in
                guard let self, let loop, self.looper === loop else { return }
                // A failed loop can report after Pause. Recover the paused frame
                // on a plain item instead of surfacing a stale playback error.
                if self.playing {
                    self.playbackFailed(loop.error?.localizedDescription)
                } else {
                    self.stopLooping()
                    self.seek(self.playhead)
                }
            }
        }
    }

    private func discardOpeningFrame() {
        openingFrameTask?.cancel()
        openingFrameTask = nil
        openingRenderTask?.cancel()
        openingRenderTask = nil
        openingSource = nil
        openingFrame = nil
    }

    private func discardLoop() {
        seekID = nil; aimedTime = nil
        discardOpeningFrame()
        loopObservation = nil
        if queuedRange != nil {
            queuedRange = nil
            for item in player.items().dropFirst() { player.remove(item) }
        }
        looper?.disableLooping(); looper = nil
        loopRange = nil
        firstPass = nil
    }
    /// Leaves the loop on a plain item that can seek and step anywhere in the clip.
    private func stopLooping() {
        guard loopObservation != nil else { return }
        discardLoop()
        player.removeAllItems()
        observePlaybackSession()
        if let asset { player.replaceCurrentItem(with: makeItem(asset)) }
    }
    /// A selection changed during playback loops the new one, or stops if it is no longer valid.
    private func selectionChanged() {
        if !layers.isEmpty { schedulePreview() }
        guard playing else { return }
        guard selectionEnd > start else { pause(); return }
        let time = seeking ? playhead : player.currentTime().seconds
        loopSelection(resumingAt: (start..<selectionEnd).contains(time) ? time : nil)
    }
    func seek(_ seconds: Double) {
        guard let info, seconds.isFinite else { return }
        let wasPlaying = playing
        playing = false
        player.pause()
        let target = info.nearestFrameStart(seconds)
        // Keep the decoded item attached when stepping across either marker.
        if loopObservation != nil, player.currentItem != nil, looper?.status != .failed {
            if wasPlaying { observePlaybackSession() }
        } else {
            stopLooping()
        }
        // Update the counter immediately in either direction. The active seek's
        // completion picks up the latest target, skipping intermediate requests.
        let aim = info.frameTime(target, aim: info.positionAim)
        aimedTime = aim
        playhead = target
        guard !seeking else { return }
        if player.currentItem == nil, let asset { player.replaceCurrentItem(with: makeItem(asset)) }
        seekPlayer(to: aim)
    }
    /// Play can arrive while a scrub is still decoding. Only the latest seek
    /// may start playback, whether it reused the loop or prepared a new one.
    private func seekPlayer(to time: CMTime, retry: Bool = false) {
        let id = UUID(); seekID = id
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                self?.completeSeek(id: id, time: time, finished: finished, retry: retry)
            }
        }
    }

    func completeSeek(id: UUID, time: CMTime, finished: Bool, retry: Bool) {
        guard seekID == id else { return }
        seekID = nil
        if let latest = aimedTime, latest != time {
            seekPlayer(to: latest)
            return
        }
        guard playing else { return }
        if finished {
            player.play()
        } else if !retry {
            // A manual seek would clear the pending Play request.
            seekPlayer(to: time, retry: true)
        } else {
            playbackFailed("Could not seek to the selected frame. Try another frame.")
        }
    }
    func step(_ direction: Double) {
        if let event = NSApp?.currentEvent, event.type == .keyDown,
           event.keyCode == 123 || event.keyCode == 124, // Left / Right arrow
           let editor = (event.window?.firstResponder ?? NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder) as? NSTextView {
            editor.interpretKeyEvents([event])
            return
        }
        guard !busy, let info else { return }
        // Step on the raster from the displayed or pending frame, including through held pictures.
        let index = min(info.frameCount - 1, max(0, info.frameIndex(at: shownTime) + (direction < 0 ? -1 : 1)))
        seek(info.rasterTime(index))
    }
    enum SelectionEdge { case start, end }
    func setSelectionEdge(_ edge: SelectionEdge) {
        guard let info else { return }
        let index = info.frameIndex(at: shownTime)
        let frame = info.rasterTime(index)
        if edge == .start {
            setStart(frame)
        } else if endMarker != info.duration || index != info.frameCount - 1 {
            setEnd(frame)
        }
    }
    /// Start moves to the nearest frame start at or before End.
    func setStart(_ seconds: Double) {
        guard let info, seconds.isFinite else { return }
        let position = info.nearestFrameStart(max(info.firstFrameTime, min(seconds, endMarker)))
        guard position != start else { return }
        start = position
        selectionChanged()
    }

    /// Snap to a Frame step tick, or use the exclusive clip boundary when chosen directly.
    func setEnd(_ seconds: Double) {
        guard let info, seconds.isFinite else { return }
        let position: Double
        if seconds >= info.duration {
            position = info.duration
        } else {
            let lastIndex = info.hasRasterEndTick ? info.frameCount : info.frameCount - 1
            let firstIndex = info.frameIndex(at: start)
            let maxSteps = (lastIndex - firstIndex) / frameStep
            let interval = Double(frameStep) * info.frameInterval
            let nearest = ((seconds - start + VideoInfo.roundingSlack) / interval).rounded()
            let steps = Int(min(Double(maxSteps), max(0, nearest)))
            let index = firstIndex + steps * frameStep
            position = index == info.frameCount ? info.duration : info.rasterTime(index)
        }
        guard position != endMarker else { return }
        endMarker = position
        selectionChanged()
    }
    var endIsBoundary: Bool { isEndBoundary(for: loopType, loopCount: loopCount) }
    private func isEndBoundary(for loopType: LoopType, loopCount: Int) -> Bool {
        endMarker == info?.duration || (endMarker > start && loopCount != 1 && loopType != .palindrome)
    }
    /// The exclusive end consumed by the player and exporter.
    var selectionEnd: Double {
        guard let info, !endIsBoundary else { return endMarker }
        return info.frameEnd(at: endMarker)
    }
    /// The displayed playback frame, the pending seek, or the paused player's position.
    private var shownTime: Double {
        if seeking { return playing ? playhead : aimedTime?.seconds ?? playhead }
        let time = player.currentTime().seconds
        let position = time.isFinite ? time : playhead
        if playing, let info, selectionEnd > start {
            let limit = playingTail ? info.duration : selectionEnd
            return info.playbackFrameStart(at: position, in: info.firstFrameTime..<limit)
        }
        return position
    }
    /// 1-based number of the frame on screen, from the file's frame times.
    func frameNumber(at time: Double) -> Int { (info?.frameIndex(at: time) ?? 0) + 1 }
    var currentFrame: Int { frameNumber(at: playhead) }
    /// Source raster positions, independent of export step, speed and loop delay.
    var selectionPosition: (frame: Int, count: Int, seconds: Double, duration: Double)? {
        guard let info else { return nil }
        let first = frameNumber(at: start)
        let offset = currentFrame - first
        let last = endMarker == info.duration ? info.frameCount : frameNumber(at: endMarker) - (endIsBoundary ? 1 : 0)
        return (offset < 0 ? offset : offset + 1, last - first + 1, playhead - start, selectionEnd - start)
    }
    /// Crop in source pixels, exactly as the export will cut it.
    func pixelCrop(_ field: CropPixelField) -> Int {
        guard let info else { return 0 }
        return pixelCrop(field, in: crop.pixelRect(width: info.width, height: info.height))
    }
    private func pixelCrop(_ field: CropPixelField, in rect: CGRect) -> Int {
        switch field {
        case .x: return Int(rect.minX)
        case .y: return Int(rect.minY)
        case .width: return Int(rect.width)
        case .height: return Int(rect.height)
        }
    }
    private func adjustedCrop(_ field: CropPixelField, _ value: Int, info: VideoInfo) -> Crop {
        crop.settingPixels(field, value: value, sourceWidth: info.width, sourceHeight: info.height,
                           lockedAspect: keepCropRatio ? cropAspect : nil)
    }
    /// Test the next pixel using the same rounding as typed edits. With a locked
    /// ratio, fitting the largest rectangle can miss a valid one-pixel increment.
    func canStepCrop(_ field: CropPixelField, by delta: Int) -> Bool {
        guard let info else { return false }
        let next = pixelCrop(field) + delta
        let adjusted = adjustedCrop(field, next, info: info)
        return pixelCrop(field, in: adjusted.pixelRect(width: info.width, height: info.height)) == next
    }
    func setPixelCrop(_ field: CropPixelField, _ value: Int) {
        guard let info else { return }
        cropping = true
        crop = adjustedCrop(field, value, info: info)
    }
    func resetCrop() {
        crop = Crop()
        if keepCropRatio { cropAspect = cropPixelAspect; cropAspectPreset = .original }
    }
    func setCropAspect(_ preset: CropAspectPreset) {
        guard let info else { return }
        cropAspectPreset = preset
        guard preset != .free else { return }
        cropping = true
        if preset == .current {
            // Lock exactly the exported pixels; refitting a fractional crop to its rounded ratio could shift an edge.
            crop = crop.snappedToPixels(width: info.width, height: info.height)
            cropAspect = cropPixelAspect
            return
        }
        let sourceAspect = Double(info.width) / Double(info.height)
        cropAspect = preset == .original ? sourceAspect : preset.ratio ?? cropPixelAspect
        // Fit the exported pixels. An already rounded 16:9 crop (e.g. 102×57)
        // must not lose another pixel each time the preset is applied.
        let rect = crop.pixelRect(width: info.width, height: info.height)
        let fits = cropAspect >= 1 ? (rect.width / cropAspect).rounded() == rect.height
                                   : (rect.height * cropAspect).rounded() == rect.width
        let pixels = crop.snappedToPixels(width: info.width, height: info.height)
        crop = fits ? pixels : pixels.fitting(ratio: cropAspect / sourceAspect)
            .snappedToAspect(cropAspect, width: info.width, height: info.height)
    }
    var busy: Bool { loading || exporting || overlayImport != nil }
    /// Width / height of the current crop in the source pixels the export uses.
    var cropPixelAspect: Double {
        guard let info else { return 16.0 / 9 }
        let rect = crop.pixelRect(width: info.width, height: info.height)
        return rect.width / rect.height
    }
    /// Output frames per second of source time (`frameStep`).
    var outputFrameRate: Double { (info?.frameRate ?? 30) / Double(frameStep) }
    /// Steps down to about 1 fps.
    var maximumFrameStep: Int { max(1, Int((info?.frameRate ?? 30).rounded())) }
    var settings: ExportSettings {
        var settings = ExportSettings(start: start, end: selectionEnd, fps: outputFrameRate, width: width, height: height, crop: crop,
                       format: format, colors: colors, grayscale: grayscale, optimizePalette: optimizePalette, dither: dither,
                       webpLossless: webpLossless, webpQuality: webpQuality,
                       colorMode: colorMode, loopType: loopType, loopCount: loopCount, loopDelayMS: loopDelayMS,
                       speedPercent: speedPercent, reduceAPNGColors: reduceAPNGColors)
        if settings.usesAPNGShades { settings.colors = apngShades }
        settings.canvas = renderCanvas
        settings.filters = filters
        settings.overlays = overlaySnapshots
        settings.compression = compression
        settings.optimizeGrayscalePalette = optimizeGrayscalePalette
        return info.map { settings.forVideo($0) } ?? settings
    }
    var sampleTimes: [Double] { sampleTimes(in: nil) }
    /// Limit work to the visible ticks even when a long selection has millions of samples.
    func sampleTimes(in window: ClosedRange<Double>?) -> [Double] {
        let settings = settings
        guard info != nil, settings.end > settings.start else { return [] }
        var first = 0, limit = settings.requestedSourceFrameCount
        if let window {
            first = max(0, Int(((window.lowerBound - start) * settings.fps).rounded(.down)))
            limit = min(limit, Int(((window.upperBound - start) * settings.fps).rounded(.up)) + 1)
        }
        guard first < limit, limit - first <= 2_000 else { return [] }
        return (first..<limit).compactMap { index in
            let time = settings.start + settings.sourceOffset(index)
            return window?.contains(time) == false ? nil : time
        }
    }
    var selectionFitNote: String? {
        guard let info, settingsAreValid else { return nil }
        let settings = settings
        let count = settings.sourceFrameCount
        let lastSampleIndex = info.frameIndex(at: start) + (count - 1) * frameStep
        let lastSample = lastSampleIndex + 1
        let endIndex = info.frameIndex(at: endMarker)
        func atEnd(_ verb: String) -> String {
            if endIsBoundary { return "\(verb) on frame \(lastSample)" }
            if lastSampleIndex == endIndex { return "\(verb) on End (frame \(lastSample))" }
            return "\(verb) on frame \(lastSample), \(endIndex - lastSampleIndex) before End"
        }
        switch (loopType, loopCount == 1) {
        case (.palindrome, _): return atEnd("Turns around")
        case (.normal, true): return atEnd("Ends")
        case (.reverse, true): return atEnd("Starts")
        case (_, false):
            if count == 1 { return "One-frame loop" }
            let seam = endMarker - (start + settings.sourceOffset(count - 1))
            let stepDuration = 1 / settings.fps
            let clipTolerance = endMarker == info.duration ? VideoInfo.timeTolerance : 0
            if abs(seam - stepDuration) > clipTolerance + VideoInfo.roundingSlack {
                let frames = (seam / info.frameInterval).formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
                let unit = frameStep == 1 ? "frame" : "frames"
                return "Uneven loop seam (\(frames) of \(frameStep) source \(unit))"
            }
            return frameStep == 1 ? "Loops evenly" : "Loops evenly (\(count) steps of \(frameStep) frames)"
        }
    }
    /// Why the current settings cannot be exported, or nil (also nil with no video loaded).
    var settingsProblem: String? {
        guard let info else { return nil }
        return settings.problem(duration: info.duration, firstFrameTime: info.firstFrameTime)
    }
    var settingsAreValid: Bool { info != nil && settingsProblem == nil }
    var canExport: Bool { settingsAreValid && !busy }
    // Finder may resolve a file URL after another Open, drop or Save dialog.
    func beginDrop() -> @MainActor @Sendable (URL?, String?) -> Void {
        let id = UUID()
        pendingDrop = id
        return { [weak self] url, detail in
            guard let self, self.pendingDrop == id else { return }
            self.pendingDrop = nil
            guard let url, url.isFileURL else {
                self.error = detail ?? "Could not read the dropped file. Try Open Video instead."
                return
            }
            self.load(url)
        }
    }

    func open() {
        pendingDrop = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }
    private static func summary(_ info: VideoInfo) -> String {
        "\(info.width) × \(info.height) · \(String(format: "%.2f", info.duration)) seconds"
    }
    func load(_ url: URL) {
        guard !exporting, overlayImport == nil else { return }
        pendingDrop = nil
        pause(); loading = true; status = "Reading video…"
        importTask?.cancel()
        let id = UUID(); importID = id
        importTask = Task { [self] in
            defer {
                if importID == id { loading = false }
            }
            do {
                try Task.checkCancellation()
                let loaded = try await VideoInfo.load(url)
                try Task.checkCancellation()
                guard importID == id else { return }
                playerView?.clearHeldFrame()
                videoZoom = VideoZoom()
                layers = []
                selectedLayer = nil
                captionFocus = nil
                filters = []
                playbackFilters.reset()
                previewIncludesCrop = false
                sidebar = .export
                layout = CanvasLayout(); canvasMode = false; canvasOptions = false
                info = loaded; crop = Crop(); cropping = false
                cropAspect = Double(loaded.width) / Double(loaded.height)
                cropAspectPreset = keepCropRatio ? .original : .free
                let asset = AVURLAsset(url: url); self.asset = asset
                let item = makeItem(asset)
                discardLoop()
                player.removeAllItems()
                observePlaybackSession()
                player.insert(item, after: nil)
                // The selection starts at the first frame; an empty edit before it would export as a held frame.
                start = loaded.firstFrameTime
                frameStep = max(1, Int((loaded.frameRate / 15).rounded())) // about 15 fps
                setEnd(loaded.duration)
                seek(loaded.firstFrameTime) // the new item starts at 0, possibly inside that empty edit
                outputAnchor = .width(min(640, loaded.width))
                (width, height) = outputAnchor.size(aspect: outputAspect)
                exported = nil; exportStatus = nil; exportOutcome = nil
                status = Self.summary(loaded)
            } catch {
                // A superseded import must not report its failure over the newer one.
                guard importID == id else { return }
                if Task.isCancelled || error is CancellationError {
                    status = info.map(Self.summary) ?? "Open a video to get started."
                    return
                }
                // The alert explains the failure; a clip that is still loaded keeps its summary.
                self.error = error.localizedDescription
                status = info.map(Self.summary) ?? "Could not open video."
            }
        }
    }
    /// Width was edited (or the lock turned on); with the lock on, height follows the canvas’s pixel
    /// proportions and both sides scale down together at the limit. Unlinked sides clamp independently.
    func updateWidth() {
        outputAnchor = .width(max(1, width))
        if linked { (width, height) = outputAnchor.size(aspect: outputAspect) }
        else { width = min(ExportSettings.maximumDimension, max(1, width)) }
    }
    /// Height was edited; the counterpart of `updateWidth`.
    func updateHeight() {
        outputAnchor = .height(max(1, height))
        if linked { (width, height) = outputAnchor.size(aspect: outputAspect) }
        else { height = min(ExportSettings.maximumDimension, max(1, height)) }
    }
    /// The crop or canvas changed; linked sizes follow it from the user's last chosen side.
    private func geometryChanged() {
        schedulePreview()
        guard linked else { return }
        let size = outputAnchor.size(aspect: outputAspect)
        if width != size.width { width = size.width }
        if height != size.height { height = size.height }
    }
    func useCanvasSizeForOutput() {
        guard info != nil else { return }
        outputAnchor = .width(canvas.width)
        (width, height) = outputAnchor.size(aspect: outputAspect)
    }
    func export() {
        export { source, format in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format.contentType]
            panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "." + format.fileExtension
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    func export(chooseDestination: (URL, OutputFormat) -> URL?) {
        guard let info, canExport else { return }
        // The modal panel runs a nested event loop. Invalidate pending drops
        // and capture the export before any provider completion can run.
        pendingDrop = nil
        pause()
        let config = settings
        let clip = importID
        guard let url = chooseDestination(info.url, config.format), clip == importID, !busy else { return }
        exporting = true; progress = 0; exported = nil; exportOutcome = nil
        exportStatus = "Encoding \(config.format.rawValue)…"
        exportTask = Task {
            do {
                let outcome = try await AnimationExporter().export(info: info, settings: config, to: url) { value in
                    await MainActor.run {
                        self.progress = value
                        if config.finishesInImageIO && value >= AnimationExporter.finishingProgress && value < 1 {
                            self.exportStatus = "Finishing \(config.format.rawValue)…"
                        }
                    }
                }
                exportOutcome = outcome; exportedFormat = config.format; exported = url
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let saved = outcome == .stillImage ? "Still image saved:" : "Saved"
                exportStatus = "\(saved) \(url.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))"
                exportSerial += 1
                openWindow?(ExportPreviewWindow.id)
            } catch is CancellationError { exportStatus = "Export cancelled." }
            catch {
                openWindow?(EditorWindow.id) // the alert lives on the editor, which may be closed or minimized
                self.error = error.localizedDescription; exportStatus = "Export failed."
            }
            exporting = false; exportTask = nil
        }
    }
}
