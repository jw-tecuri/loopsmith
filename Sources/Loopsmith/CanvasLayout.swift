import Foundation
import LoopsmithCore

/// Keep alignment intent even when an axis currently has no spare room.
struct CanvasLayout: Equatable {
    enum Position: Equatable {
        case start, middle, end, offset(Int)
        func pixels(_ room: Int) -> Int {
            switch self {
            case .start: 0
            case .middle: room / 2
            case .end: room
            case .offset(let value): min(room, max(0, value))
            }
        }
        static func snapped(_ value: Int, room: Int, tolerance: CGFloat) -> Self {
            if value <= 0 { return .start }
            if value >= room { return .end }
            let nearest = [Self.start, .middle, .end].min {
                abs($0.pixels(room) - value) < abs($1.pixels(room) - value)
            }!
            return abs(CGFloat(nearest.pixels(room) - value)) <= tolerance ? nearest : .offset(value)
        }
    }

    var horizontal = Position.middle
    var vertical = Position.middle
    var background = VideoCanvas.Background(red: 0, green: 0, blue: 0)
    private(set) var preset = CropAspectPreset.free
    private var ratio: Double?
    private var size: CGSize?

    func resolved(_ video: CGSize) -> VideoCanvas {
        let w = Int(max(size?.width ?? 0, video.width))
        let h = Int(max(size?.height ?? 0, video.height))
        return VideoCanvas(width: w, height: h, x: horizontal.pixels(w - Int(video.width)),
                           y: vertical.pixels(h - Int(video.height)), background: background)
    }

    mutating func choose(_ preset: CropAspectPreset, video: CGSize, original: Double) {
        self.preset = preset
        let current = resolved(video)
        switch preset {
        case .free: ratio = nil
        case .current:
            ratio = Double(current.width) / Double(current.height)
            size = CGSize(width: current.width, height: current.height)
            return
        case .original: ratio = original
        default: ratio = preset.ratio
        }
        if ratio != nil { resize(video, video: video) }
    }

    func fitting(_ video: CGSize) -> Self {
        guard let size, size.width < video.width || size.height < video.height else { return self }
        var result = self
        result.resize(size, video: video)
        return result
    }

    private mutating func resize(_ requested: CGSize, video: CGSize) {
        // Bound typed inputs before converting to integers. Source layouts can
        // exceed the 4096-pixel output limit without allocating larger buffers.
        let limit = max(16384, video.width, video.height)
        var w = min(limit, max(video.width, requested.width))
        var h = min(limit, max(video.height, requested.height))
        if let ratio {
            let minimum = max(video.width, video.height * ratio)
            let maximum = min(limit, limit * ratio)
            if minimum <= maximum {
                w = max(minimum, min(max(w, h * ratio), maximum))
                h = w / ratio
            } else {
                // A very narrow locked canvas can become impossible after
                // expanding the crop. Keep the video intact and release the lock.
                self.ratio = nil
                preset = .free
            }
        }
        size = CGSize(width: w.rounded(), height: h.rounded())
    }

    mutating func set(_ field: CropPixelField, _ value: Int, video: CGSize) {
        let current = resolved(video)
        switch field {
        case .x: horizontal = .offset(min(max(0, value), current.width - Int(video.width)))
        case .y: vertical = .offset(min(max(0, value), current.height - Int(video.height)))
        case .width: resize(CGSize(width: value, height: ratio == nil ? current.height : 0), video: video)
        case .height: resize(CGSize(width: ratio == nil ? current.width : 0, height: value), video: video)
        }
    }

    func dragged(_ handle: CropHandle?, delta: CGPoint, scale: CGSize, video: CGSize) -> Self {
        var next = self
        let c = resolved(video)
        let dx = Int((delta.x / scale.width).rounded()), dy = Int((delta.y / scale.height).rounded())
        guard let handle else {
            if dx != 0 && c.width > Int(video.width) { next.horizontal = .snapped(c.x + dx, room: c.width - Int(video.width), tolerance: 5 / scale.width) }
            if dy != 0 && c.height > Int(video.height) { next.vertical = .snapped(c.y + dy, room: c.height - Int(video.height), tolerance: 5 / scale.height) }
            return next
        }
        let left = [.left, .topLeft, .bottomLeft].contains(handle)
        let top = [.top, .topLeft, .topRight].contains(handle)
        let right = [.right, .topRight, .bottomRight].contains(handle)
        let bottom = [.bottom, .bottomLeft, .bottomRight].contains(handle)
        let w = c.width + (left ? -dx : right ? dx : 0)
        let h = c.height + (top ? -dy : bottom ? dy : 0)
        guard w != c.width || h != c.height else { return self }
        if ratio != nil {
            // As in Crop, follow the larger relative change. A locked corner
            // must also shrink when the pointer moves inward on just one axis.
            if abs(Double(w - c.width) / Double(c.width)) >= abs(Double(h - c.height) / Double(c.height)) {
                next.set(.width, w, video: video)
            } else {
                next.set(.height, h, video: video)
            }
        } else {
            next.resize(CGSize(width: w, height: h), video: video)
        }
        let resized = next.resolved(video)
        if (left || right) && resized.width != c.width {
            next.set(.x, c.x + (left ? resized.width - c.width : 0), video: video)
        }
        if (top || bottom) && resized.height != c.height {
            next.set(.y, c.y + (top ? resized.height - c.height : 0), video: video)
        }
        return next
    }
}

extension Editor {
    var croppedSize: CGSize {
        guard let info else { return .zero }
        return crop.pixelRect(width: info.width, height: info.height).size
    }

    var canvas: VideoCanvas { layout.resolved(croppedSize) }
    var renderCanvas: VideoCanvas? {
        let c = canvas
        return CGSize(width: c.width, height: c.height) == croppedSize ? nil : c
    }
    var outputAspect: Double {
        guard let c = renderCanvas else { return cropPixelAspect }
        return Double(c.width) / Double(c.height)
    }

    func chooseCanvasAspect(_ preset: CropAspectPreset) {
        guard let info else { return }
        canvasMode = true
        editingGeometry = true
        layout.choose(preset, video: croppedSize, original: Double(info.width) / Double(info.height))
    }

    func setCanvasPixel(_ field: CropPixelField, _ value: Int) {
        canvasMode = true
        editingGeometry = true
        layout.set(field, value, video: croppedSize)
    }

    func canStepCanvas(_ field: CropPixelField, by delta: Int) -> Bool {
        guard info != nil else { return false }
        let requested = canvas.pixel(field) + delta
        var next = layout
        next.set(field, requested, video: croppedSize)
        return next.resolved(croppedSize).pixel(field) == requested
    }
}

extension VideoCanvas {
    func pixel(_ field: CropPixelField) -> Int {
        switch field {
        case .x: x
        case .y: y
        case .width: width
        case .height: height
        }
    }
}
