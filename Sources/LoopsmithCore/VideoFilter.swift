import CoreImage
import Foundation

/// A value snapshot can travel with an export or a composition request.
/// Never share mutable CIFilter instances between frames.
public struct VideoFilter: Identifiable, Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public let red, green, blue: Double
        public init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public enum Control: Equatable, Sendable {
        case slider(ClosedRange<Double>, Double)
        case color(RGB)
    }

    public struct Parameter: Equatable, Sendable {
        public let key, label: String
        public let control: Control
        public let fractionDigits: Int

        public func roundedValue(_ value: Double) -> Double {
            let precision = pow(10.0, Double(fractionDigits))
            let rounded = (value * precision).rounded() / precision
            return rounded == 0 ? 0 : rounded // Avoid displaying negative zero.
        }

        init(_ key: String, _ label: String, _ control: Control, digits: Int = 2) {
            self.fractionDigits = digits
            self.key = "input" + key
            self.label = label
            self.control = control
        }
    }

    public struct Kind: Equatable, Sendable {
        public let title: String
        public let name: String
        public let help: String
        public let parameters: [Parameter]
        let centered: Bool
        let clampEdges: Bool

        init(_ title: String, _ name: String, _ help: String, _ parameters: [Parameter] = [],
             centered: Bool = false, clampEdges: Bool = false) {
            self.help = help
            self.centered = centered
            self.clampEdges = clampEdges
            self.title = title
            self.name = "CI" + name
            self.parameters = parameters
        }
    }

    public let id = UUID()
    public let kind: Kind
    public var enabled = true
    public var values: [String: Double] = [:]
    public var colors: [String: RGB] = [:]

    public init(_ kind: Kind) { self.kind = kind }

    func apply(to image: CIImage) -> CIImage {
        let bounds = image.extent
        let input = kind.clampEdges ? image.clampedToExtent() : image
        let output = input.applyingFilter(kind.name, parameters: inputs(in: bounds)).cropped(to: bounds)
        // Both effects draw on transparency. Make the background opaque
        // before any downstream filter, player or encoder consumes the result.
        let background: CIColor
        switch kind.name {
        case "CILineOverlay": background = .white
        case "CIEdgeWork": background = .black
        default: return output
        }
        return output.composited(over: CIImage(color: background).cropped(to: bounds))
    }

    /// Convert editor units to Core Image inputs after cropping and scaling.
    func inputs(in bounds: CGRect) -> [String: Any] {
        var parameters: [String: Any] = [:]
        if kind.centered {
            parameters[kCIInputCenterKey] = CIVector(x: bounds.midX, y: bounds.midY)
        }
        var neutral = CGPoint(x: 6500, y: 0)
        for parameter in kind.parameters {
            let key = parameter.key
            switch parameter.control {
            case let .slider(range, initial):
                let value = min(range.upperBound, max(range.lowerBound, values[key] ?? initial))
                switch key {
                case kCIInputAngleKey, "inputRotation": parameters[key] = value * .pi / 180
                case "inputBoxRadius":
                    // Box Blur uses the odd kernel width, including the center pixel.
                    parameters[kCIInputRadiusKey] = 2 * value + 1
                case "inputRadiusPercent":
                    parameters[kCIInputRadiusKey] = min(bounds.width, bounds.height) * (value / 100)
                case "inputTemperature": neutral.x = value
                case "inputTint": neutral.y = value
                case "inputPoint1": parameters[key] = CIVector(x: 0.25, y: value)
                case "inputPoint2": parameters[key] = CIVector(x: 0.5, y: value)
                case "inputPoint3": parameters[key] = CIVector(x: 0.75, y: value)
                default: parameters[key] = value
                }
            case let .color(initial):
                let rgb = colors[key] ?? initial
                parameters[key] = CIColor(red: rgb.red, green: rgb.green, blue: rgb.blue)
            }
        }
        if kind.name == "CITemperatureAndTint" {
            parameters["inputNeutral"] = CIVector(cgPoint: neutral)
        }
        return parameters
    }
}

/// Render at output resolution so spatial effects share the same origin and pixel size.
public struct FilterRender: Equatable, Sendable {
    public static let context = CIContext(options: [.cacheIntermediates: false])
    public static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    public let filters: [VideoFilter]
    public let width, height: Int
    public let crop: Crop
    public let canvas: VideoCanvas?
    public let overlays: [VideoOverlay]

    public init?(filters: [VideoFilter], width: Int, height: Int, crop: Crop,
                 keepDisabledStack: Bool = false, overlays: [VideoOverlay] = [], canvas: VideoCanvas? = nil) {
        let active = filters.filter(\.enabled)
        let layers = overlays.filter(\.enabled)
        guard canvas != nil || !active.isEmpty || !layers.isEmpty || (keepDisabledStack && (!filters.isEmpty || !overlays.isEmpty)),
              crop.isValid, (1...ExportSettings.maximumDimension).contains(width),
              (1...ExportSettings.maximumDimension).contains(height) else { return nil }
        self.filters = active
        self.overlays = layers
        self.width = width
        self.height = height
        self.crop = crop
        self.canvas = canvas
    }

    public func render(_ input: CIImage, editingCrop: Bool = false, sourceSize: CGSize? = nil, time: Double = 0) -> CIImage {
        // AVFoundation can supply an unbounded image. CGRect.infinite has finite
        // components too large for Int, so checking isFinite alone isn't enough.
        let extent = input.extent
        let source: CIImage
        if extent.isInfinite {
            let size = sourceSize ?? CGSize(width: width, height: height)
            source = input.cropped(to: CGRect(origin: .zero, size: size))
        } else if let size = sourceSize, size != extent.size, !extent.isEmpty,
                  size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite {
            // The player can supply coded pixels for anamorphic video. Match
            // the generator's display pixels before rounding crop/canvas edges.
            source = input.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
                .transformed(by: .init(scaleX: size.width / extent.width, y: size.height / extent.height))
                .cropped(to: CGRect(origin: .zero, size: size))
        } else {
            source = input
        }
        let bounds = source.extent
        guard let sourceWidth = Int(exactly: bounds.width.rounded(.down)), sourceWidth > 0,
              let sourceHeight = Int(exactly: bounds.height.rounded(.down)), sourceHeight > 0 else { return source }
        var rect = crop.pixelRect(width: sourceWidth, height: sourceHeight)
        rect.origin = CGPoint(x: bounds.minX + rect.minX, y: bounds.maxY - rect.maxY)
        let output = CGRect(x: 0, y: 0, width: width, height: height)
        var video = canvas?.videoRect(cropSize: rect.size, output: output.size) ?? output
        video.origin.y = output.height - video.maxY
        let target = CGRect(origin: .zero, size: video.size)
        var image = source.cropped(to: rect).transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
        if image.extent != target {
            let scale = target.height / rect.height
            image = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale, kCIInputAspectRatioKey: target.width / rect.width / scale
            ]).cropped(to: target)
        }
        for filter in filters { image = filter.apply(to: image) }
        if let color = canvas?.background {
            let rgb = CGColor(colorSpace: Self.space, components: [CGFloat(color.red) / 255,
                CGFloat(color.green) / 255, CGFloat(color.blue) / 255, 1])!
            let background = CIImage(color: CIColor(cgColor: rgb)).cropped(to: output)
            image = image.transformed(by: .init(translationX: video.minX, y: video.minY))
                .composited(over: background)
        }
        for layer in overlays { image = layer.apply(over: image, at: time) }
        guard editingCrop else { return image }
        // Outside the selection retain the original picture under the dimmed overlay.
        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / target.width, y: rect.height / target.height)
        image = image.cropped(to: video).transformed(by: .init(translationX: -video.minX, y: -video.minY))
        return image.clampedToExtent().transformed(by: transform).cropped(to: rect).composited(over: source)
    }
}
