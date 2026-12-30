import AppKit
import SwiftUI
import AVFoundation
import LoopsmithCore

struct PlayerSurface: NSViewRepresentable {
    @ObservedObject var editor: Editor
    let zoom: VideoZoom
    let openingFrame: OpeningFrame?
    let sourceSize: CGSize
    @Binding var crop: Crop
    let editing: Bool
    let previewIncludesCrop: Bool
    let outputRatio: Double
    let lockedCropAspect: Double?
    func makeNSView(context: Context) -> PlayerView { PlayerView() }
    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.playerLayer.player = nil
        view.clearHeldFrame()
        view.setOpeningFrame(nil)
    }
    func updateNSView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== editor.player {
            view.playerLayer.player = editor.player
            editor.playerView = view
        }
        view.zoom = zoom
        view.onZoom = { editor.videoZoom = $0 }
        view.setOpeningFrame(openingFrame)
        view.showCanvasEdge = !editor.editingGeometry && editor.renderCanvas != nil
        view.overlay.canvasEditor = editor.editingCanvas ? editor : nil
        let geometryChanged = view.editingCanvas != editor.editingCanvas ||
            view.editing != editing || view.crop != crop || view.sourceSize != sourceSize
        let enabled = context.environment.isEnabled
        let cursorChanged = geometryChanged || view.overlay.enabled != enabled
        if geometryChanged || view.previewIncludesCrop != previewIncludesCrop || view.outputRatio != outputRatio { view.needsLayout = true }
        view.previewIncludesCrop = previewIncludesCrop
        view.sourceSize = sourceSize
        view.crop = crop
        view.editing = editing
        view.editingCanvas = editor.editingCanvas
        view.outputRatio = outputRatio
        view.canvas.configure(editor, active: enabled && !editing && !editor.editingCanvas && editor.sidebar == .overlays && !editor.layers.isEmpty)
        view.overlay.crop = crop
        view.overlay.sourceSize = sourceSize
        view.overlay.onChange = { crop = $0 }
        view.overlay.enabled = enabled
        view.overlay.lockedAspect = lockedCropAspect
        if geometryChanged || editor.editingCanvas { view.overlay.needsDisplay = true }
        if cursorChanged || editor.editingCanvas { view.window?.invalidateCursorRects(for: view.overlay) }
    }
}

private extension AVSampleBufferVideoRenderer {
    var needsReset: Bool { status == .failed || requiresFlushToResumeDecoding }
}

final class PlayerView: NSView {
    let playerLayer = AVPlayerLayer()
    private let openingLayer = CALayer()
    private var hdrLayer: AVSampleBufferDisplayLayer?
    // A renderer can release the enqueued buffer when it fails. Keep the
    // current sample available for one retry until the still changes.
    private(set) var displayedSample: CMSampleBuffer?
    private var retriedSample = false
    private var displayLink: CADisplayLink?
    private var heldFrame: (layer: AVSampleBufferDisplayLayer, relativeFrame: CGRect)?
    private var releaseTask: Task<Void, Never>?
    private var readyCount = 0

    // AVPlayerLayer can go transparent while swapping compositions. Keep the
    // last picture underneath so it never obscures a ready replacement.
    func holdDisplayedFrame() {
        holdFrame(playerLayer.displayedPixelBuffer().flatMap(OpeningFrame.immediateSample))
    }

    func holdFrame(_ sample: CMSampleBuffer?) {
        // A second swap can arrive while the player is still transparent.
        // Reuse the existing picture and deadline, but restart readiness.
        readyCount = 0
        guard let sample, !viewport.bounds.isEmpty else { return }
        clearHeldFrame()
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = playerLayer.frame
        layer.videoGravity = .resize
        viewport.layer?.insertSublayer(layer, below: playerLayer)
        layer.sampleBufferRenderer.enqueue(sample)
        // The outgoing picture may already include its crop, even when the
        // incoming picture needs the player layer to crop it (or vice versa).
        heldFrame = (layer, placement)
        releaseTask = Task { [weak self] in
            // Readiness can initially describe the old item and can precede
            // presentation by several refreshes. Require three consecutive
            // ready samples, with a three-second limit for a failed player.
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.readyCount = self.playerLayer.isReadyForDisplay ? self.readyCount + 1 : 0
                if self.readyCount == 3 { break }
            }
            self?.clearHeldFrame()
        }
    }

    func clearHeldFrame() {
        releaseTask?.cancel()
        releaseTask = nil
        heldFrame?.layer.removeFromSuperlayer()
        heldFrame = nil
    }

    func setOpeningFrame(_ frame: OpeningFrame?) {
        if case .video(let sample) = frame {
            guard displayedSample !== sample else { return }
            openingLayer.contents = nil
            let layer = hdrLayer ?? AVSampleBufferDisplayLayer()
            if hdrLayer == nil {
                layer.videoGravity = .resize
                layer.frame = openingLayer.bounds
                layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                openingLayer.addSublayer(layer)
                hdrLayer = layer
            }
            let renderer = layer.sampleBufferRenderer
            if renderer.needsReset { renderer.flush() }
            renderer.enqueue(sample)
            displayedSample = sample
            retriedSample = false
        } else {
            hdrLayer?.removeFromSuperlayer()
            hdrLayer = nil
            displayedSample = nil
            if case .image(let image) = frame { openingLayer.contents = image }
            else { openingLayer.contents = nil }
        }
        if frame == nil {
            openingLayer.isHidden = true
            displayLink?.invalidate()
            displayLink = nil
        } else if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(updateOpeningFrame))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func updateOpeningFrame() {
        guard let player = playerLayer.player, let displayLink else { return }
        // The layer transaction takes effect on an upcoming refresh. Project the clock
        // through the queue transition so the still clears before the second picture.
        let lead = displayLink.targetTimestamp - CACurrentMediaTime() + displayLink.duration
        // The first pass may run to the end of the video instead of the trim boundary.
        let loopEnd = player.currentItem?.forwardPlaybackEndTime.seconds ?? .infinity
        let time = player.currentTime().seconds
        let atWrap = player.rate > 0 && time + lead >= loopEnd
        if atWrap, let renderer = hdrLayer?.sampleBufferRenderer, renderer.needsReset,
           let sample = displayedSample {
            // Recover at most once per still. Leave the live picture visible
            // if the renderer cannot display it even after a reset.
            openingLayer.isHidden = true
            if !retriedSample {
                retriedSample = true
                renderer.flush()
                renderer.enqueue(sample)
            }
            return
        }
        openingLayer.isHidden = !atWrap
    }

    // Center in normalized image coordinates, independent of window size.
    private var center = CGPoint(x: 0.5, y: 0.5)
    private var placement = CGRect(x: 0, y: 0, width: 1, height: 1)
    var zoom = VideoZoom() {
        didSet {
            guard zoom != oldValue else { return }
            overlay.cancelDrag()
            if !zoom.canZoomOut { center = CGPoint(x: 0.5, y: 0.5) }
            needsLayout = true
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { overlay.cancelDrag() }
        super.setFrameSize(newSize)
    }

    var onZoom: (VideoZoom) -> Void = { _ in }

    // The View menu can retain stale enabled states until it opens.
    // Handle the same shortcuts in the editor window, including unshifted =.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard flags == .command || flags == [.command, .shift] else {
            return super.performKeyEquivalent(with: event)
        }
        var next = zoom
        switch event.charactersIgnoringModifiers {
        case "+", "=": next.zoomIn()
        case "-": next.zoomOut()
        case "0": next = VideoZoom()
        default: return super.performKeyEquivalent(with: event)
        }
        if next != zoom {
            // Key repeats may arrive before SwiftUI delivers the model update.
            zoom = next
            onZoom(next)
        }
        return true
    }

    private func pan(by delta: CGPoint) {
        guard zoom.canZoomOut, let image = overlay.imageRect, !image.isEmpty else { return }
        center.x -= delta.x / image.width
        center.y -= delta.y / image.height
        needsLayout = true
    }

    var showCanvasEdge = false {
        didSet { if showCanvasEdge != oldValue { needsDisplay = true } }
    }
    let viewport = NSView()
    let overlay = CropOverlay()
    let canvas = OverlayCanvas()
    var sourceSize = CGSize(width: 16, height: 9)
    var crop = Crop()
    var editing = false
    var editingCanvas = false
    var previewIncludesCrop = false
    var outputRatio = 16.0 / 9
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        viewport.layer?.addSublayer(playerLayer)
        openingLayer.isHidden = true
        openingLayer.actions = ["contents": NSNull(), "hidden": NSNull()]
        viewport.layer?.addSublayer(openingLayer)
        playerLayer.videoGravity = .resize
        addSubview(viewport)
        addSubview(overlay)
        addSubview(canvas)
        canvas.clipsToBounds = true
        overlay.clipsToBounds = true
        overlay.onPan = { [weak self] delta in self?.pan(by: delta) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        guard showCanvasEdge, !viewport.frame.isEmpty else {
            NSColor.black.setFill()
            bounds.fill()
            return
        }
        NSColor(white: 0.13, alpha: 1).setFill()
        bounds.fill()
        NSColor.black.setFill()
        viewport.frame.fill()
        // Keep the entire stroke in the unused space. Clipping to bounds
        // also hides edges that have scrolled out of view when zoomed.
        NSColor(white: 0.42, alpha: 1).setStroke()
        let edge = NSBezierPath(rect: viewport.frame.insetBy(dx: -0.5, dy: -0.5))
        edge.lineWidth = 1
        edge.stroke()
    }

    override func layout() {
        super.layout()
        let aspect = editing || outputRatio <= 0 ? sourceSize.width / sourceSize.height : outputRatio
        let inset: CGFloat = editingCanvas && !zoom.canZoomOut ? 22 : 0
        let w = max(0, min(bounds.width - inset * 2, (bounds.height - inset * 2) * aspect)) * zoom.scale
        let h = w / aspect
        let width = min(w, bounds.width), height = min(h, bounds.height)
        let rect = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                          width: width, height: height)
        if showCanvasEdge && viewport.frame != rect { needsDisplay = true }
        guard !rect.isEmpty else {
            viewport.frame = .zero
            overlay.frame = .zero
            canvas.frame = .zero
            return
        }
        let dx = width / (2 * w), dy = height / (2 * h)
        center.x = min(1 - dx, max(dx, center.x))
        center.y = min(1 - dy, max(dy, center.y))
        // Keep AppKit views bounded by the window, even at 16×.
        let image = CGRect(x: width / 2 - center.x * w, y: height / 2 - center.y * h, width: w, height: h)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        viewport.frame = rect
        overlay.frame = rect.insetBy(dx: -inset, dy: -inset)
        canvas.frame = rect
        canvas.image = image
        overlay.imageRect = image.offsetBy(dx: inset, dy: inset)
        overlay.editing = editing || editingCanvas
        overlay.canPan = zoom.canZoomOut
        overlay.isHidden = !editing && !editingCanvas && !zoom.canZoomOut

        // Layer coordinates are bottom-up. Placement describes the full source
        // relative to the exported image, before applying preview zoom and pan.
        if editing || previewIncludesCrop {
            placement = CGRect(x: 0, y: 0, width: 1, height: 1)
        } else {
            let shown = crop.snappedToPixels(width: Int(sourceSize.width), height: Int(sourceSize.height))
            placement = CGRect(x: -shown.x / shown.width, y: -(1 - shown.y - shown.height) / shown.height,
                               width: 1 / shown.width, height: 1 / shown.height)
        }
        let transform = CGAffineTransform(a: w, b: 0, c: 0, d: h, tx: image.minX, ty: height - image.maxY)
        playerLayer.frame = placement.applying(transform)
        openingLayer.frame = playerLayer.frame
        if let heldFrame {
            heldFrame.layer.frame = heldFrame.relativeFrame.applying(transform)
        }
        CATransaction.commit()
    }
}

final class CropOverlay: NSView {
    var enabled = true {
        didSet { if !enabled { drag = nil } }
    }
    var imageRect: CGRect? {
        didSet {
            guard imageRect != oldValue else { return }
            // Canvas handles resize the fitted image during a drag. Only an
            // external zoom or window resize should cancel that interaction.
            if imageRect?.size != oldValue?.size, canvasEditor == nil { drag = nil }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    private var image: CGRect { imageRect ?? bounds }
    var editing = true {
        didSet {
            guard editing != oldValue else { return }
            drag = nil
            setAccessibilityElement(editing)
            needsDisplay = true
        }
    }
    var canPan = false
    var onPan: (CGPoint) -> Void = { _ in }
    var lockedAspect: Double?
    var crop = Crop()
    /// Source pixels, so a move keeps the exported pixel size (`Crop.moved`).
    var sourceSize = CGSize(width: 16, height: 9)
    var onChange: (Crop) -> Void = { _ in }
    private var original = Crop()
    private var origin = CGPoint.zero
    weak var canvasEditor: Editor? {
        didSet {
            guard oldValue !== canvasEditor else { return }
            drag = nil
            setAccessibilityLabel(canvasEditor == nil ? Self.cropHelp : "Drag an outer handle to resize the canvas or drag the video to reposition it.")
        }
    }
    private enum Drag {
        case move, resize(CropHandle), pan
        case canvas(CanvasLayout, CropHandle?, CGSize, CGPoint)
    }
    private var drag: Drag?
    func cancelDrag() { drag = nil }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Self.cropHelp)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private static let cropHelp = "Drag a handle to resize the crop or drag inside to move it. When zoomed, drag outside or Command-drag anywhere to pan."

    // Match Crop.moved: a fractional inset can still select every source pixel.
    private var canMoveCrop: Bool {
        if let canvasEditor { return canvasEditor.renderCanvas != nil }
        return crop.pixelRect(width: Int(sourceSize.width), height: Int(sourceSize.height)).size != sourceSize
    }
    private var selection: CGRect {
        if let editor = canvasEditor {
            let output = CGSize(width: editor.width, height: editor.height)
            let rect = editor.canvas.videoRect(cropSize: editor.croppedSize, output: output)
            return rect.applying(.init(a: image.width / output.width, b: 0, c: 0,
                                       d: image.height / output.height, tx: image.minX, ty: image.minY))
        }
        return CGRect(x: image.minX + crop.x * image.width, y: image.minY + crop.y * image.height,
               width: crop.width * image.width, height: crop.height * image.height)
    }
    private func handles(_ r: CGRect) -> [(CropHandle, CGPoint)] {
        [(.topLeft, CGPoint(x: r.minX, y: r.minY)), (.top, CGPoint(x: r.midX, y: r.minY)),
         (.topRight, CGPoint(x: r.maxX, y: r.minY)), (.right, CGPoint(x: r.maxX, y: r.midY)),
         (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)), (.bottom, CGPoint(x: r.midX, y: r.maxY)),
         (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)), (.left, CGPoint(x: r.minX, y: r.midY))]
    }
    // Use the same non-overlapping targets for clicks and cursors. Keep
    // the outer reach even when a small crop needs room to move inside.
    private var resizeTargets: [(CropHandle, CGRect)] {
        let rect = canvasEditor == nil ? selection : image
        let reach: CGFloat = 10
        let dx = min(reach, rect.width / 5)
        let dy = min(reach, rect.height / 5)
        return handles(rect).map { handle, point in
            let left = point.x == rect.minX ? reach : dx
            let right = point.x == rect.maxX ? reach : dx
            let top = point.y == rect.minY ? reach : dy
            let bottom = point.y == rect.maxY ? reach : dy
            return (handle, CGRect(x: point.x - left, y: point.y - top,
                                   width: left + right, height: top + bottom))
        }
    }

    override func resetCursorRects() {
        guard enabled else { return }
        if case .pan = drag {
            registerCursorRect(bounds, cursor: .closedHand)
            return
        }
        if canPan { registerCursorRect(bounds, cursor: .openHand) }
        guard editing else { return }
        if !canPan && canMoveCrop { registerCursorRect(selection, cursor: .openHand) }
        for (handle, target) in resizeTargets {
            let cursor: NSCursor = [.left, .right].contains(handle) ? .resizeLeftRight : [.top, .bottom].contains(handle) ? .resizeUpDown : .crosshair
            registerCursorRect(target, cursor: cursor)
        }
    }
    private func registerCursorRect(_ proposed: CGRect, cursor: NSCursor) {
        // AppKit rejects CGRect.null from a target outside the visible area.
        let rect = proposed.intersection(bounds).intersection(visibleRect)
        guard !rect.isNull, !rect.isEmpty,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return }
        addCursorRect(rect, cursor: cursor)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard editing else { return }
        let rect = canvasEditor == nil ? selection : image
        let shade = NSBezierPath(rect: bounds)
        shade.appendRect(rect); shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.5).setFill(); shade.fill()
        NSColor.systemOrange.setStroke()
        let borderRect = rect.width > 2 && rect.height > 2 ? rect.insetBy(dx: 1, dy: 1) : rect
        let border = NSBezierPath(rect: borderRect); border.lineWidth = 2; border.stroke()
        if canvasEditor != nil {
            NSColor.white.withAlphaComponent(0.8).setStroke()
            let outline = NSBezierPath(rect: selection)
            outline.setLineDash([4, 4], count: 2, phase: 0)
            outline.stroke()
        } else {
            NSColor.white.withAlphaComponent(0.3).setStroke()
            let grid = NSBezierPath()
            for fraction in [1.0 / 3, 2.0 / 3] {
                grid.move(to: CGPoint(x: rect.minX + fraction * rect.width, y: rect.minY))
                grid.line(to: CGPoint(x: rect.minX + fraction * rect.width, y: rect.maxY))
                grid.move(to: CGPoint(x: rect.minX, y: rect.minY + fraction * rect.height))
                grid.line(to: CGPoint(x: rect.maxX, y: rect.minY + fraction * rect.height))
            }
            grid.stroke()
        }
        for (_, point) in handles(rect) {
            let handle = NSBezierPath(roundedRect: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8), xRadius: 1, yRadius: 1)
            NSColor.white.setFill(); handle.fill()
            NSColor.systemOrange.setStroke(); handle.stroke()
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        origin = convert(event.locationInWindow, from: nil)
        drag = nil
        let forcePan = canPan && event.modifierFlags.contains(.command)
        if editing && !forcePan {
            let handle = resizeTargets.first(where: { $0.1.contains(origin) })?.0
            if let editor = canvasEditor {
                if handle != nil || (canMoveCrop && selection.contains(origin)) {
                    let c = editor.canvas
                    let scale = CGSize(width: image.width / CGFloat(c.width), height: image.height / CGFloat(c.height))
                    drag = .canvas(editor.layout, handle, scale, event.locationInWindow)
                    return
                }
            } else {
                original = crop
                if let handle {
                    drag = .resize(handle)
                    return
                }
                if canMoveCrop && selection.contains(origin) {
                    drag = .move
                    return
                }
            }
        }
        if canPan {
            drag = .pan
            NSCursor.closedHand.set()
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard enabled, let drag, !image.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let dx = delta.x / image.width, dy = delta.y / image.height
        let sw = Int(sourceSize.width), sh = Int(sourceSize.height)
        switch drag {
        case .canvas(let layout, let handle, let scale, let start):
            guard let editor = canvasEditor, scale.width > 0, scale.height > 0 else { return }
            // The fitted viewport itself moves during a resize. Measure in
            // window coordinates against the initial canvas throughout the drag.
            let movement = CGPoint(x: event.locationInWindow.x - start.x, y: start.y - event.locationInWindow.y)
            editor.layout = layout.dragged(handle, delta: movement, scale: scale, video: editor.croppedSize)
            return
        case .pan:
            guard canPan else { return }
            onPan(delta)
            origin = point
            return
        case .move: crop = original.moved(dx: dx, dy: dy, sourceWidth: sw, sourceHeight: sh)
        case .resize(let handle):
            let lockedRatio = lockedAspect.map { $0 * Double(sh) / Double(sw) }
            crop = original.resized(handle, dx: dx, dy: dy, lockedRatio: lockedRatio)
            if let lockedAspect {
                crop = crop.snappedToAspect(lockedAspect, width: sw, height: sh, handle: handle)
            }
        }
        onChange(crop)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        drag = nil
        window?.invalidateCursorRects(for: self)
    }
}
