import SwiftUI
import LoopsmithCore

struct OverlayControls: View {
    @ObservedObject var model: Editor

    var body: some View {
        VStack(spacing: 10) {
            Menu("Add Overlay", systemImage: "plus") {
                Button("Text") { model.addCaption() }
                Button("Image…") { model.chooseOverlayImage() }
                stickers("Emoji", "😀😂😍😎🥳😮🤔👍👏❤️⭐️🔥🎉🚀💡✅")
                stickers("Shapes", "●■▲◆★♥→➜✓✕")
            }
            .padding(.trailing, 14)
            if model.layers.isEmpty {
                ContentUnavailableView("No Overlays", systemImage: "square.on.square",
                    description: Text("Add text, stickers or images to the video and export."))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(model.layers) { layer in
                                HStack(spacing: 6) {
                                    Toggle("Show layer", isOn: binding(layer).artwork.enabled).labelsHidden()
                                    Button {
                                        model.selectedLayer = layer.id
                                    } label: {
                                        Text(layer.title).lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                                .padding(.horizontal, 5).frame(height: 26)
                                .background(model.selectedLayer == layer.id ? Color.accentColor.opacity(0.25) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .id(layer.id)
                            }
                        }.padding(.trailing, 14)
                    }
                    .frame(height: CGFloat(min(4, model.layers.count)) * 28)
                    .onChange(of: model.layers.map(\.id), initial: true) { scroll(reader) }
                    .onChange(of: model.selectedLayer) { scroll(reader) }
                }
                if let layer = model.layers.first(where: { $0.id == model.selectedLayer }) {
                    HStack {
                        action("Move forward", "chevron.up") { move(layer.id, -1) }
                            .disabled(model.layers.first?.id == layer.id)
                        action("Move backward", "chevron.down") { move(layer.id, 1) }
                            .disabled(model.layers.last?.id == layer.id)
                        Spacer()
                        action("Duplicate", "plus.square.on.square") { model.duplicateLayer(layer) }
                        action("Delete", "trash") { model.removeLayer(layer.id) }
                    }.controlSize(.small).padding(.trailing, 14)
                    Divider().padding(.trailing, 14)
                    OverlayInspector(model: model, layer: binding(layer)).id(layer.id)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.info == nil)
    }

    private func stickers(_ title: String, _ symbols: String) -> some View {
        Menu(title) {
            ForEach(symbols.map(String.init), id: \.self) { symbol in
                Button(symbol) { model.addCaption(Caption(text: symbol, outline: false, sticker: true)) }
            }
        }
    }

    private func scroll(_ reader: ScrollViewProxy) {
        if let id = model.selectedLayer { reader.scrollTo(id) }
    }

    private func binding(_ layer: OverlayLayer) -> Binding<OverlayLayer> {
        Binding(get: { model.layers.first { $0.id == layer.id } ?? layer }, set: { model.updateLayer($0) })
    }

    private func move(_ id: UUID, _ offset: Int) {
        guard let i = model.layers.firstIndex(where: { $0.id == id }),
              model.layers.indices.contains(i + offset) else { return }
        model.layers.swapAt(i, i + offset)
    }

    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(height: 14)
        }.buttonHelp(title)
    }
}

private struct OverlayInspector: View {
    @ObservedObject var model: Editor
    @Binding var layer: OverlayLayer
    @FocusState private var editing: Bool
    private static let fonts = NSFontManager.shared.availableFontFamilies.sorted()

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let caption = Binding($layer.caption) {
                        style(caption).id("caption")
                        Divider()
                    } else if layer.artwork.hasAnimation {
                        Toggle("Animate", isOn: $layer.artwork.animate)
                            .buttonHelp("Loop from the layer’s start. Turn off to show only the first frame.")
                        Divider()
                    }
                    HStack {
                        Text("Position").bold()
                        Spacer()
                        Button("Center") { layer.artwork.center = CGPoint(x: 0.5, y: 0.5) }.controlSize(.small)
                    }
                    Text(model.editingCanvas ? "Finish editing the canvas to move overlays." : model.cropping ? "Finish cropping to move overlays." :
                         "Drag on the video to move. Drag corners to resize or the circle to rotate.")
                        .font(.caption).foregroundStyle(.secondary)
                    slider("Size", $layer.artwork.scale, OverlayLayer.scaleRange, 1, 100, "%")
                    slider("Rotation", $layer.artwork.degrees, -180...180, 0, 1, "°")
                    Divider()
                    Picker("Blend", selection: $layer.artwork.blend) {
                        ForEach(VideoOverlay.Blend.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    slider("Opacity", $layer.artwork.opacity, 0...1, 1, 100, "%")
                    Divider()
                    timing
                    slider("Fade in", $layer.artwork.fadeIn, 0...5, 0, 1000, " ms")
                    slider("Fade out", $layer.artwork.fadeOut, 0...5, 0, 1000, " ms")
                }.padding(.trailing, 14).padding(.vertical, 4)
            }
            .onChange(of: model.captionFocus, initial: true) {
                guard model.captionFocus == layer.id else { return }
                reader.scrollTo("caption", anchor: .top)
                editing = true
                model.captionFocus = nil
            }
        }
    }

    private func style(_ caption: Binding<Caption>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Text", text: caption.text, axis: .vertical).lineLimit(1...4).focused($editing)
            HStack {
                Menu {
                    ForEach(Self.fonts, id: \.self) { family in
                        Button(family) { caption.font.wrappedValue = family }
                    }
                } label: { Text(caption.font.wrappedValue).lineLimit(1) }
                ColorPicker("Color", selection: Binding(get: {
                    let rgb = caption.color.wrappedValue
                    return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
                }, set: { value in
                    guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
                    caption.color.wrappedValue = VideoFilter.RGB(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
                }), supportsOpacity: false).labelsHidden()
            }
            HStack {
                Toggle("Outline", isOn: caption.outline)
                Spacer()
                Toggle("Shadow", isOn: caption.shadow)
            }
        }
    }

    private var timing: some View {
        let art = layer.resolved(start: model.start, end: model.selectionEnd)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Timing").bold()
                Spacer()
                Button("Use selection") {
                    layer.customStart = nil
                    layer.customEnd = nil
                }.disabled(layer.customStart == nil && layer.customEnd == nil)
            }
            OverlayTimingHint(model: model, art: art).font(.caption)
            HStack {
                Button("Set start") { layer.customStart = model.playhead }
                Spacer()
                Text(art.start, format: .number.precision(.fractionLength(3))) + Text(" s")
            }
            HStack {
                Button("Set end") { layer.customEnd = model.info?.frameEnd(at: model.playhead) }
                Spacer()
                Text(art.end, format: .number.precision(.fractionLength(3))) + Text(" s")
            }
        }.controlSize(.small)
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ initial: Double, _ factor: Double, _ suffix: String) -> some View {
        VStack(spacing: SidebarSliderLayout.labelSpacing) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int((value.wrappedValue * factor).rounded()))\(suffix)").monospacedDigit()
            }
            DefaultValueSlider(value: value, range: range, defaultValue: initial)
                .accessibilityLabel(label)
        }
    }
}

/// Observe the playhead here so playback leaves the inspector and fade sliders in place.
private struct OverlayTimingHint: View {
    let model: Editor
    let art: VideoOverlay

    var body: some View {
        if art.start >= art.end {
            Text("End must follow start.").foregroundStyle(.orange)
        } else if art.start >= model.selectionEnd || art.end <= model.start {
            Text("Outside the export selection.").foregroundStyle(.orange)
        } else if art.enabled && !art.isActive(at: model.playhead) {
            Text("Not visible at this frame.").foregroundStyle(.secondary)
        } else {
            Text("Set at the current video frame.").foregroundStyle(.secondary)
        }
    }
}
