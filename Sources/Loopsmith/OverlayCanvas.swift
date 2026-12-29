import AppKit
import LoopsmithCore

/// Draw only editing handles. The pixels underneath come from the same
/// composition used when the inspector is closed.
final class OverlayCanvas: NSView {
    override var isFlipped: Bool { true }
    private weak var editor: Editor?
    var image = CGRect.zero {
        didSet {
            if image.size != oldValue.size { drag = nil }
            if image != oldValue { needsDisplay = true }
        }
    }

    private enum Action { case move, scale, rotate }
    private var drag: (id: UUID, action: Action, origin: CGPoint, original: VideoOverlay)?

    func configure(_ editor: Editor, active: Bool) {
        self.editor = editor
        isHidden = !active
        if !active { drag = nil }
        needsDisplay = active
    }

    private struct Box {
        let center: CGPoint
        let half: CGPoint
        let radians: CGFloat

        init(_ art: VideoOverlay, in image: CGRect) {
            let size = art.size(in: image.size)
            center = CGPoint(x: image.minX + image.width * art.center.x, y: image.minY + image.height * art.center.y)
            half = CGPoint(x: size.width / 2, y: size.height / 2)
            radians = art.degrees * .pi / 180
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let p = CGPoint(x: x, y: y).applying(.init(rotationAngle: radians))
            return CGPoint(x: center.x + p.x, y: center.y + p.y)
        }

        var corners: [CGPoint] {
            [point(-half.x, -half.y), point(half.x, -half.y), point(half.x, half.y), point(-half.x, half.y)]
        }
        var knob: CGPoint { point(0, -half.y - 22) }

        func contains(_ p: CGPoint) -> Bool {
            let local = CGPoint(x: p.x - center.x, y: p.y - center.y).applying(.init(rotationAngle: -radians))
            return abs(local.x) <= half.x && abs(local.y) <= half.y
        }
    }

    private func visible(_ layer: OverlayLayer) -> Bool {
        guard let editor else { return false }
        let art = layer.resolved(start: editor.start, end: editor.selectionEnd)
        return art.isActive(at: editor.playhead)
    }

    private var selected: OverlayLayer? {
        guard let editor, let layer = editor.layers.first(where: { $0.id == editor.selectedLayer }),
              visible(layer) else { return nil }
        return layer
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let selected else { return }
        let box = Box(selected.artwork, in: image)
        let path = NSBezierPath()
        let corners = box.corners
        path.move(to: corners[0])
        for p in corners.dropFirst() { path.line(to: p) }
        path.close()
        path.move(to: box.point(0, -box.half.y))
        path.line(to: box.knob)
        NSColor.black.withAlphaComponent(0.7).setStroke()
        path.lineWidth = 3
        path.stroke()
        NSColor.white.set()
        path.lineWidth = 1
        path.stroke()
        NSColor.black.setStroke()
        for p in corners + [box.knob] {
            let rect = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            let handle = p == box.knob ? NSBezierPath(ovalIn: rect) : NSBezierPath(rect: rect)
            handle.fill()
            handle.stroke()
        }
    }

    private func target(at p: CGPoint) -> (OverlayLayer, Action)? {
        guard let editor, !image.isEmpty else { return nil }
        if let selected {
            let box = Box(selected.artwork, in: image)
            func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) <= 8 }
            if near(box.knob) { return (selected, .rotate) }
            // Small layers can fit entirely inside a handle’s hit area.
            // Keep the center movable, including behind another layer.
            let distance = hypot(p.x - box.center.x, p.y - box.center.y)
            if box.corners.contains(where: { hypot(p.x - $0.x, p.y - $0.y) < min(8, distance) }) {
                return (selected, .scale)
            }
            if distance <= 5 { return (selected, .move) }
        }
        for layer in editor.layers where visible(layer) && Box(layer.artwork, in: image).contains(p) {
            return (layer, .move)
        }
        return nil
    }

    // Let the zoom/pan surface below receive empty-space and Command drags.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point),
              !(editor?.videoZoom.canZoomOut == true && NSEvent.modifierFlags.contains(.command)),
              target(at: convert(point, from: superview)) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let (layer, action) = target(at: p) else { return }
        editor?.selectedLayer = layer.id
        drag = (layer.id, action, p, layer.artwork)
        if event.clickCount == 2, layer.caption != nil { editor?.captionFocus = layer.id }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let editor, let drag, !image.isEmpty,
              let i = editor.layers.firstIndex(where: { $0.id == drag.id }) else { return }
        let p = convert(event.locationInWindow, from: nil)
        let origin = drag.origin
        let center = Box(drag.original, in: image).center
        switch drag.action {
        case .move:
            let x = drag.original.center.x + (p.x - origin.x) / image.width
            let y = drag.original.center.y + (p.y - origin.y) / image.height
            editor.layers[i].artwork.center = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
        case .scale:
            let scale = hypot(p.x - center.x, p.y - center.y) / max(1, hypot(origin.x - center.x, origin.y - center.y))
            let range = OverlayLayer.scaleRange
            editor.layers[i].artwork.scale = min(range.upperBound, max(range.lowerBound, drag.original.scale * scale))
        case .rotate:
            let angle = atan2(p.y - center.y, p.x - center.x) - atan2(origin.y - center.y, origin.x - center.x)
            editor.layers[i].artwork.degrees = (drag.original.degrees + angle * 180 / .pi).remainder(dividingBy: 360)
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil }
}
