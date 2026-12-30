import CoreImage
import Foundation

/// Immutable artwork is shared by the editor, player requests and export jobs.
public struct VideoOverlay: Equatable, Sendable {
    public enum Blend: String, CaseIterable, Sendable {
        case normal = "Normal", darken = "Darken", multiply = "Multiply", burn = "Color Burn"
        case lighten = "Lighten", screen = "Screen", dodge = "Color Dodge", overlay = "Overlay"
        case hardLight = "Hard Light", softLight = "Soft Light", difference = "Difference"
        case exclusion = "Exclusion", hue = "Hue", saturation = "Saturation", color = "Color", luminosity = "Luminosity"
    }

    public var image: CGImage {
        didSet {
            texture = CIImage(cgImage: image)
            animation = nil
        }
    }
    var animation: OverlayAnimation?
    public var hasAnimation: Bool { animation != nil }
    public var animate = true
    public var artworkBytes: Int { animation?.bytes ?? image.bytesPerRow * image.height }
    private var texture: CIImage
    public var enabled = true
    public var center = CGPoint(x: 0.5, y: 0.5)
    /// The longer side at 100%, relative to the shorter side of the output.
    public var extent: Double
    public var scale = 1.0
    public var degrees = 0.0
    public var opacity = 1.0
    public var blend = Blend.normal
    public var start = 0.0
    public var end = Double.greatestFiniteMagnitude
    public var fadeIn = 0.0
    public var fadeOut = 0.0

    public init(image: CGImage, extent: Double = 0.3) {
        self.image = image
        texture = CIImage(cgImage: image)
        self.extent = extent
    }

    // Adding the export offset to Start can round just below a marker.
    public func isActive(at time: Double) -> Bool {
        let sample = time + VideoInfo.roundingSlack
        return enabled && sample >= start && sample < end
    }

    public func alpha(at time: Double) -> Double {
        guard isActive(at: time) else { return 0 }
        let up = fadeIn > 0 ? (time - start) / fadeIn : 1
        let down = fadeOut > 0 ? (end - time) / fadeOut : 1
        return min(1, max(0, opacity)) * max(0, min(1, up, down))
    }

    /// The editor uses top-left coordinates. Core Image uses bottom-left coordinates.
    public func size(in canvas: CGSize) -> CGSize {
        let factor = min(canvas.width, canvas.height) * extent * scale / CGFloat(max(image.width, image.height))
        return CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
    }

    func apply(over background: CIImage, at time: Double) -> CIImage {
        let alpha = alpha(at: time)
        guard alpha > 0 else { return background }
        let bounds = background.extent
        let size = size(in: bounds.size)
        let factor = size.width / CGFloat(image.width)
        guard factor.isFinite, factor > 0, degrees.isFinite, center.x.isFinite, center.y.isFinite else { return background }
        let transform = CGAffineTransform(translationX: bounds.minX + center.x * bounds.width,
                                          y: bounds.maxY - center.y * bounds.height)
            .rotated(by: -degrees * .pi / 180)
            .translatedBy(x: -size.width / 2, y: -size.height / 2)
            .scaledBy(x: factor, y: factor)
        let frame = animate ? animation?.texture(at: time - start) : nil
        var layer = (frame ?? texture).transformed(by: transform)
        if alpha < 1 {
            layer = layer.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
            ])
        }
        if blend == .normal { return layer.composited(over: background).cropped(to: bounds) }
        let name = "CI" + blend.rawValue.replacingOccurrences(of: " ", with: "") + "BlendMode"
        return layer.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: background]).cropped(to: bounds)
    }
}
