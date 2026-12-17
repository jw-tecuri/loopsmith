import SwiftUI
import AppKit

struct Timeline: NSViewRepresentable {
    @ObservedObject var model: Editor
    func makeNSView(context: Context) -> TimelineView { TimelineView() }
    func updateNSView(_ view: TimelineView, context: Context) {
        view.duration = model.info?.duration ?? 1
        view.start = model.start; view.endMarker = model.endMarker; view.selectionEnd = model.selectionEnd; view.playhead = model.playhead
        view.endIsBoundary = model.endIsBoundary
        view.samples = model.sampleTimes
        view.onSeek = { model.seek($0) }
        view.onStart = { model.pause(); model.setStart($0) }
        view.onEnd = { model.pause(); model.setEnd($0) }
        view.enabled = context.environment.isEnabled
        let endLabel = model.endIsBoundary ? "End boundary" : "End frame"
        view.setAccessibilityValue(String(format: "%.2f seconds, Start %.2f, %@ %.2f", model.playhead, model.start, endLabel, model.endMarker))
        view.needsDisplay = true
    }
}

final class TimelineView: NSView {
    var enabled = true
    /// `selectionEnd` ends the highlighted range.
    var duration = 1.0, start = 0.0, endMarker = 1.0, selectionEnd = 1.0, playhead = 0.0
    var endIsBoundary = false
    /// The source times the export samples, drawn as ticks when they are at least 3 points apart.
    var samples: [Double] = []
    var onSeek: (Double) -> Void = { _ in }
    var onStart: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void = { _ in }
    private enum Drag { case start(offset: Double), end(offset: Double), playhead }
    private var drag = Drag.playhead
    private var trackWidth: Double { max(1, bounds.width - 20) }
    private var trackDuration: Double { duration > 0 ? duration : 1 }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.slider)
        setAccessibilityLabel("Video timeline with draggable start and end markers")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func x(_ seconds: Double) -> Double { 10 + min(1, max(0, seconds / trackDuration)) * trackWidth }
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
        for (seconds, color, label, hollow) in [(start, NSColor.systemGreen, "S", false), (endMarker, NSColor.systemRed, "E", endIsBoundary)] {
            let position = x(seconds)
            color.setFill()
            NSBezierPath(roundedRect: CGRect(x: position - 6, y: 0, width: 12, height: 13), xRadius: 3, yRadius: 3).fill()
            if hollow {
                NSBezierPath(rect: CGRect(x: position - 0.75, y: 12, width: 1.5, height: 6)).fill()
                color.setStroke()
                let tick = NSBezierPath(ovalIn: CGRect(x: position - 3.5, y: 18.5, width: 7, height: 7))
                tick.lineWidth = 1.5
                tick.stroke()
            } else {
                NSBezierPath(rect: CGRect(x: position - 1.5, y: 12, width: 3, height: 23)).fill()
            }
            (label as NSString).draw(at: CGPoint(x: position - 3, y: 0), withAttributes: [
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
        let startOffset = p.x - x(start), endOffset = p.x - x(endMarker)
        let a = abs(startOffset), b = abs(endOffset)
        // Pick a side when the markers coincide. Wait for a drag before moving either marker.
        if p.y < 16 && min(a, b) < 12 {
            drag = a < b || (a == b && startOffset < 0) ? .start(offset: startOffset) : .end(offset: endOffset)
        } else { drag = .playhead; apply(p) }
    }
    override func mouseDragged(with event: NSEvent) { apply(convert(event.locationInWindow, from: nil)) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    private func apply(_ point: CGPoint) {
        guard enabled else { return }
        func time(offset: Double) -> Double {
            min(duration, max(0, (point.x - offset - 10) / trackWidth * trackDuration))
        }
        switch drag {
        case .start(let offset): onStart(time(offset: offset))
        case .end(let offset): onEnd(time(offset: offset))
        case .playhead: onSeek(time(offset: 0))
        }
    }
}
