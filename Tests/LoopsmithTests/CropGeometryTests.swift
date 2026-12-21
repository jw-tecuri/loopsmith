import Testing
import Foundation
@testable import LoopsmithCore

struct CropGeometryTests {
    @Test func lockedDimensionsRoundTogetherAtEveryHandle() {
        for (sw, sh) in [(1920, 1080), (641, 479), (479, 641)] {
            for aspect in CropAspectPreset.allCases.compactMap(\.ratio) + [37.0 / 23] {
                let ratio = aspect * Double(sh) / Double(sw)
                let fitted = Crop(x: 0.13, y: 0.21, width: 0.7, height: 0.55).fitting(ratio: ratio)
                func check(_ crop: Crop, _ handle: CropHandle?) {
                    let result = crop.snappedToAspect(aspect, width: sw, height: sh, handle: handle)
                    let rect = result.pixelRect(width: sw, height: sh)
                    #expect(result.isValid)
                    let w = Int(rect.width), h = Int(rect.height)
                    if aspect >= 1 { #expect(h == Int((Double(w) / aspect).rounded())) }
                    else { #expect(w == Int((Double(h) * aspect).rounded())) }
                }
                check(fitted, nil)
                for handle in CropHandle.allCases {
                    for d in [-0.71, -0.0845, 0.013, 0.62] {
                        check(fitted.resized(handle, dx: d, dy: -d, lockedRatio: ratio), handle)
                    }
                }
                check(Crop.drawn(from: CGPoint(x: 0.824, y: 0.912), to: CGPoint(x: 0.34, y: 0.29),
                                 lockedRatio: ratio), .topLeft)
            }
        }
    }

    @Test func aspectPresetsFitInsideCropWithoutMovingItsCenter() {
        for sourceAspect in [16.0 / 9, 9.0 / 16] {
            for crop in [Crop(), Crop(x: 0.17, y: 0.23, width: 0.61, height: 0.43)] {
                for preset in CropAspectPreset.allCases {
                    let physicalRatio = preset.ratio ?? sourceAspect
                    let fitted = crop.fitting(ratio: physicalRatio / sourceAspect)
                    #expect(fitted.isValid)
                    #expect(abs(fitted.width * sourceAspect / fitted.height - physicalRatio) < 1e-9)
                    #expect(abs(fitted.x + fitted.width / 2 - crop.x - crop.width / 2) < 1e-9)
                    #expect(abs(fitted.y + fitted.height / 2 - crop.y - crop.height / 2) < 1e-9)
                    #expect(fitted.width <= crop.width && fitted.height <= crop.height)
                    #expect(abs(fitted.width - crop.width) < 1e-9 || abs(fitted.height - crop.height) < 1e-9)
                }
            }
        }
        #expect(CropAspectPreset.iPadLandscape.ratio == 2360.0 / 1640)
        #expect(CropAspectPreset.iPadPortrait.ratio == 1640.0 / 2360)
        let original = Crop(x: 0.1, y: 0.2, width: 0.4, height: 0.6)
        #expect(original.fitting(ratio: 0) == original)
        #expect(original.fitting(ratio: .infinity) == original)
    }

    @Test func lockedResizeAndDrawStayValidAtTopLeftEdge() {
        var state: UInt64 = 7
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        for _ in 0..<20_000 {
            let w = 0.05 + random() * 0.9, h = 0.05 + random() * 0.9
            let crop = Crop(x: random() * (1 - w), y: random() * (1 - h), width: w, height: h)
            let ratio = 0.2 + random() * 4
            for handle in [CropHandle.topLeft, .left, .top] {
                let resized = crop.resized(handle, dx: -2, dy: -2, lockedRatio: ratio)
                #expect(resized.isValid, "\(handle) \(crop) ratio \(ratio)")
            }
            let from = CGPoint(x: random(), y: random())
            #expect(Crop.drawn(from: from, to: .zero, lockedRatio: ratio).isValid, "draw from \(from) ratio \(ratio)")
        }
    }

    @Test func integerCropsMapToExactPixelRects() {
        for (sourceWidth, sourceHeight) in [(960, 540), (1920, 1080), (1281, 721), (48, 80)] {
            for value in stride(from: 1, through: sourceWidth - 1, by: 7) {
                let crop = Crop().settingPixels(.width, value: value, sourceWidth: sourceWidth, sourceHeight: sourceHeight, lockedAspect: nil)
                    .settingPixels(.x, value: value / 2, sourceWidth: sourceWidth, sourceHeight: sourceHeight, lockedAspect: nil)
                let rect = crop.pixelRect(width: sourceWidth, height: sourceHeight)
                #expect(rect == CGRect(x: min(value / 2, sourceWidth - value), y: 0, width: value, height: sourceHeight),
                        "\(value) px on \(sourceWidth)")
            }
        }
        #expect(Crop(x: 0.5, y: 0.5, width: 1e-6, height: 1e-6).pixelRect(width: 10, height: 10) == CGRect(x: 5, y: 5, width: 1, height: 1))
        // A dragged, fractional crop: editing Y keeps the width the export actually uses.
        let dragged = Crop(x: 10.4 / 960, y: 0, width: 20.2 / 960, height: 0.5)
        #expect(dragged.pixelRect(width: 960, height: 540).width == 21)
        #expect(dragged.settingPixels(.y, value: 3, sourceWidth: 960, sourceHeight: 540, lockedAspect: nil)
            .pixelRect(width: 960, height: 540) == CGRect(x: 10, y: 3, width: 21, height: 270))
    }

    @Test func snappingKeepsExportedPixelsAndTheirRatio() {
        var state: UInt64 = 11
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        for _ in 0..<20_000 {
            let w = 0.02 + random() * 0.9, h = 0.02 + random() * 0.9
            let dragged = Crop(x: random() * (1 - w), y: random() * (1 - h), width: w, height: h)
            let rect = dragged.pixelRect(width: 1920, height: 1080)
            let snapped = dragged.snappedToPixels(width: 1920, height: 1080)
            #expect(snapped.isValid)
            #expect(snapped.pixelRect(width: 1920, height: 1080) == rect)
            // Locking the snapped crop's own pixel ratio must not move any edge.
            let locked = snapped.fitting(ratio: (rect.width / rect.height) / (1920.0 / 1080))
            #expect(locked.pixelRect(width: 1920, height: 1080) == rect)
        }
    }

    @Test func movingKeepsDimensionsAndClampsToFrame() {
        let crop = Crop(x: 0.2, y: 0.3, width: 0.4, height: 0.5)
        let bottomRight = crop.moved(dx: 10, dy: 10, sourceWidth: 100, sourceHeight: 100)
        #expect(bottomRight == Crop(x: 0.6, y: 0.5, width: 0.4, height: 0.5))
        #expect(crop.moved(dx: -10, dy: -10, sourceWidth: 100, sourceHeight: 100) == Crop(x: 0, y: 0, width: 0.4, height: 0.5))
        // A fractional crop (10.4 px + 20.2 px wide exports 21 px) keeps its exported size at every offset.
        let fractional = Crop(x: 10.4 / 960, y: 0, width: 20.2 / 960, height: 0.5)
        for (offset, left) in [(0.0, 10.0), (0.2, 10), (0.4, 10), (0.7, 11), (1.2, 11), (2.9, 13), (-0.6, 9)] {
            let rect = fractional.moved(dx: offset / 960, dy: 0, sourceWidth: 960, sourceHeight: 10).pixelRect(width: 960, height: 10)
            #expect(rect.width == 21 && rect.minX == left)
        }
    }
    @Test func resizingPreservesOppositeCorner() {
        let crop = Crop(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = crop.resized(.topLeft, dx: 0.1, dy: -0.1)
        #expect(abs(result.x - 0.3) < 1e-9)
        #expect(abs(result.y - 0.1) < 1e-9)
        #expect(abs(result.x + result.width - 0.7) < 1e-9)
        #expect(abs(result.y + result.height - 0.7) < 1e-9)
    }
    @Test func everyHandleStaysInBoundsAndCannotInvert() {
        let crop = Crop(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        for handle in CropHandle.allCases {
            for dx in [-10.0, 10.0] {
                for dy in [-10.0, 10.0] {
                    let result = crop.resized(handle, dx: dx, dy: dy)
                    #expect(result.isValid)
                    #expect(result.width >= 0.009999 && result.height >= 0.009999)
                }
            }
        }
    }

    @Test func pixelFieldsAreExactAndBounded() {
        var crop = Crop()
        crop = crop.settingPixels(.width, value: 640, sourceWidth: 960, sourceHeight: 540, lockedAspect: nil)
        crop = crop.settingPixels(.height, value: 300, sourceWidth: 960, sourceHeight: 540, lockedAspect: nil)
        crop = crop.settingPixels(.x, value: 100, sourceWidth: 960, sourceHeight: 540, lockedAspect: nil)
        crop = crop.settingPixels(.y, value: 50, sourceWidth: 960, sourceHeight: 540, lockedAspect: nil)
        #expect(abs(crop.x * 960 - 100) < 1e-6)
        #expect(abs(crop.y * 540 - 50) < 1e-6)
        #expect(abs(crop.width * 960 - 640) < 1e-6)
        #expect(abs(crop.height * 540 - 300) < 1e-6)
        let moved = crop.settingPixels(.x, value: 10000, sourceWidth: 960, sourceHeight: 540, lockedAspect: nil)
        #expect(abs(moved.x * 960 - 320) < 1e-6)
        #expect(moved.isValid)
        let singlePixel = Crop(x: 959.0 / 960, y: 539.0 / 540, width: 1.0 / 960, height: 1.0 / 540)
        for handle in CropHandle.allCases {
            #expect(singlePixel.resized(handle, dx: -1, dy: -1).isValid)
            #expect(singlePixel.resized(handle, dx: 1, dy: 1).isValid)
        }
    }

    @Test func pixelSizeLockUpdatesOtherDimension() {
        let half = Crop().settingPixels(.width, value: 480, sourceWidth: 960, sourceHeight: 540, lockedAspect: 16.0 / 9)
        #expect(abs(half.width * 960 - 480) < 1e-6)
        #expect(abs(half.height * 540 - 270) < 1e-6)
        let portrait = Crop(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
            .settingPixels(.height, value: 900, sourceWidth: 540, sourceHeight: 960, lockedAspect: 9.0 / 16)
        #expect(portrait.isValid)
        #expect(abs(portrait.width * 540 / (portrait.height * 960) - 9.0 / 16) < 0.002)
    }

    @Test func lockedHandlesAndDrawingPreserveRatioAtFrameEdges() {
        let crop = Crop(x: 0.2, y: 0.2, width: 0.45, height: 0.3)
        for handle in CropHandle.allCases {
            for delta in [-3.0, -0.1, 0.1, 3.0] {
                let result = crop.resized(handle, dx: delta, dy: delta, lockedRatio: 1.5)
                #expect(result.isValid)
                #expect(abs(result.width / result.height - 1.5) < 1e-6)
            }
        }
        let drawn = Crop.drawn(from: CGPoint(x: 0.8, y: 0.8), to: CGPoint(x: 0.1, y: 0.2), lockedRatio: 1.5)
        #expect(drawn.isValid)
        #expect(abs(drawn.width / drawn.height - 1.5) < 1e-6)
    }
}
