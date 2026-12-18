import SwiftUI
import AppKit

enum TimelineMarker { case start, end, playhead }

/// Source times stay absolute. Only the mapping between seconds and points changes.
struct TimelineScale {
    let duration: Double
    let frameInterval: Double
    let window: ClosedRange<Double>?
    var visible: ClosedRange<Double> { window ?? 0...duration }
    var span: Double { visible.upperBound - visible.lowerBound }

    func range(from origin: Double, length: Double) -> ClosedRange<Double>? {
        guard length > 0, length < duration else { return nil }
        let left = min(max(0, origin), duration - length)
        let right = left == duration - length ? duration : left + length
        return left...right
    }

    func fit(start: Double, end: Double) -> ClosedRange<Double>? {
        let selection = end - start
        let context = min(selection / 4, (duration - selection) / 2)
        let length = max(4 * frameInterval, selection + context)
        return range(from: (start + end - length) / 2, length: length)
    }

    /// Page only when the playhead leaves the view. Leave room in the direction
    /// of travel, including when playback wraps from End back to Start.
    func following(_ time: Double, forward: Bool) -> ClosedRange<Double>? {
        guard let window, !window.contains(time) else { return window }
        return range(from: time - span * (forward ? 0.1 : 0.9), length: span)
    }

    func zoomButtonTarget(start: Double, end: Double) -> ClosedRange<Double>? {
        let selection = fit(start: start, end: end)
        return window == selection ? nil : selection
    }

    func zoom(by factor: Double, anchor: Double) -> ClosedRange<Double>? {
        let length = min(duration, max(4 * frameInterval, span / factor))
        return range(from: visible.lowerBound + anchor * (span - length), length: length)
    }

    func x(_ seconds: Double, width: CGFloat) -> CGFloat {
        10 + (seconds - visible.lowerBound) / span * max(1, width - 20)
    }

    func handle(_ marker: TimelineMarker, start: Double, end: Double, playhead: Double, width: CGFloat) -> CGFloat? {
        if marker == .playhead { return visible.contains(playhead) ? x(playhead, width: width) : nil }
        guard visible.contains(marker == .start ? start : end) else { return nil }
        let a = x(start, width: width), b = x(end, width: width)
        guard visible.contains(start), visible.contains(end), b - a < 24 else {
            return marker == .start ? a : b
        }
        // Keep both handles in bounds even for one frame at the edge of the video.
        let middle = min(max(20, (a + b) / 2), width - 20)
        return middle + (marker == .start ? -12 : 12)
    }
}

struct Timeline: View {
    @ObservedObject var model: Editor
    private final class Navigation: ObservableObject {
        @Published var marker: TimelineMarker?
        @Published var window: ClosedRange<Double>?
        var interacting = false
    }
    @StateObject private var navigation = Navigation()

    var body: some View {
        if let info = model.info {
            let scale = TimelineScale(duration: info.duration, frameInterval: info.frameInterval, window: navigation.window)
            let target = scale.zoomButtonTarget(start: model.start, end: model.selectionEnd)
            let showFullVideo = scale.window != nil && target == nil
            HStack(spacing: 4) {
                TimelineTrack(model: model, playhead: model.playhead, marker: $navigation.marker, window: $navigation.window,
                              onInteraction: { navigation.interacting = $0 })
                    .overlay(alignment: .topLeading) {
                        if let marker = navigation.marker, !model.busy {
                            readout(marker, scale: scale)
                        }
                    }
                Button {
                    navigation.marker = nil
                    navigation.window = target
                } label: {
                    Image(systemName: showFullVideo ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .frame(width: 18)
                }
                .controlSize(.small)
                .accessibilityLabel(showFullVideo ? "Show full video" : "Zoom to selection")
                .buttonHelp(showFullVideo ? "Show full video (or double-click the timeline)" : "Zoom to selection. Pinch or hold ⌘ and scroll up or down on the timeline.")
                .disabled(scale.window == nil && target == nil)
            }
            .onChange(of: model.playhead) { previous, current in
                guard !navigation.interacting, !scale.visible.contains(current) else { return }
                navigation.window = scale.following(current, forward: model.playing || current > previous)
            }
        }
    }

    private func readout(_ marker: TimelineMarker, scale: TimelineScale) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            if let x = scale.handle(marker, start: model.start, end: model.endMarker, playhead: model.playhead, width: width) {
                let time = switch marker {
                case .start: model.start
                case .end: model.endMarker
                case .playhead: model.playhead
                }
                Text(String(model.frameNumber(at: time)))
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                    .fixedSize()
                    .visualEffect { content, proxy in
                        let left = min(max(0, x - proxy.size.width / 2), width - proxy.size.width)
                        return content.offset(x: left, y: -proxy.size.height - 5)
                    }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct TimelineTrack: NSViewRepresentable {
    @ObservedObject var model: Editor
    let playhead: Double
    @Binding var marker: TimelineMarker?
    @Binding var window: ClosedRange<Double>?
    let onInteraction: (Bool) -> Void
    func makeNSView(context: Context) -> TimelineView { TimelineView() }
    func updateNSView(_ view: TimelineView, context: Context) {
        view.duration = model.info?.duration ?? 1
        view.frameInterval = model.info?.frameInterval ?? 1 / 30
        view.visibleWindow = window
        view.onWindowChange = { window = $0 }
        view.onInteraction = onInteraction
        view.start = model.start; view.endMarker = model.endMarker; view.selectionEnd = model.selectionEnd; view.playhead = playhead
        view.endIsBoundary = model.endIsBoundary
        view.sampleRate = model.outputFrameRate
        view.samples = { model.sampleTimes(in: $0) }
        view.onSeek = { model.seek($0) }
        view.onStart = { model.pause(); model.setStart($0) }
        view.onEnd = { model.pause(); model.setEnd($0) }
        view.enabled = context.environment.isEnabled
        let endLabel = model.endIsBoundary ? "End boundary" : "End frame"
        view.setAccessibilityValue(String(format: "%.2f seconds, Start %.2f, %@ %.2f", playhead, model.start, endLabel, model.endMarker))
        view.onMarkerChange = { if marker != $0 { marker = $0 } }
        view.needsDisplay = true
    }
}

final class TimelineView: NSView {
    var enabled = true {
        didSet {
            guard enabled != oldValue else { return }
            if !enabled {
                scrollZoomAnchor = nil
                draggedMarker = nil
                overviewOffset = nil
                onInteraction(false)
            }
            window?.invalidateCursorRects(for: self)
        }
    }
    /// `selectionEnd` ends the highlighted range.
    var duration = 1.0, start = 0.0, endMarker = 1.0, selectionEnd = 1.0, playhead = 0.0
    var endIsBoundary = false
    /// The source times the export samples, drawn as ticks when they are at least 3 points apart.
    var sampleRate = 0.0
    var samples: (ClosedRange<Double>?) -> [Double] = { _ in [] }
    var onSeek: (Double) -> Void = { _ in }
    var onStart: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void = { _ in }
    var onMarkerChange: (TimelineMarker?) -> Void = { _ in }
    private var draggedMarker: TimelineMarker?
    private var dragOffset = 0.0
    private var tracking: NSTrackingArea?
    private var trackWidth: Double { max(1, bounds.width - 20) }
    var frameInterval = 1.0 / 30
    var visibleWindow: ClosedRange<Double>?
    var onInteraction: (Bool) -> Void = { _ in }
    var onWindowChange: (ClosedRange<Double>?) -> Void = { _ in }
    private var overviewOffset: Double?
    private var scrollZoomAnchor: CGFloat?
    private var scale: TimelineScale {
        TimelineScale(duration: duration, frameInterval: frameInterval, window: visibleWindow)
    }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.slider)
        setAccessibilityLabel("Video timeline with draggable start and end markers")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func x(_ seconds: Double) -> Double {
        scale.x(seconds, width: bounds.width)
    }
    private func handle(_ marker: TimelineMarker) -> CGFloat? {
        scale.handle(marker, start: start, end: endMarker, playhead: playhead, width: bounds.width)
    }
    private func navigate(_ range: ClosedRange<Double>?) {
        guard enabled, range != visibleWindow else { return }
        visibleWindow = range
        onWindowChange(range)
        onMarkerChange(nil)
        needsDisplay = true
    }
    private func zoom(by factor: Double, at point: CGPoint, anchorX: CGFloat? = nil) {
        let anchor = min(1, max(0, ((anchorX ?? point.x) - 10) / trackWidth))
        navigate(scale.zoom(by: factor, anchor: anchor))
        onMarkerChange(marker(at: point))
    }
    override func magnify(with event: NSEvent) {
        guard enabled else { return }
        onInteraction(event.phase == .began || event.phase == .changed)
        zoom(by: exp(event.magnification), at: convert(event.locationInWindow, from: nil))
    }
    override func scrollWheel(with event: NSEvent) {
        let handled = scroll(at: convert(event.locationInWindow, from: nil),
                             delta: CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY),
                             precise: event.hasPreciseScrollingDeltas, command: event.modifierFlags.contains(.command),
                             phase: event.phase, momentum: event.momentumPhase)
        if !handled { super.scrollWheel(with: event) }
    }

    /// Keep a two-finger zoom anchored through the gesture. Its inertial tail
    /// must neither zoom farther nor turn into a pan when Command is released.
    func scroll(at point: CGPoint, delta: CGPoint, precise: Bool, command: Bool,
                phase: NSEvent.Phase, momentum: NSEvent.Phase) -> Bool {
        guard enabled else { return false }
        if momentum.isEmpty && (phase.isEmpty || phase == .began || phase == .mayBegin) {
            scrollZoomAnchor = nil
        }
        if command || scrollZoomAnchor != nil {
            if !momentum.isEmpty {
                onInteraction(false)
                return true
            }
            onInteraction(phase == .began || phase == .changed || phase == .stationary)
            if !phase.isEmpty, scrollZoomAnchor == nil { scrollZoomAnchor = point.x }
            // Ignore incidental vertical motion during sideways trackpad swipes.
            guard command, phase != .cancelled, delta.y != 0,
                  !precise || abs(delta.y) > abs(delta.x) else { return true }
            let factor = precise ? exp2(delta.y / 180) : exp(delta.y * 0.12)
            zoom(by: factor, at: point, anchorX: scrollZoomAnchor)
            return true
        }

        let active = momentum.isEmpty ? phase : momentum
        onInteraction(active == .began || active == .changed || active == .stationary)
        guard let window = visibleWindow, delta.x != 0 else { return false }
        let shift = -delta.x * (precise ? 1 : 12) / trackWidth * scale.span
        navigate(scale.range(from: window.lowerBound + shift, length: scale.span))
        onMarkerChange(marker(at: point))
        return true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    func marker(at point: NSPoint) -> TimelineMarker? {
        guard enabled, bounds.contains(point) else { return nil }
        if point.y >= 16 {
            guard point.y < (visibleWindow == nil ? 35 : 30),
                  let center = handle(.playhead), abs(point.x - center) <= 7 else { return nil }
            return .playhead
        }
        let a = handle(.start).map { abs(point.x - $0) } ?? .infinity
        let b = handle(.end).map { abs(point.x - $0) } ?? .infinity
        guard min(a, b) <= 12 else { return nil }
        return a < b ? .start : .end
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        onMarkerChange(draggedMarker ?? marker(at: convert(event.locationInWindow, from: nil)))
    }
    override func mouseExited(with event: NSEvent) { onMarkerChange(draggedMarker) }
    private var overviewThumb: CGRect {
        let width = max(10, trackWidth * scale.span / duration)
        let fraction = scale.visible.lowerBound / (duration - scale.span)
        return CGRect(x: 10 + fraction * (trackWidth - width), y: 32, width: width, height: 4)
    }
    override func draw(_ dirtyRect: NSRect) {
        let zoomed = visibleWindow != nil
        let track = CGRect(x: 10, y: 17, width: trackWidth, height: zoomed ? 8 : 10)
        NSColor.separatorColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        let left = max(start, scale.visible.lowerBound)
        let right = min(selectionEnd, scale.visible.upperBound)
        if right > left {
            NSColor.systemOrange.withAlphaComponent(0.4).setFill()
            NSBezierPath(rect: CGRect(x: x(left), y: track.minY, width: max(1, x(right) - x(left)), height: track.height)).fill()
            if sampleRate > 0, trackWidth / scale.span / sampleRate >= 3 {
                let ticks = NSBezierPath()
                for time in samples(visibleWindow) {
                    ticks.appendRect(CGRect(x: x(time) - 0.5, y: track.midY - 3, width: 1, height: 6))
                }
                NSColor.systemOrange.setFill()
                ticks.fill()
            }
        }
        for marker in [TimelineMarker.start, .end] {
            guard let center = handle(marker) else { continue }
            let isStart = marker == .start
            let position = x(isStart ? start : endMarker)
            let color = isStart ? NSColor.systemGreen : NSColor.systemRed
            color.setFill()
            color.setStroke()
            let stem = NSBezierPath()
            stem.move(to: CGPoint(x: center, y: 11))
            stem.line(to: CGPoint(x: position, y: 17))
            stem.lineWidth = 1.5
            stem.stroke()
            NSBezierPath(roundedRect: CGRect(x: center - 7, y: 0, width: 14, height: 13), xRadius: 3, yRadius: 3).fill()
            if !isStart && endIsBoundary {
                let tick = NSBezierPath(ovalIn: CGRect(x: position - 3.5, y: track.midY - 3.5, width: 7, height: 7))
                tick.lineWidth = 1.5
                tick.stroke()
            } else {
                NSBezierPath(rect: CGRect(x: position - 1.5, y: 16, width: 3, height: zoomed ? 13 : 19)).fill()
            }
            ((isStart ? "S" : "E") as NSString).draw(at: CGPoint(x: center - 3, y: 0), withAttributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white
            ])
        }
        if scale.visible.contains(playhead) {
            NSColor.labelColor.setFill()
            NSBezierPath(rect: CGRect(x: x(playhead) - 1, y: 15, width: 2, height: track.height + 4)).fill()
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: CGRect(x: x(playhead) - 4, y: zoomed ? 22 : 26, width: 8, height: 8)).fill()
        }
        if zoomed {
            NSColor.separatorColor.setFill()
            NSBezierPath(roundedRect: CGRect(x: 10, y: 32, width: trackWidth, height: 4), xRadius: 2, yRadius: 2).fill()
            NSColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1).setFill()
            NSBezierPath(roundedRect: overviewThumb, xRadius: 2, yRadius: 2).fill()
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        let p = convert(event.locationInWindow, from: nil)
        onInteraction(true)
        if event.clickCount == 2, visibleWindow != nil {
            navigate(nil)
            return
        }
        if visibleWindow != nil, p.y >= 30 {
            let thumb = overviewThumb
            overviewOffset = abs(p.x - thumb.midX) <= thumb.width / 2 ? p.x - thumb.minX : thumb.width / 2
            apply(p)
            return
        }
        let marker = marker(at: p) ?? .playhead
        draggedMarker = marker
        onMarkerChange(marker)
        switch marker {
        case .start: dragOffset = p.x - x(start)
        case .end: dragOffset = p.x - x(endMarker)
        case .playhead:
            dragOffset = 0
            apply(p)
        }
    }
    override func mouseDragged(with event: NSEvent) { apply(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        onInteraction(false)
        overviewOffset = nil
        draggedMarker = nil
        mouseMoved(with: event)
    }
    override func resetCursorRects() {
        if enabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
    private func apply(_ point: CGPoint) {
        guard enabled else { return }
        if let overviewOffset {
            let fraction = (point.x - 10 - overviewOffset) / max(1, trackWidth - overviewThumb.width)
            navigate(scale.range(from: fraction * (duration - scale.span), length: scale.span))
            return
        }
        let fraction = min(1, max(0, (point.x - dragOffset - 10) / trackWidth))
        let time = fraction == 1 ? scale.visible.upperBound : scale.visible.lowerBound + fraction * scale.span
        switch draggedMarker {
        case .start: onStart(time)
        case .end: onEnd(time)
        case .playhead: onSeek(time)
        case nil: break
        }
    }
}
