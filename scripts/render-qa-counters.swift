import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run by generate-test-clips.sh. Each PNG covers the same corner of its matching video frame.
let arguments = CommandLine.arguments
let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
let rate = Int(arguments[2])!, count = Int(arguments[3])!
let width = 124, height = 42
let font = CTFontCreateWithName("Menlo-Bold" as CFString, 14, nil)
let color = CGColor(red: 1, green: 0.79, blue: 0.28, alpha: 1)
let attributes: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
]

guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fatalError("Could not create the counter image canvas")
}

func draw(_ label: String, baseline: CGFloat) {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attributes))
    let textWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
    context.textPosition = CGPoint(x: CGFloat(width - 6) - ceil(textWidth), y: baseline)
    CTLineDraw(line, context)
}

for frame in 0..<count {
    let ms = (frame * 1000 + rate / 2) / rate
    let timecode = String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(timecode, baseline: 26)
    draw(String(frame), baseline: 8)
    let url = directory.appendingPathComponent(String(format: "frame-%03d.png", frame))
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Could not create counter image for frame \(frame)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(url.path)") }
}
