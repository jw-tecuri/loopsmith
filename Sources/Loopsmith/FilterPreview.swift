import AVFoundation
import CoreImage
import LoopsmithCore
import os

/// AVFoundation renders on its own queues. Each request gets one consistent
/// snapshot even when several controls change during a single frame.
struct FilterPreview: Equatable, Sendable {
    let render: FilterRender
    let editing: Bool
    let size: CGSize

    @MainActor init?(editor: Editor, info: VideoInfo) {
        // A checkbox edit must not detach the playing item. With every effect
        // bypassed, keep the same composition and apply only crop and scaling.
        guard let render = FilterRender(filters: editor.filters, width: editor.width, height: editor.height,
                                        crop: editor.crop, keepDisabledStack: true,
                                        overlays: editor.overlaySnapshots, canvas: editor.renderCanvas) else { return nil }
        self.render = render
        editing = editor.cropping
        size = editing ? CGSize(width: info.width, height: info.height) : CGSize(width: render.width, height: render.height)
    }
}

// The sample and its pixel buffer are fully populated before publication.
// Only the display layer reads them after they leave the rendering task.
enum OpeningFrame: @unchecked Sendable {
    case image(CGImage)
    case video(CMSampleBuffer)

    static func make(_ frame: CGImage, preview: FilterPreview?, time: Double = 0) -> OpeningFrame? {
        let source = CIImage(cgImage: frame)
        let image = preview.map { $0.render.render(source, editingCrop: $0.editing, time: time) } ?? source
        if let space = frame.colorSpace, let sample = hdrSample(image, space: space) {
            return .video(sample)
        }
        guard preview != nil else { return .image(frame) }
        return FilterRender.context.createCGImage(image, from: image.extent, format: .RGBA8,
                                                  colorSpace: FilterRender.space).map(OpeningFrame.image)
    }

    // A CGImage on an ordinary layer uses different tone mapping from AVPlayerLayer.
    // Present the still as video with the same transfer function instead.
    private static func hdrSample(_ image: CIImage, space: CGColorSpace) -> CMSampleBuffer? {
        let transfer: CFString
        switch space.name {
        case CGColorSpace.itur_2100_PQ: transfer = kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        case CGColorSpace.itur_2100_HLG: transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG
        default: return nil
        }
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, Int(image.extent.width), Int(image.extent.height),
                                  kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, attributes,
                                  &pixelBuffer) == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey,
                              kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        FilterRender.context.render(image, to: pixelBuffer, bounds: image.extent, colorSpace: space)
        return immediateSample(pixelBuffer)
    }

    static func immediateSample(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        guard let format = try? CMVideoFormatDescription(imageBuffer: pixelBuffer),
              let sample = try? CMSampleBuffer(imageBuffer: pixelBuffer, formatDescription: format,
                                               sampleTiming: timing) else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        return sample
    }
}

@MainActor
final class PlaybackFilters {
    private var snapshot: OSAllocatedUnfairLock<FilterPreview>?
    private(set) var composition: AVVideoComposition?
    var current: FilterPreview? { snapshot?.withLock { $0 } }

    func reset() {
        snapshot = nil
        composition = nil
    }

    func updateInPlace(_ next: FilterPreview) -> Bool {
        guard let snapshot, current?.size == next.size else { return false }
        snapshot.withLock { $0 = next }
        return true
    }

    /// Setting a live item's composition back to nil can fail with "Operation Stopped".
    /// Bypass the stack on this item and leave future items on the native path.
    func configure(_ next: FilterPreview?, asset: AVAsset, info: VideoInfo, pausedItem: AVPlayerItem?) {
        guard next != nil || pausedItem != nil else { reset(); return }
        let state = next.map { OSAllocatedUnfairLock(initialState: $0) }
        snapshot = state
        let sourceSize = CGSize(width: info.width, height: info.height)
        let video = AVMutableVideoComposition(asset: asset, applyingCIFiltersWithHandler: { request in
            guard let effect = state?.withLock({ $0 }) else {
                request.finish(with: request.sourceImage, context: FilterRender.context)
                return
            }
            let time = info.nearestFrameStart(request.compositionTime.seconds)
            let image = effect.render.render(request.sourceImage, editingCrop: effect.editing,
                                             sourceSize: sourceSize, time: time)
            request.finish(with: image, context: FilterRender.context)
        })
        // Match sRGB exports on wide-gamut displays. Forcing SDR tags on HDR
        // changes the tone mapping between the first paused frame and playback.
        if !info.isHDR {
            video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            video.colorTransferFunction = kCVImageBufferTransferFunction_sRGB as String
            video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        video.renderSize = next?.size ?? sourceSize
        video.frameDuration = info.time(info.frameInterval)
        composition = next == nil ? nil : video
        pausedItem?.videoComposition = video
    }
}
