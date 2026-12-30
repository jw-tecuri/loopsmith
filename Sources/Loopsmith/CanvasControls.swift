import SwiftUI
import LoopsmithCore

struct CanvasControls: View {
    @ObservedObject var model: Editor
    @Environment(\.colorScheme) private var colorScheme

    private static let arrowWidth: CGFloat = 24

    private func select(_ canvas: Bool) {
        model.canvasMode = canvas
        model.editingGeometry = true
    }

    var body: some View {
        HStack(spacing: 0) {
            Button { model.editingGeometry.toggle() } label: {
                Text(model.canvasMode ? "Canvas" : "Crop")
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(model.editingGeometry ? Color.white : Color.primary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(model.editingGeometry ? "Editing" : "Preview")
            .buttonHelp(model.editingGeometry ? "Finish editing and preview the result" : "Edit the picture")
            Menu {
                Button("Crop") { select(false) }
                Button("Canvas") { select(true) }
                Divider()
                Button("Canvas Settings…") {
                    select(true)
                    model.canvasOptions = true
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: Self.arrowWidth, height: Self.arrowWidth)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .environment(\.colorScheme, model.editingGeometry ? .dark : colorScheme)
            .frame(width: Self.arrowWidth).frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 14)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel("Editing mode")
            .buttonHelp("Choose Crop, Canvas or Canvas Settings")
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: 6)
            if model.editingGeometry { shape.fill(.blue) }
            else { shape.fill(.quaternary) }
        }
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

/// SwiftUI's Menu fits the bezel to the current label even in a fixed frame.
/// Let AppKit draw the standard pull-down at the width of the mode button.
struct AspectMenu: NSViewRepresentable {
    let preset: CropAspectPreset
    let name: String
    let select: (CropAspectPreset) -> Void

    func makeNSView(context: Context) -> AspectButton { AspectButton() }

    func updateNSView(_ button: AspectButton, context: Context) {
        button.selectPreset = select
        button.isEnabled = context.environment.isEnabled
        button.setAccessibilityLabel("\(name) aspect ratio")
        button.preset = preset
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AspectButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: nsView.intrinsicContentSize)
    }
}

final class AspectButton: NSPopUpButton {
    var selectPreset: ((CropAspectPreset) -> Void)?
    private let labelItem = NSMenuItem()
    private var options: [CropAspectPreset: NSMenuItem] = [:]
    var preset: CropAspectPreset = .free {
        didSet {
            guard preset != oldValue else { return }
            options[oldValue]?.state = .off
            updateLabel()
        }
    }

    init() {
        super.init(frame: .zero, pullsDown: true)
        font = .systemFont(ofSize: 12)
        let main = NSMenu()
        // The first item supplies the title and icon of a native pull-down.
        main.addItem(labelItem)
        addPresets(CropAspectPreset.standardPresets, to: main)
        let iPad = NSMenu(title: "iPad")
        addPresets(CropAspectPreset.iPadPresets, to: iPad)
        main.addItem(withTitle: "iPad", action: nil, keyEquivalent: "").submenu = iPad
        menu = main
        updateLabel()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func addPresets(_ presets: [CropAspectPreset], to menu: NSMenu) {
        for option in presets {
            let item = menu.addItem(withTitle: option.menuLabel, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option
            options[option] = item
        }
    }

    private func updateLabel() {
        options[preset]?.state = .on
        labelItem.title = preset.shortLabel
        let symbol = preset == .free ? "lock.open" : "lock.fill"
        labelItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
        synchronizeTitleAndSelectedItem()
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let option = sender.representedObject as? CropAspectPreset, option != preset else { return }
        selectPreset?(option)
    }
}
