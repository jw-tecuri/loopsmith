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
        guard let render = FilterRender(filters: editor.filters, width: editor.width, height: editor.height,
                                        crop: editor.crop) else { return nil }
        self.render = render
        editing = editor.cropping
        size = editing ? CGSize(width: info.width, height: info.height) : CGSize(width: render.width, height: render.height)
    }

    func still(_ frame: CGImage) -> CGImage? {
        let image = render.render(CIImage(cgImage: frame), editingCrop: editing)
        return FilterRender.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: FilterRender.space)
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
            let image = effect.render.render(request.sourceImage, editingCrop: effect.editing, sourceSize: sourceSize)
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
