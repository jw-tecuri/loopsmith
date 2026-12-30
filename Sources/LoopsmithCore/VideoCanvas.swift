import Foundation

/// Dimensions and top-left video offset in oriented source pixels. The canvas
/// is a layout only. Rendering never allocates a canvas at source resolution.
public struct VideoCanvas: Equatable, Sendable {
    public struct Background: Equatable, Sendable {
        public let red, green, blue: UInt8
        public init(red: UInt8, green: UInt8, blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public let width, height, x, y: Int
    public var background: Background

    public init(width: Int, height: Int, x: Int = 0, y: Int = 0,
                background: Background = .init(red: 0, green: 0, blue: 0)) {
        self.width = width
        self.height = height
        self.x = x
        self.y = y
        self.background = background
    }

    /// Round size independently of position so a one-pixel move cannot
    /// rescale the video or change filter radii at fractional output scales.
    public func videoRect(cropSize: CGSize, output: CGSize) -> CGRect {
        func interval(_ offset: Int, _ length: CGFloat, _ total: Int, _ pixels: CGFloat) -> (CGFloat, CGFloat) {
            let scale = pixels / max(1, CGFloat(total))
            let size = min(pixels, max(1, (length * scale).rounded()))
            let start = min(pixels - size, max(0, (CGFloat(offset) * scale).rounded()))
            return (start, size)
        }
        let horizontal = interval(x, cropSize.width, width, output.width)
        let vertical = interval(y, cropSize.height, height, output.height)
        return CGRect(x: horizontal.0, y: vertical.0, width: horizontal.1, height: vertical.1)
    }
}
