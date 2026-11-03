import SwiftUI
import AppKit

struct Timeline: NSViewRepresentable {
    @ObservedObject var model: Editor
    func makeNSView(context: Context) -> TimelineView { TimelineView() }
    func updateNSView(_ view: TimelineView, context: Context) {
        view.duration = model.info?.duration ?? 1
        view.firstFrameTime = model.info?.firstFrameTime ?? 0
        view.start = model.start; view.end = model.lastFrame; view.selectionEnd = model.end; view.playhead = model.playhead
        view.samples = model.sampleTimes
        view.onSeek = { model.seek($0) }
        view.onStart = { model.pause(); model.setStart($0) }
        view.onEnd = { model.pause(); model.setLastFrame($0) }
        view.enabled = context.environment.isEnabled
        view.setAccessibilityValue(String(format: "%.2f seconds; selection from the frame at %.2f to the frame at %.2f", model.playhead, model.start, model.lastFrame))
        view.needsDisplay = true
    }
}

final class TimelineView: NSView {
    var enabled = true
    /// `start` and `end` are the first and last selected frames' starts, where the markers sit;
    /// `selectionEnd` is the end of the last frame, where the highlighted range ends.
    var duration = 1.0, start = 0.0, end = 1.0, selectionEnd = 1.0, playhead = 0.0
    /// The source times the export samples, drawn as ticks when they are at least 3 points apart.
    var samples: [Double] = []
    /// Start cannot precede the first frame (an empty edit before it would export as a held frame).
    var firstFrameTime = 0.0
    var onSeek: (Double) -> Void = { _ in }
    var onStart: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void = { _ in }
    private enum Drag { case start, end, playhead }
    private var drag = Drag.playhead
    private var trackWidth: Double { max(1, bounds.width - 20) }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.slider)
        setAccessibilityLabel("Video timeline with draggable start and end markers")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func x(_ seconds: Double) -> Double { 10 + min(1, max(0, seconds / max(0.001, duration))) * trackWidth }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSBezierPath(roundedRect: CGRect(x: 10, y: 17, width: trackWidth, height: 10), xRadius: 4, yRadius: 4).fill()
        if selectionEnd > start {
            NSColor.systemOrange.withAlphaComponent(0.4).setFill()
            NSBezierPath(rect: CGRect(x: x(start), y: 17, width: max(1, x(selectionEnd) - x(start)), height: 10)).fill()
            if samples.count > 1, x(samples[1]) - x(samples[0]) >= 3 {
                NSColor.systemOrange.setFill()
                for sample in samples { NSBezierPath(rect: CGRect(x: x(sample) - 0.5, y: 19, width: 1, height: 6)).fill() }
            }
        }
        for (seconds, color, label) in [(start, NSColor.systemGreen, "S"), (end, NSColor.systemRed, "E")] {
            color.setFill()
            NSBezierPath(roundedRect: CGRect(x: x(seconds) - 6, y: 0, width: 12, height: 13), xRadius: 3, yRadius: 3).fill()
            NSBezierPath(rect: CGRect(x: x(seconds) - 1.5, y: 12, width: 3, height: 23)).fill()
            (label as NSString).draw(at: CGPoint(x: x(seconds) - 3, y: 0), withAttributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white
            ])
        }
        NSColor.labelColor.setFill()
        NSBezierPath(rect: CGRect(x: x(playhead) - 1, y: 15, width: 2, height: 14)).fill()
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: x(playhead) - 4, y: 26, width: 8, height: 8)).fill()
    }
    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        let p = convert(event.locationInWindow, from: nil)
        let a = abs(p.x - x(start)), b = abs(p.x - x(end))
        // On a one-frame selection the markers coincide: the side of the pointer picks one.
        if p.y < 16 && min(a, b) < 12 { drag = a < b || (a == b && p.x < x(start)) ? .start : .end }
        else { drag = .playhead }
        apply(p)
    }
    override func mouseDragged(with event: NSEvent) { apply(convert(event.locationInWindow, from: nil)) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    private func apply(_ point: CGPoint) {
        guard enabled else { return }
        let time = min(duration, max(0, (point.x - 10) / trackWidth * duration))
        switch drag {
        case .start: onStart(max(firstFrameTime, min(end, time)))
        case .end: onEnd(max(start, time))
        case .playhead: onSeek(time)
        }
    }
}
