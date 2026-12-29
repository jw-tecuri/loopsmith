import AppKit
import SwiftUI
import AVFoundation
import LoopsmithCore

struct PlayerSurface: NSViewRepresentable {
    let editor: Editor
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
        view.setOpeningFrame(openingFrame)
        let geometryChanged = view.editing != editing || view.crop != crop || view.sourceSize != sourceSize
        let enabled = context.environment.isEnabled
        let cursorChanged = geometryChanged || view.overlay.enabled != enabled
        if geometryChanged || view.previewIncludesCrop != previewIncludesCrop || view.outputRatio != outputRatio { view.needsLayout = true }
        view.previewIncludesCrop = previewIncludesCrop
        view.sourceSize = sourceSize
        view.crop = crop
        view.editing = editing
        view.outputRatio = outputRatio
        view.overlay.crop = crop
        view.overlay.sourceSize = sourceSize
        view.overlay.onChange = { crop = $0 }
        view.overlay.enabled = enabled
        view.overlay.lockedAspect = lockedCropAspect
        if geometryChanged { view.overlay.needsDisplay = true }
        if cursorChanged { view.window?.invalidateCursorRects(for: view.overlay) }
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
        let size = viewport.bounds.size
        guard let sample, size.width > 0, size.height > 0 else { return }
        clearHeldFrame()
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = playerLayer.frame
        layer.videoGravity = .resize
        viewport.layer?.insertSublayer(layer, below: playerLayer)
        layer.sampleBufferRenderer.enqueue(sample)
        // The outgoing picture may already include its crop, even when the
        // incoming picture needs the player layer to crop it (or vice versa).
        let relative = layer.frame.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
        heldFrame = (layer, relative)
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

    let viewport = NSView()
    let overlay = CropOverlay()
    var sourceSize = CGSize(width: 16, height: 9)
    var crop = Crop()
    var editing = false
    var previewIncludesCrop = false
    var outputRatio = 16.0 / 9
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        viewport.layer?.addSublayer(playerLayer)
        openingLayer.isHidden = true
        openingLayer.actions = ["contents": NSNull(), "hidden": NSNull()]
        viewport.layer?.addSublayer(openingLayer)
        playerLayer.videoGravity = .resize
        addSubview(viewport)
        addSubview(overlay)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        let aspect = editing || outputRatio <= 0 ? sourceSize.width / sourceSize.height : outputRatio
        let w = min(bounds.width, bounds.height * aspect)
        let h = w / aspect
        let rect = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        viewport.frame = rect
        overlay.frame = rect
        overlay.isHidden = !editing
        if editing || previewIncludesCrop { playerLayer.frame = CGRect(origin: .zero, size: rect.size) }
        else {
            // Show exactly the source pixels the export cuts (a mouse-drawn crop is fractional).
            // CALayer's local coordinates are bottom-up. Crop coordinates are top-left.
            let shown = crop.snappedToPixels(width: Int(sourceSize.width), height: Int(sourceSize.height))
            let fullWidth = w / shown.width, fullHeight = h / shown.height
            playerLayer.frame = CGRect(x: -shown.x * fullWidth,
                                       y: -(1 - shown.y - shown.height) * fullHeight,
                                       width: fullWidth, height: fullHeight)
        }
        openingLayer.frame = playerLayer.frame
        if let heldFrame {
            heldFrame.layer.frame = heldFrame.relativeFrame.applying(CGAffineTransform(scaleX: w, y: h))
        }
        CATransaction.commit()
    }
}

final class CropOverlay: NSView {
    var enabled = true
    var lockedAspect: Double?
    var crop = Crop()
    /// Source pixels, so a move keeps the exported pixel size (`Crop.moved`).
    var sourceSize = CGSize(width: 16, height: 9)
    var onChange: (Crop) -> Void = { _ in }
    private var original = Crop()
    private var origin = CGPoint.zero
    private enum Drag { case move, resize(CropHandle), draw }
    private var drag: Drag = .draw
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Crop rectangle: drag inside to move, drag eight handles to resize, drag outside to draw")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private var selection: CGRect {
        CGRect(x: crop.x * bounds.width, y: crop.y * bounds.height,
               width: crop.width * bounds.width, height: crop.height * bounds.height)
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
        let rect = selection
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
        registerCursorRect(bounds, cursor: .crosshair)
        registerCursorRect(selection, cursor: .openHand)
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
        let rect = selection
        let shade = NSBezierPath(rect: bounds)
        shade.appendRect(rect); shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.5).setFill(); shade.fill()
        NSColor.systemOrange.setStroke()
        let borderRect = rect.width > 2 && rect.height > 2 ? rect.insetBy(dx: 1, dy: 1) : rect
        let border = NSBezierPath(rect: borderRect); border.lineWidth = 2; border.stroke()
        NSColor.white.withAlphaComponent(0.3).setStroke()
        let grid = NSBezierPath()
        for fraction in [1.0 / 3, 2.0 / 3] {
            grid.move(to: CGPoint(x: rect.minX + fraction * rect.width, y: rect.minY))
            grid.line(to: CGPoint(x: rect.minX + fraction * rect.width, y: rect.maxY))
            grid.move(to: CGPoint(x: rect.minX, y: rect.minY + fraction * rect.height))
            grid.line(to: CGPoint(x: rect.maxX, y: rect.minY + fraction * rect.height))
        }
        grid.stroke()
        for (_, point) in handles(rect) {
            let handle = NSBezierPath(roundedRect: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8), xRadius: 1, yRadius: 1)
            NSColor.white.setFill(); handle.fill()
            NSColor.systemOrange.setStroke(); handle.stroke()
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        origin = convert(event.locationInWindow, from: nil)
        original = crop
        if event.modifierFlags.contains(.option) { drag = .draw }
        else if let (handle, _) = resizeTargets.first(where: { $0.1.contains(origin) }) {
            drag = .resize(handle)
        } else { drag = selection.contains(origin) ? .move : .draw }
    }
    override func mouseDragged(with event: NSEvent) {
        guard enabled, bounds.width > 0, bounds.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = (point.x - origin.x) / bounds.width, dy = (point.y - origin.y) / bounds.height
        let sw = Int(sourceSize.width), sh = Int(sourceSize.height)
        let lockedRatio = lockedAspect.map { $0 * Double(sh) / Double(sw) }
        func snapped(_ proposed: Crop, handle: CropHandle) -> Crop {
            guard let lockedAspect else { return proposed }
            return proposed.snappedToAspect(lockedAspect, width: sw, height: sh, handle: handle)
        }
        switch drag {
        case .move: crop = original.moved(dx: dx, dy: dy, sourceWidth: sw, sourceHeight: sh)
        case .resize(let handle):
            crop = snapped(original.resized(handle, dx: dx, dy: dy, lockedRatio: lockedRatio), handle: handle)
        case .draw:
            let x1 = min(1, max(0, origin.x / bounds.width)), y1 = min(1, max(0, origin.y / bounds.height))
            let x2 = min(1, max(0, point.x / bounds.width)), y2 = min(1, max(0, point.y / bounds.height))
            guard abs(x2 - x1) >= 0.01, abs(y2 - y1) >= 0.01 else { return }
            let drawn = Crop.drawn(from: CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2), lockedRatio: lockedRatio)
            guard drawn.isValid else { return }
            let handle: CropHandle = y2 >= y1 ? (x2 >= x1 ? .bottomRight : .bottomLeft)
                                                : (x2 >= x1 ? .topRight : .topLeft)
            crop = snapped(drawn, handle: handle)
        }
        onChange(crop)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { window?.invalidateCursorRects(for: self) }
}
