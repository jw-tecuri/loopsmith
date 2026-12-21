import Foundation

/// Normalized coordinates in the displayed, orientation-corrected frame; origin at top left.
public struct Crop: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && x >= 0 && y >= 0 && width > 0 && height > 0
        && x + width <= 1.000001 && y + height <= 1.000001
    }
}

public enum CropHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

public enum CropPixelField { case x, y, width, height }

public enum CropAspectPreset: String, CaseIterable, Sendable {
    case free = "Free"
    case current = "Lock current ratio"
    case original = "Original"
    case square = "1:1"
    case landscape = "4:3"
    case portrait = "3:4"
    case photo = "3:2"
    case portraitPhoto = "2:3"
    case wide = "16:9"
    case tall = "9:16"
    case iPadLargeLandscape = "iPad large landscape"
    case iPadLargePortrait = "iPad large portrait"
    case iPadProLandscape = "iPad Pro 11 landscape"
    case iPadProPortrait = "iPad Pro 11 portrait"
    case iPadLandscape = "iPad Air 4 landscape (59:41)"
    case iPadPortrait = "iPad Air 4 portrait (41:59)"
    case iPadMiniLandscape = "iPad mini landscape"
    case iPadMiniPortrait = "iPad mini portrait"

    public var isIPad: Bool {
        switch self {
        case .iPadLandscape, .iPadPortrait, .iPadLargeLandscape, .iPadLargePortrait,
             .iPadProLandscape, .iPadProPortrait, .iPadMiniLandscape, .iPadMiniPortrait: return true
        default: return false
        }
    }
    public static var standardPresets: [Self] { allCases.filter { !$0.isIPad } }
    public static var iPadPresets: [Self] { allCases.filter(\.isIPad) }

    public var menuLabel: String {
        switch self {
        case .square: return "1:1 Square"
        case .wide, .landscape, .photo: return "\(rawValue) Landscape"
        case .tall, .portrait, .portraitPhoto: return "\(rawValue) Portrait"
        case .iPadLandscape: return "59:41 Air 4/5/11″, iPad 10/A16 Landscape"
        case .iPadPortrait: return "41:59 Air 4/5/11″, iPad 10/A16 Portrait"
        case .iPadLargeLandscape: return "4:3 iPad 8/9, Air 13″, Pro 12.9″/13″ Landscape"
        case .iPadLargePortrait: return "3:4 iPad 8/9, Air 13″, Pro 12.9″/13″ Portrait"
        case .iPadProLandscape: return "10:7 Pro 11″ Landscape"
        case .iPadProPortrait: return "7:10 Pro 11″ Portrait"
        case .iPadMiniLandscape: return "3:2 mini 6 / A17 Pro Landscape"
        case .iPadMiniPortrait: return "2:3 mini 6 / A17 Pro Portrait"
        default: return rawValue
        }
    }

    public var ratio: Double? {
        switch self {
        case .free, .original, .current: return nil
        case .square: return 1
        case .wide: return 16.0 / 9
        case .tall: return 9.0 / 16
        case .landscape: return 4.0 / 3
        case .portrait: return 3.0 / 4
        case .photo: return 3.0 / 2
        case .portraitPhoto: return 2.0 / 3
        case .iPadLandscape: return 59.0 / 41
        case .iPadPortrait: return 41.0 / 59
        case .iPadLargeLandscape: return 4.0 / 3
        case .iPadLargePortrait: return 3.0 / 4
        case .iPadProLandscape: return 10.0 / 7
        case .iPadProPortrait: return 7.0 / 10
        case .iPadMiniLandscape: return 3.0 / 2
        case .iPadMiniPortrait: return 2.0 / 3
        }
    }

    public var shortLabel: String {
        switch self {
        case .original: return "Orig."
        case .current: return "Lock"
        case .iPadLandscape: return "59:41"
        case .iPadPortrait: return "41:59"
        case .iPadLargeLandscape: return "4:3"
        case .iPadLargePortrait: return "3:4"
        case .iPadProLandscape: return "10:7"
        case .iPadProPortrait: return "7:10"
        case .iPadMiniLandscape: return "3:2"
        case .iPadMiniPortrait: return "2:3"
        default: return rawValue
        }
    }
}

public extension Crop {
    /// Fit a ratio in normalized source coordinates without enlarging or moving the crop's center.
    func fitting(ratio: Double) -> Crop {
        guard isValid, ratio.isFinite, ratio > 0 else { return self }
        let w = min(width, height * ratio)
        let h = min(height, width / ratio)
        return Crop(x: x + (width - w) / 2, y: y + (height - h) / 2, width: w, height: h)
    }

    /// The exported pixel rectangle (`pixelRect`) moved by whole source pixels and kept inside the frame.
    /// Moving the normalized crop instead would round its two edges independently, so a fractional crop
    /// could gain or lose a pixel of exported width while being dragged.
    func moved(dx: Double, dy: Double, sourceWidth: Int, sourceHeight: Int) -> Crop {
        let sw = max(1, sourceWidth), sh = max(1, sourceHeight)
        let rect = pixelRect(width: sw, height: sh)
        let w = Int(rect.width), h = Int(rect.height)
        func shift(_ delta: Double, _ size: Int) -> Int { Int((min(1, max(-1, delta)) * Double(size)).rounded()) }
        let px = min(sw - w, max(0, Int(rect.minX) + shift(dx, sw)))
        let py = min(sh - h, max(0, Int(rect.minY) + shift(dy, sh)))
        return Crop(x: Double(px) / Double(sw), y: Double(py) / Double(sh), width: Double(w) / Double(sw), height: Double(h) / Double(sh))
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
        // anchor - w can round to a tiny negative value at the frame edge.
        return Crop(x: max(0, vertical ? anchorX - w / 2 : fromLeft ? anchorX - w : anchorX),
                    y: max(0, horizontal ? anchorY - h / 2 : fromTop ? anchorY - h : anchorY), width: w, height: h)
    }

    /// Source-pixel rectangle, at least one pixel, with each edge rounded to the nearest pixel so
    /// integer crops survive the normalized round trip exactly (CGRect.integral would round outward).
    func pixelRect(width sourceWidth: Int, height sourceHeight: Int) -> CGRect {
        let sw = Double(sourceWidth), sh = Double(sourceHeight)
        let left = min(sw - 1, max(0, (x * sw).rounded())), top = min(sh - 1, max(0, (y * sh).rounded()))
        let right = min(sw, max(left + 1, ((x + width) * sw).rounded()))
        let bottom = min(sh, max(top + 1, ((y + height) * sh).rounded()))
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The crop moved to exactly the source pixels `pixelRect` selects.
    func snappedToPixels(width sourceWidth: Int, height sourceHeight: Int) -> Crop {
        let rect = pixelRect(width: sourceWidth, height: sourceHeight)
        let sw = Double(sourceWidth), sh = Double(sourceHeight)
        return Crop(x: rect.minX / sw, y: rect.minY / sh, width: rect.width / sw, height: rect.height / sh)
    }

    /// Round the longer dimension once and derive its partner. Rounding four
    /// edges independently can give a square two different pixel dimensions.
    func snappedToAspect(_ aspect: Double, width sw: Int, height sh: Int, handle: CropHandle? = nil) -> Crop {
        guard aspect.isFinite, aspect > 0, sw > 0, sh > 0 else { return self }
        let sourceW = Double(sw), sourceH = Double(sh)
        let w: Double, h: Double
        if aspect >= 1 {
            w = min(sourceW, max(1, (width * sourceW).rounded()))
            h = min(sourceH, max(1, (w / aspect).rounded()))
        } else {
            h = min(sourceH, max(1, (height * sourceH).rounded()))
            w = min(sourceW, max(1, (h * aspect).rounded()))
        }
        // Keep the opposite edge fixed on resize, or the center when fitting a preset.
        let ax: Double, ay: Double
        switch handle {
        case .left, .topLeft, .bottomLeft: ax = 1
        case .right, .topRight, .bottomRight: ax = 0
        default: ax = 0.5
        }
        switch handle {
        case .top, .topLeft, .topRight: ay = 1
        case .bottom, .bottomLeft, .bottomRight: ay = 0
        default: ay = 0.5
        }
        let left = ((x + width * ax) * sourceW - w * ax).rounded()
        let top = ((y + height * ay) * sourceH - h * ay).rounded()
        return Crop(x: min(sourceW - w, max(0, left)) / sourceW,
                    y: min(sourceH - h, max(0, top)) / sourceH,
                    width: w / sourceW, height: h / sourceH)
    }

    /// Pixel inputs are integer source coordinates. Linked dimensions round to the nearest pixel.
    func settingPixels(_ field: CropPixelField, value: Int, sourceWidth: Int, sourceHeight: Int, lockedAspect: Double?) -> Crop {
        let sw = max(1, sourceWidth), sh = max(1, sourceHeight)
        // Start from the exact pixels the export uses, so untouched fields keep their values.
        let current = pixelRect(width: sw, height: sh)
        var w = Int(current.width), h = Int(current.height), px = Int(current.minX), py = Int(current.minY)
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
        return Crop(x: max(0, x2 >= x1 ? x1 : x1 - w), y: max(0, y2 >= y1 ? y1 : y1 - h), width: w, height: h)
    }
}
