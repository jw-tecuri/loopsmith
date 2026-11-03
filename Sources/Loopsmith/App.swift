import SwiftUI
import Combine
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
                .frame(minWidth: 1080, minHeight: 620)
        }
        .defaultSize(width: 1120, height: 790)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Loopsmith") {
                    AppDelegate.applyIdentity()
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: NSApp.applicationIconImage as Any])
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
    static func applyIdentity() {
        NSApp.setActivationPolicy(.regular)
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        if let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
            NSApp.dockTile.display()
        }
    }
}

@MainActor
final class Editor: ObservableObject {
    @Published var info: VideoInfo? { didSet { shownFrameStart = nil } }
    let player = AVPlayer()
    private var timeObserver: Any?
    private var boundaryObserver: Any?
    private var seekID = UUID()
    /// True while a seek started by `seek(_:)` is pending; the playhead keeps the requested time
    /// rather than the player's reports on the way there.
    private var seeking = false
    /// The time the last `seek(_:)` asked the player for. While paused, a report of exactly that time is
    /// the player confirming the seek (it can arrive after the completion handler, e.g. right after a
    /// new item loads) and must not replace the requested time.
    private var aimedTime: CMTime?
    private var loopingBack = false
    private var endNotification: NSObjectProtocol?
    private var itemStatus: AnyCancellable?
    @Published var start = 0.0 { didSet { updatePlaybackBoundary() } }
    @Published var end = 1.0 { didSet { updatePlaybackBoundary() } }
    @Published var playhead = 0.0 { didSet { if playhead != oldValue { refreshShownFrame() } } }
    /// The actual start of the frame on screen while paused (`refreshShownFrame`); nil during playback.
    @Published private(set) var shownFrameStart: Double?
    private(set) var shownFrameLookup: Task<Void, Never>?
    /// The model keeps its own invariants, whichever code changes a value: linked output sizes follow the
    /// crop, turning the output lock on re-links the height, and editing the crop pauses playback.
    @Published var crop = Crop() { didSet { if crop != oldValue { cropChanged() } } }
    @Published var width = 640
    @Published var height = 360
    @Published var fps = 15
    @Published var loopCount = 0
    @Published var loopType: LoopType = .normal
    @Published var loopDelayMS = 0
    @Published var automaticTiming = true
    @Published var manualFrameCount = 15
    @Published var manualFrameDelayMS = 67
    @Published var speedPercent = 100
    @Published var colorMode: GIFColorMode = .custom
    @Published var linked = true { didSet { if linked && !oldValue { updateWidth() } } }
    private var outputAnchor = OutputSizeAnchor.width(640)
    @Published var confirmingCropReset = false
    @Published var cropping = false { didSet { if cropping != oldValue { pause() } } }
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
    /// Increments after each successful export, giving the preview a fresh view (even when the same
    /// path is exported again).
    @Published var exportSerial = 0
    /// Opens a window by scene id; set by the editor window. Opens the preview after an export and the
    /// editor for an export error, a Dock reopen, or Open Video (`AppDelegate.showEditor`).
    var openWindow: ((String) -> Void)?
    @Published var format: OutputFormat = .gif
    @Published var colors = 256
    @Published var optimizePalette = true
    @Published var dither: DitherMethod = .ordered
    @Published var webpLossless = false
    @Published var webpQuality = 80.0
    @Published var reduceAPNGColors = false
    var exportTask: Task<Void, Never>?
    private(set) var selectionLookups: [SelectionEdge: Task<Void, Never>] = [:]
    @Published private(set) var pendingLookups: Set<SelectionEdge> = []
    private(set) var importTask: Task<Void, Never>?
    private var importID = UUID()
    init() {
        player.isMuted = true
        // Selection looping has three triggers: this periodic check, a boundary observer at the
        // selection end, and the end-of-item notification. Any one of them restarts playback.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1.0 / 30, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.loopingBack, !self.seeking, time.seconds.isFinite,
                      self.playing || time != self.aimedTime else { return }
                self.playhead = time.seconds
                // The paused player never rests in an empty edit before the first frame (a backward step
                // can land there); no frame-rate grid is needed to tell.
                if !self.playing, let info = self.info, time.seconds < info.firstFrameTime - VideoInfo.timeTolerance {
                    self.seek(info.firstFrameTime)
                }
                if self.playing && time.seconds >= self.end - 0.005 { self.restartSelection() }
            }
        }
    }
    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
        if let endNotification { NotificationCenter.default.removeObserver(endNotification) }
    }
    func pause() { playing = false; player.pause(); refreshShownFrame() }
    func togglePlayback() {
        guard let info, !busy else { return }
        if playing { pause(); return }
        guard start >= 0, end > start, end <= info.duration + 0.001 else { return }
        playing = true; refreshShownFrame()
        if playhead < start || playhead >= end - 0.02 { restartSelection() }
        else { player.play() }
    }
    private func restartSelection() {
        guard !loopingBack, let info else { return }
        loopingBack = true
        let target = min(max(0, start), info.duration)
        player.seek(to: info.frameTime(target), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.loopingBack = false
                if finished && self.playing { self.player.play() }
            }
        }
    }
    private func updatePlaybackBoundary() {
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver); self.boundaryObserver = nil }
        guard let info, end.isFinite, end > start, end > 0 else { pause(); return }
        boundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: info.time(end))], queue: .main) { [weak self] in
            Task { @MainActor [weak self] in if self?.playing == true { self?.restartSelection() } }
        }
    }
    func seek(_ seconds: Double) {
        guard let info, seconds.isFinite else { return }
        pause()
        let target = min(info.duration, max(info.firstFrameTime, seconds))
        let id = UUID(); seekID = id; seeking = true
        let aim = info.frameTime(target); aimedTime = aim
        playhead = target
        refreshShownFrame() // the frame this seek shows; the file lookup need not wait for the player
        player.seek(to: aim, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekID == id else { return }
                self.seeking = false
                if finished { self.playhead = target }
            }
        }
    }
    func step(_ direction: Double) {
        if let event = NSApp.currentEvent, event.type == .keyDown,
           event.keyCode == 123 || event.keyCode == 124, // Left / Right arrow
           let editor = (event.window?.firstResponder ?? NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder) as? NSTextView {
            editor.interpretKeyEvents([event])
            return
        }
        guard !busy, let item = player.currentItem else { return }
        pause()
        seekID = UUID(); seeking = false; aimedTime = nil // a step supersedes a pending seek; the observer tracks it
        item.step(byCount: direction < 0 ? -1 : 1)
    }
    private var sourceFPS: Double { info?.frameRate ?? 30 }
    enum SelectionEdge { case start, end }
    /// Set Start / Set End: looks up the frame shown, then stores its start (`VideoInfo.selectionTime`).
    /// Each edge has its own lookup: a newer press, typed time or marker drag for that edge replaces it,
    /// loading a video cancels both, and Export waits for both (`canExport`).
    func setSelectionEdge(_ edge: SelectionEdge) {
        guard let info else { return }
        cancelSelectionLookup(edge)
        let shown = shownTime
        pendingLookups.insert(edge)
        selectionLookups[edge] = Task { [self] in
            let value = await info.selectionTime(showing: shown, forEnd: edge == .end)
            guard !Task.isCancelled else { return }
            if edge == .start { start = value } else { end = value }
            selectionLookups[edge] = nil; pendingLookups.remove(edge)
        }
    }
    /// The time of the frame on screen: the time a pending seek asked the player for, otherwise the
    /// player's own time; a seek to the clip end stays the clip end (End then includes the last frame).
    private var shownTime: Double {
        guard let info, playhead < info.duration else { return playhead }
        if seeking, let aimedTime { return aimedTime.seconds }
        let time = player.currentTime().seconds
        return time.isFinite ? time : playhead
    }
    /// Cancels the pending lookup for `edge`, or for both edges.
    func cancelSelectionLookup(_ edge: SelectionEdge? = nil) {
        for edge in edge.map({ [$0] }) ?? [.start, .end] {
            selectionLookups[edge]?.cancel(); selectionLookups[edge] = nil; pendingLookups.remove(edge)
        }
    }
    /// Frames are counted from the first frame, which can start after 0 (an empty edit before the video).
    var videoFrameCount: Int { info?.frameCount ?? 1 }
    /// 1-based number of the frame on screen. While paused it is the looked-up frame's own number, so it
    /// always names the frame shown; during playback (and before the first lookup) it is estimated from
    /// the playhead. For variable-rate footage both are estimates from the nominal rate.
    var currentFrame: Int {
        guard let info else { return 1 }
        if let shownFrameStart { return info.frameIndex(ofFrameStartingAt: shownFrameStart) + 1 }
        return info.frameIndex(at: playhead) + 1
    }
    /// Looks up the start of the frame on screen while paused, for `currentFrame`. Until a newer lookup
    /// returns, the previous frame's number stays rather than an estimate that could name a neighbor.
    private func refreshShownFrame() {
        shownFrameLookup?.cancel(); shownFrameLookup = nil
        guard let info, !playing else { shownFrameStart = nil; return }
        let shown = shownTime
        shownFrameLookup = Task { [self] in
            let frameStart = await info.frameStart(showing: shown)
            guard !Task.isCancelled else { return }
            shownFrameStart = frameStart
        }
    }
    var normalizedCropRatio: Double? {
        guard keepCropRatio, let info else { return nil }
        return cropAspect * Double(info.height) / Double(info.width)
    }
    /// Crop in source pixels, exactly as the export will cut it.
    func pixelCrop(_ field: CropPixelField) -> Int {
        guard let info else { return 0 }
        let rect = crop.pixelRect(width: info.width, height: info.height)
        switch field {
        case .x: return Int(rect.minX)
        case .y: return Int(rect.minY)
        case .width: return Int(rect.width)
        case .height: return Int(rect.height)
        }
    }
    func setPixelCrop(_ field: CropPixelField, _ value: Int) {
        guard let info else { return }
        pause(); cropping = true
        crop = crop.settingPixels(field, value: value, sourceWidth: info.width, sourceHeight: info.height,
                                  lockedAspect: keepCropRatio ? cropAspect : nil)
    }
    func resetCrop() {
        crop = Crop()
        if keepCropRatio { cropAspect = cropPixelAspect; cropAspectPreset = .original }
    }
    func setCropAspect(_ preset: CropAspectPreset) {
        guard let info else { return }
        cropAspectPreset = preset
        guard preset != .free else { return }
        pause(); cropping = true
        if preset == .current {
            // Lock exactly the exported pixels; refitting a fractional crop to its rounded ratio could shift an edge.
            crop = crop.snappedToPixels(width: info.width, height: info.height)
            cropAspect = cropPixelAspect
            return
        }
        let sourceAspect = Double(info.width) / Double(info.height)
        cropAspect = preset == .original ? sourceAspect : preset.ratio ?? cropPixelAspect
        crop = crop.fitting(ratio: cropAspect / sourceAspect)
    }
    var busy: Bool { loading || exporting }
    /// Width / height of the current crop in the source pixels the export uses.
    var cropPixelAspect: Double {
        guard let info else { return 16.0 / 9 }
        let rect = crop.pixelRect(width: info.width, height: info.height)
        return rect.width / rect.height
    }
    var settings: ExportSettings {
        ExportSettings(start: start, end: end, fps: fps, width: width, height: height, crop: crop,
                       format: format, colors: colors, optimizePalette: optimizePalette, dither: dither,
                       webpLossless: webpLossless, webpQuality: webpQuality,
                       colorMode: colorMode, loopType: loopType, loopCount: loopCount, loopDelayMS: loopDelayMS,
                       manualFrameCount: automaticTiming ? nil : manualFrameCount,
                       manualFrameDelayMS: automaticTiming ? nil : manualFrameDelayMS, speedPercent: speedPercent,
                       reduceAPNGColors: reduceAPNGColors)
    }
    /// Per-frame delay implied by FPS when count and delay are calculated.
    var automaticFrameDelayMS: Int { max(1, Int((1000.0 / Double(max(1, fps))).rounded())) }
    func setAutomaticTiming(_ enabled: Bool) {
        if !enabled && automaticTiming {
            manualFrameCount = min(ExportSettings.maximumFrameCount, settings.sourceFrameCount)
            manualFrameDelayMS = automaticFrameDelayMS
        }
        automaticTiming = enabled
    }
    /// Why the current settings cannot be exported, or nil (also nil with no video loaded).
    var settingsProblem: String? {
        guard let info else { return nil }
        return settings.problem(duration: info.duration, firstFrameTime: info.firstFrameTime)
    }
    var settingsAreValid: Bool { info != nil && settingsProblem == nil }
    var canExport: Bool { settingsAreValid && !busy && pendingLookups.isEmpty }
    func open() {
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
        guard !exporting else { return }
        pause(); cancelSelectionLookup(); loading = true; status = "Reading video…"
        importTask?.cancel()
        let id = UUID(); importID = id
        importTask = Task { [self] in
            do {
                let loaded = try await VideoInfo.load(url)
                try Task.checkCancellation()
                guard importID == id else { return }
                info = loaded; crop = Crop(); cropping = false
                cropAspect = Double(loaded.width) / Double(loaded.height)
                cropAspectPreset = keepCropRatio ? .original : .free
                let item = AVPlayerItem(url: url)
                // Import decoded a frame, but playback can still fail (for example a damaged later part).
                itemStatus = item.publisher(for: \.status).sink { [weak self] status in
                    guard status == .failed else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.player.currentItem === item else { return }
                        self.error = "The video cannot be played: \(item.error?.localizedDescription ?? "unknown error")"
                    }
                }
                player.replaceCurrentItem(with: item)
                if let endNotification { NotificationCenter.default.removeObserver(endNotification) }
                endNotification = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in if self?.playing == true { self?.restartSelection() } }
                }
                // The selection starts at the first frame; an empty edit before it would export as a held frame.
                start = loaded.firstFrameTime; end = loaded.duration
                seek(loaded.firstFrameTime) // the new item starts at 0, possibly inside that empty edit
                outputAnchor = .width(min(640, loaded.width))
                (width, height) = outputAnchor.size(aspect: cropPixelAspect)
                fps = min(15, max(1, Int(sourceFPS.rounded())))
                exported = nil; exportStatus = nil
                status = Self.summary(loaded)
            } catch is CancellationError { return }
            catch {
                // A superseded import must not report its failure over the newer one.
                guard importID == id else { return }
                // The alert explains the failure; a clip that is still loaded keeps its summary.
                self.error = error.localizedDescription
                status = info.map(Self.summary) ?? "Could not open video."
            }
            if importID == id { loading = false }
        }
    }
    /// Width was edited (or the lock turned on); with the lock on, height follows the crop's pixel
    /// proportions and both sides scale down together at the limit. Unlinked sides clamp independently.
    func updateWidth() {
        outputAnchor = .width(max(1, width))
        if linked { (width, height) = outputAnchor.size(aspect: cropPixelAspect) }
        else { width = min(ExportSettings.maximumDimension, max(1, width)) }
    }
    /// Height was edited; the counterpart of `updateWidth`.
    func updateHeight() {
        outputAnchor = .height(max(1, height))
        if linked { (width, height) = outputAnchor.size(aspect: cropPixelAspect) }
        else { height = min(ExportSettings.maximumDimension, max(1, height)) }
    }
    /// The crop changed; linked sizes follow it from the user's last chosen side.
    private func cropChanged() {
        if linked { (width, height) = outputAnchor.size(aspect: cropPixelAspect) }
    }
    func useCropSizeForOutput() {
        guard info != nil else { return }
        outputAnchor = .width(pixelCrop(.width))
        (width, height) = outputAnchor.size(aspect: cropPixelAspect)
    }
    func export() {
        guard let info, canExport else { return }
        pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = info.url.deletingPathExtension().lastPathComponent + "." + format.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let config = settings
        exporting = true; progress = 0; exported = nil; exportStatus = "Encoding \(config.format.rawValue)…"
        exportTask = Task {
            do {
                try await AnimationExporter().export(info: info, settings: config, to: url) { value in
                    await MainActor.run {
                        self.progress = value
                        // ImageIO formats encode everything at the end; say so instead of sitting at 80%.
                        if config.finishesInImageIO && value >= AnimationExporter.finishingProgress && value < 1 {
                            self.exportStatus = "Finishing \(config.format.rawValue)…"
                        }
                    }
                }
                exported = url; exportedFormat = config.format
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                exportStatus = "Saved \(url.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))"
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
