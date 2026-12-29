import SwiftUI

struct VideoZoom: Equatable {
    private var step = 0
    var scale: CGFloat { min(16, pow(1.25, CGFloat(step))) }
    var canZoomIn: Bool { scale < 16 }
    var canZoomOut: Bool { step > 0 }

    mutating func zoomIn() { if canZoomIn { step += 1 } }
    mutating func zoomOut() { if canZoomOut { step -= 1 } }
}

struct VideoZoomCommands: View {
    @ObservedObject var model: Editor

    var body: some View {
        Button("Zoom In") { model.videoZoom.zoomIn() }
            .keyboardShortcut("+")
            .disabled(model.info == nil || !model.videoZoom.canZoomIn)
        Button("Zoom Out") { model.videoZoom.zoomOut() }
            .keyboardShortcut("-")
            .disabled(!model.videoZoom.canZoomOut)
        Button("Reset Zoom") { model.videoZoom = VideoZoom() }
            .keyboardShortcut("0")
            .disabled(!model.videoZoom.canZoomOut)
    }
}
