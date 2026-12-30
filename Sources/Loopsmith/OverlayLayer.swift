import AppKit
import LoopsmithCore
import UniformTypeIdentifiers

enum SidebarTab: Int {
    case export, filters, overlays
}

/// Text is rasterized on an edit, never from a playback or encoding callback.
struct Caption: Equatable {
    var text = "Your text"
    var font = "Helvetica Neue"
    var color = VideoFilter.RGB(1, 1, 1)
    var outline = true
    var shadow = false
    var sticker = false

    func extent(for image: CGImage) -> Double {
        sticker ? 0.26 : min(0.94, Double(max(image.width, image.height)) / 1920)
    }

    @MainActor func raster() -> CGImage? {
        guard text.utf8.count <= 8192 else { return nil }
        let face = NSFontManager.shared.font(withFamily: font, traits: [], weight: 5, size: 144)
            ?? NSFont.systemFont(ofSize: 144, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [
            .font: face, .paragraphStyle: paragraph,
            .foregroundColor: NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
        ]
        if outline {
            attributes[.strokeColor] = NSColor.black
            attributes[.strokeWidth] = -3
        }
        if shadow {
            let effect = NSShadow()
            effect.shadowOffset = CGSize(width: 4, height: -6)
            effect.shadowBlurRadius = 9
            effect.shadowColor = NSColor.black.withAlphaComponent(0.85)
            attributes[.shadow] = effect
        }
        let string = NSAttributedString(string: text, attributes: attributes)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let measure = string.boundingRect(with: CGSize(width: 2048, height: 4096), options: options)
        let w = Int(ceil(measure.width)) + 48, h = Int(ceil(measure.height)) + 48
        guard w <= 2112, h <= 2112,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: FilterRender.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        string.draw(with: CGRect(x: 24, y: 24, width: w - 48, height: h - 48), options: options)
        return context.makeImage()
    }
}

struct OverlayLayer: Identifiable {
    static let scaleRange = 0.05...4.0
    var id = UUID()
    var artwork: VideoOverlay
    var caption: Caption?
    var name: String
    var customStart: Double?
    var customEnd: Double?

    var title: String {
        guard let caption else { return name }
        let title = caption.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Text" : title
    }

    func resolved(start: Double, end: Double) -> VideoOverlay {
        var result = artwork
        result.start = customStart ?? start
        result.end = customEnd ?? end
        return result
    }

    // Count each bitmap once. An edit replaces its old layer, but a duplicate
    // can still own the previous bitmap.
    func fits(in layers: [OverlayLayer], byteLimit: Int) -> Bool {
        Self.availableBytes(in: layers, including: self, byteLimit: byteLimit) >= 0
    }

    static func availableBytes(in layers: [OverlayLayer], including candidate: OverlayLayer? = nil,
                               byteLimit: Int = VideoOverlay.artworkLimit) -> Int {
        var seen = Set<ObjectIdentifier>()
        var remaining = byteLimit
        if let candidate {
            seen.insert(ObjectIdentifier(candidate.artwork.image))
            remaining -= candidate.artwork.artworkBytes
        }
        for layer in layers where layer.id != candidate?.id {
            if seen.insert(ObjectIdentifier(layer.artwork.image)).inserted {
                remaining -= layer.artwork.artworkBytes
            }
        }
        return remaining
    }
}

extension Editor {
    var overlaySnapshots: [VideoOverlay] {
        // The first row is the front layer.
        layers.reversed().map { $0.resolved(start: start, end: selectionEnd) }
    }

    func addCaption(_ caption: Caption = Caption()) {
        guard let image = caption.raster() else { return }
        let art = VideoOverlay(image: image, extent: caption.extent(for: image))
        let layer = OverlayLayer(artwork: art, caption: caption, name: "Text")
        insertLayer(layer)
        if !caption.sticker, selectedLayer == layer.id { captionFocus = layer.id }
    }

    func chooseOverlayImage() {
        let panel = NSOpenPanel()
        // Launch Services may classify .apng as generic data instead of PNG.
        panel.allowedContentTypes = [.image, UTType(filenameExtension: "apng")].compactMap { $0 }
        panel.prompt = "Add Image"
        panel.message = "Animated GIF, PNG and WebP images loop while the layer is visible."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importOverlayImage(url)
    }

    // Keep export and clip replacement unavailable until the chosen image
    // has joined the stack or decoding has failed.
    func importOverlayImage(_ url: URL) {
        guard info != nil, !busy else { return }
        overlayImport = Task {
            do {
                let artwork = try await VideoOverlay.loadImage(url, byteLimit: OverlayLayer.availableBytes(in: layers))
                try Task.checkCancellation()
                overlayImport = nil
                insertLayer(OverlayLayer(artwork: artwork, name: url.lastPathComponent))
            } catch {
                overlayImport = nil
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func insertLayer(_ layer: OverlayLayer) {
        guard info != nil, !busy, fitsArtworkBudget(layer) else { return }
        layers.insert(layer, at: 0)
        selectedLayer = layer.id
        sidebar = .overlays
    }

    func duplicateLayer(_ layer: OverlayLayer) {
        var copy = layer
        copy.id = UUID()
        copy.artwork.center.x += copy.artwork.center.x < 0.9 ? 0.04 : -0.04
        copy.artwork.center.y += copy.artwork.center.y < 0.9 ? 0.04 : -0.04
        insertLayer(copy)
    }

    func removeLayer(_ id: UUID) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        layers.remove(at: i)
        if captionFocus == id { captionFocus = nil }
        if selectedLayer == id { selectedLayer = layers.isEmpty ? nil : layers[min(i, layers.count - 1)].id }
    }

    private func fitsArtworkBudget(_ candidate: OverlayLayer) -> Bool {
        guard candidate.fits(in: layers, byteLimit: VideoOverlay.artworkLimit) else {
            error = VideoOverlay.artworkLimitError.localizedDescription
            return false
        }
        return true
    }

    func updateLayer(_ candidate: OverlayLayer) {
        guard let index = layers.firstIndex(where: { $0.id == candidate.id }) else { return }
        var layer = candidate
        if let caption = candidate.caption, caption != layers[index].caption {
            guard let image = caption.raster() else {
                error = "This text is too large. Try a shorter caption."
                return
            }
            layer.artwork.image = image
            layer.artwork.extent = caption.extent(for: image)
            guard fitsArtworkBudget(layer) else { return }
        }
        layers[index] = layer
    }
}
