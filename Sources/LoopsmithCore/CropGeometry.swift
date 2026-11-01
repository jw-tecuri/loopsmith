import Foundation

public enum CropHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

public enum CropPixelField { case x, y, width, height }

public extension Crop {
    func moved(dx: Double, dy: Double) -> Crop {
        Crop(x: min(1 - width, max(0, x + dx)), y: min(1 - height, max(0, y + dy)), width: width, height: height)
    }
    func resized(_ handle: CropHandle, dx: Double, dy: Double, minimum: Double = 0.01, lockedRatio: Double? = nil) -> Crop {
        var left = x, top = y, right = x + width, bottom = y + height
        let minW = min(minimum, width), minH = min(minimum, height)
        if [.topLeft, .left, .bottomLeft].contains(handle) { left = min(right - minW, max(0, left + dx)) }
        if [.topRight, .right, .bottomRight].contains(handle) { right = max(left + minW, min(1, right + dx)) }
        if [.topLeft, .top, .topRight].contains(handle) { top = min(bottom - minH, max(0, top + dy)) }
        if [.bottomLeft, .bottom, .bottomRight].contains(handle) { bottom = max(top + minH, min(1, bottom + dy)) }
        let free = Crop(x: left, y: top, width: right - left, height: bottom - top)
        guard let ratio = lockedRatio, ratio.isFinite, ratio > 0 else { return free }
        let horizontal = [.left, .right].contains(handle)
        let vertical = [.top, .bottom].contains(handle)
        let fromLeft = [.left, .topLeft, .bottomLeft].contains(handle)
        let fromTop = [.top, .topLeft, .topRight].contains(handle)
        let anchorX = vertical ? x + width / 2 : fromLeft ? x + width : x
        let anchorY = horizontal ? y + height / 2 : fromTop ? y + height : y
        var w = free.width, h = free.height
        if horizontal || (!vertical && abs(w / width - 1) >= abs(h / height - 1)) { h = w / ratio }
        else { w = h * ratio }
        w = max(w, min(minimum, width), min(minimum, height) * ratio); h = w / ratio
        let maxW = vertical ? 2 * min(anchorX, 1 - anchorX) : fromLeft ? anchorX : 1 - anchorX
        let maxH = horizontal ? 2 * min(anchorY, 1 - anchorY) : fromTop ? anchorY : 1 - anchorY
        let scale = min(1, maxW / w, maxH / h)
        w *= scale; h *= scale
        return Crop(x: vertical ? anchorX - w / 2 : fromLeft ? anchorX - w : anchorX,
                    y: horizontal ? anchorY - h / 2 : fromTop ? anchorY - h : anchorY, width: w, height: h)
    }

    /// Pixel inputs are integer source coordinates. Linked dimensions round to the nearest pixel.
    func settingPixels(_ field: CropPixelField, value: Int, sourceWidth: Int, sourceHeight: Int, lockedAspect: Double?) -> Crop {
        let sw = max(1, sourceWidth), sh = max(1, sourceHeight)
        var w = min(sw, max(1, Int((width * Double(sw)).rounded())))
        var h = min(sh, max(1, Int((height * Double(sh)).rounded())))
        var px = min(sw - w, max(0, Int((x * Double(sw)).rounded())))
        var py = min(sh - h, max(0, Int((y * Double(sh)).rounded())))
        switch field {
        case .x: px = min(sw - w, max(0, value))
        case .y: py = min(sh - h, max(0, value))
        case .width:
            w = min(sw - px, max(1, value))
            if let aspect = lockedAspect, aspect.isFinite, aspect > 0 {
                h = max(1, Int((Double(w) / aspect).rounded()))
                if h > sh - py { h = sh - py; w = min(sw - px, max(1, Int((Double(h) * aspect).rounded()))) }
            }
        case .height:
            h = min(sh - py, max(1, value))
            if let aspect = lockedAspect, aspect.isFinite, aspect > 0 {
                w = max(1, Int((Double(h) * aspect).rounded()))
                if w > sw - px { w = sw - px; h = min(sh - py, max(1, Int((Double(w) / aspect).rounded()))) }
            }
        }
        return Crop(x: Double(px) / Double(sw), y: Double(py) / Double(sh), width: Double(w) / Double(sw), height: Double(h) / Double(sh))
    }

    static func drawn(from: CGPoint, to: CGPoint, lockedRatio: Double?) -> Crop {
        let x1 = min(1, max(0, from.x)), y1 = min(1, max(0, from.y))
        let x2 = min(1, max(0, to.x)), y2 = min(1, max(0, to.y))
        var w = max(0.000001, abs(x2 - x1)), h = max(0.000001, abs(y2 - y1))
        if let ratio = lockedRatio, ratio.isFinite, ratio > 0 {
            if w / h > ratio { h = w / ratio } else { w = h * ratio }
            let maxW = x2 >= x1 ? 1 - x1 : x1, maxH = y2 >= y1 ? 1 - y1 : y1
            let scale = min(1, maxW / w, maxH / h)
            w *= scale; h *= scale
        }
        return Crop(x: x2 >= x1 ? x1 : x1 - w, y: y2 >= y1 ? y1 : y1 - h, width: w, height: h)
    }
}
