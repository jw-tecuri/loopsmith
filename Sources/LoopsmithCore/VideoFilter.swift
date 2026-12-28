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

        init(_ key: String, _ label: String, _ control: Control) {
            self.key = "input" + key
            self.label = label
            self.control = control
        }
    }

    public struct Kind: Equatable, Sendable {
        public let title: String
        public let name: String
        public let parameters: [Parameter]

        init(_ title: String, _ name: String, _ parameters: [Parameter] = []) {
            self.title = title
            self.name = "CI" + name
            self.parameters = parameters
        }
    }

    public static let groups: [(title: String, filters: [Kind])] = {
        let blur = Parameter("Radius", "Radius (px)", .slider(0...100, 8))
        let intensity = Parameter("Intensity", "Intensity", .slider(0...1, 1))
        let angle = Parameter("Angle", "Angle (°)", .slider(-180...180, 0))
        let screen = [Parameter("Width", "Width (px)", .slider(2...50, 8)), angle,
                      Parameter("Sharpness", "Sharpness", .slider(0...1, 0.7))]
        let photos = ["Chrome", "Fade", "Instant", "Mono", "Noir", "Process", "Tonal", "Transfer"]
        return [
            ("Blur", [
                Kind("Box Blur", "BoxBlur", [blur]),
                Kind("Disc Blur", "DiscBlur", [blur]),
                Kind("Gaussian Blur", "GaussianBlur", [blur]),
                Kind("Median", "MedianFilter")
            ]),
            ("Color Adjust", [
                Kind("Color Controls", "ColorControls", [
                    Parameter("Saturation", "Saturation", .slider(0...2, 1)),
                    Parameter("Brightness", "Brightness", .slider(-1...1, 0)),
                    Parameter("Contrast", "Contrast", .slider(0.25...4, 1))
                ]),
                Kind("Exposure Adjust", "ExposureAdjust", [Parameter("EV", "Exposure (EV)", .slider(-5...5, 0))]),
                Kind("Gamma Adjust", "GammaAdjust", [Parameter("Power", "Gamma", .slider(0.25...4, 1))]),
                Kind("Hue Adjust", "HueAdjust", [angle]),
                Kind("Vibrance", "Vibrance", [Parameter("Amount", "Amount", .slider(-1...1, 0))]),
                Kind("White Point Adjust", "WhitePointAdjust", [Parameter("Color", "White point", .color(RGB(1, 1, 1)))])
            ]),
            ("Color Effect", [
                Kind("Invert", "ColorInvert"),
                Kind("Monochrome", "ColorMonochrome", [
                    Parameter("Color", "Tint", .color(RGB(0.6, 0.45, 0.3))), intensity
                ]),
                Kind("False Color", "FalseColor", [
                    Parameter("Color0", "Shadows", .color(RGB(0.3, 0, 0))),
                    Parameter("Color1", "Highlights", .color(RGB(1, 0.9, 0.8)))
                ]),
                Kind("Sepia Tone", "SepiaTone", [intensity]),
                Kind("Vignette", "VignetteEffect", [
                    Parameter("Radius", "Radius (px)", .slider(0...2000, 150)),
                    Parameter("Intensity", "Intensity", .slider(-1...1, 1)),
                    Parameter("Falloff", "Falloff", .slider(0...1, 0.5))
                ]),
                Kind("Maximum Component", "MaximumComponent"),
                Kind("Minimum Component", "MinimumComponent")
            ]),
            ("Halftone", [
                Kind("CMYK Halftone", "CMYKHalftone", screen + [
                    Parameter("GCR", "Gray replacement", .slider(0...1, 1)),
                    Parameter("UCR", "Undercolor removal", .slider(0...1, 0.5))
                ]),
                Kind("Dot Screen", "DotScreen", screen)
            ]),
            ("Photo Effect", photos.map { Kind($0, "PhotoEffect" + $0) }),
            ("Sharpen", [
                Kind("Sharpen", "SharpenLuminance", [Parameter("Sharpness", "Sharpness", .slider(0...2, 0.4))])
            ]),
            ("Stylize", [Kind("Comic Effect", "ComicEffect"), Kind("Line Overlay", "LineOverlay")])
        ]
    }()

    public let id = UUID()
    public let kind: Kind
    public var enabled = true
    public var values: [String: Double] = [:]
    public var colors: [String: RGB] = [:]

    public init(_ kind: Kind) { self.kind = kind }

    func apply(to image: CIImage) -> CIImage {
        var parameters: [String: Any] = [:]
        for parameter in kind.parameters {
            let key = parameter.key
            switch parameter.control {
            case let .slider(range, initial):
                let value = min(range.upperBound, max(range.lowerBound, values[key] ?? initial))
                parameters[key] = key == kCIInputAngleKey ? value * .pi / 180 : value
            case let .color(initial):
                let rgb = colors[key] ?? initial
                parameters[key] = CIColor(red: rgb.red, green: rgb.green, blue: rgb.blue)
            }
        }
        let bounds = image.extent
        switch kind.name {
        case "CIVignetteEffect", "CICMYKHalftone", "CIDotScreen":
            parameters[kCIInputCenterKey] = CIVector(x: bounds.midX, y: bounds.midY)
        default: break
        }
        let input = kind.name.hasSuffix("Blur") ? image.clampedToExtent() : image
        return input.applyingFilter(kind.name, parameters: parameters).cropped(to: bounds)
    }
}

/// Render at output resolution so spatial effects share the same origin and pixel size.
public struct FilterRender: Equatable, Sendable {
    public static let context = CIContext(options: [.cacheIntermediates: false])
    public static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    public let filters: [VideoFilter]
    public let width, height: Int
    public let crop: Crop

    public init?(filters: [VideoFilter], width: Int, height: Int, crop: Crop) {
        let active = filters.filter(\.enabled)
        guard !active.isEmpty, crop.isValid, (1...ExportSettings.maximumDimension).contains(width),
              (1...ExportSettings.maximumDimension).contains(height) else { return nil }
        self.filters = active
        self.width = width
        self.height = height
        self.crop = crop
    }

    public func render(_ source: CIImage, editingCrop: Bool = false) -> CIImage {
        let bounds = source.extent
        var rect = crop.pixelRect(width: Int(bounds.width), height: Int(bounds.height))
        rect.origin = CGPoint(x: bounds.minX + rect.minX, y: bounds.maxY - rect.maxY)
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        var image = source.cropped(to: rect).transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
        if image.extent != target {
            let scale = target.height / rect.height
            image = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale, kCIInputAspectRatioKey: target.width / rect.width / scale
            ]).cropped(to: target)
        }
        for filter in filters { image = filter.apply(to: image) }
        guard editingCrop else { return image }
        // Outside the selection retain the original picture under the dimmed overlay.
        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / target.width, y: rect.height / target.height)
        return image.clampedToExtent().transformed(by: transform).cropped(to: rect).composited(over: source)
    }
}
