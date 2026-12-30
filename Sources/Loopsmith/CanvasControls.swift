import SwiftUI
import LoopsmithCore

struct CanvasControls: View {
    @ObservedObject var model: Editor

    private func select(_ canvas: Bool) {
        model.canvasMode = canvas
        model.editingGeometry = true
    }

    var body: some View {
        Menu {
            Button("Crop") { select(false) }
            Button("Canvas") { select(true) }
            Divider()
            Button("Canvas Settings…") {
                select(true)
                model.canvasOptions = true
            }
        } label: {
            Text(model.canvasMode ? "Canvas" : "Crop")
                .font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 18)
        } primaryAction: {
            model.editingGeometry.toggle()
        }
        .foregroundStyle(model.editingGeometry ? Color.accentColor : Color.primary)
        .accessibilityValue(model.editingGeometry ? "Editing" : "Preview")
        .buttonHelp(model.editingGeometry ? "Finish editing and preview the result" : "Edit the picture. Use the arrow to choose Crop, Canvas or Canvas Settings.")
        .popover(isPresented: $model.canvasOptions) {
            VStack(alignment: .leading, spacing: 12) {
                ColorPicker("Background", selection: color, supportsOpacity: false)
                Divider()
                Text("Align video").font(.headline)
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    ForEach(0..<3) { row in
                        GridRow {
                            ForEach(0..<3) { column in
                                alignmentButton(row, column)
                            }
                        }
                    }
                }
            }.fixedSize().padding(16)
        }
    }

    private func alignmentButton(_ row: Int, _ column: Int) -> some View {
        let positions: [CanvasLayout.Position] = [.start, .middle, .end]
        let label = ["Top", "Middle", "Bottom"][row] + " " + ["left", "center", "right"][column]
        let selected = model.layout.horizontal == positions[column] && model.layout.vertical == positions[row]
        return Button {
            model.layout.horizontal = positions[column]
            model.layout.vertical = positions[row]
        } label: {
            Image(systemName: ["arrow.up.left", "arrow.up", "arrow.up.right", "arrow.left",
                               "scope", "arrow.right", "arrow.down.left", "arrow.down", "arrow.down.right"][row * 3 + column])
                .frame(width: 18, height: 18).foregroundStyle(selected ? Color.accentColor : Color.primary)
        }.accessibilityLabel(label).buttonHelp(label)
    }

    private var color: Binding<Color> {
        Binding(get: {
            let rgb = model.layout.background
            return Color(.sRGB, red: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255)
        }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            func byte(_ value: CGFloat) -> UInt8 { UInt8(clamping: Int((value * 255).rounded())) }
            model.layout.background = .init(red: byte(rgb.redComponent), green: byte(rgb.greenComponent),
                                            blue: byte(rgb.blueComponent))
        })
    }
}
