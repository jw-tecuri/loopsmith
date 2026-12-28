import SwiftUI
import LoopsmithCore

struct FilterCommands: Commands {
    @ObservedObject var model: Editor

    var body: some Commands {
        CommandMenu("Filters") {
            Button("Show Filters") { model.showingFilters = true }
                .disabled(model.busy || model.info == nil)
            Divider()
            FilterChoices(model: model)
            Divider()
            Button("Remove All Filters") { model.filters.removeAll() }
                .disabled(model.busy || model.filters.isEmpty)
        }
    }
}

private struct FilterChoices: View {
    @ObservedObject var model: Editor

    var body: some View {
        ForEach(VideoFilter.groups, id: \.title) { group in
            Menu(group.title) {
                ForEach(group.filters, id: \.name) { kind in
                    Button(kind.title) { model.addFilter(kind) }
                }
            }
            .disabled(model.busy || model.info == nil)
        }
    }
}

struct FilterControls: View {
    @ObservedObject var model: Editor
    private static let actionPadding: CGFloat = 2.5

    static func rows(for filters: [VideoFilter]) -> [(filter: VideoFilter, title: String)] {
        var counts: [String: Int] = [:]
        return filters.map { filter in
            let kind = filter.kind
            let number = counts[kind.name, default: 0] + 1
            counts[kind.name] = number
            return (filter, number == 1 ? kind.title : "\(kind.title) (\(number))")
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Menu("Add Filter", systemImage: "plus") { FilterChoices(model: model) }
                .padding(.trailing, 14)
            if model.filters.isEmpty {
                ContentUnavailableView("No Filters", systemImage: "camera.filters",
                    description: Text("Add a filter to preview it on the video and apply it to exports."))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Self.rows(for: model.filters), id: \.filter.id) { row in
                                Divider()
                                controls(for: row.filter, title: row.title).id(row.filter.id)
                            }
                        }
                        .padding(.trailing, 14)
                        .padding(.vertical, 4)
                    }
                    .onChange(of: model.filters.count, initial: true) { old, new in
                        if new >= old, let id = model.filters.last?.id { reader.scrollTo(id, anchor: .bottom) }
                    }
                }
                Button("Remove All Filters") { model.filters.removeAll() }
                    .buttonHelp("Remove all filters from the video and export")
                    .padding(.trailing, 14)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.info == nil)
    }

    // Color panels and slider gestures can outlive a row. Resolve the ID at
    // write time so a move or removal never edits the neighboring filter.
    private func controls(for filter: VideoFilter, title: String) -> some View {
        let stack = $model.filters
        let binding = Binding(get: {
            stack.wrappedValue.first { $0.id == filter.id } ?? filter
        }, set: { updated in
            if let index = stack.wrappedValue.firstIndex(where: { $0.id == filter.id }) {
                stack.wrappedValue[index] = updated
            }
        })
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: binding.enabled)
                .font(.system(size: 14, weight: .bold))
                .controlHelp(filter.kind.help)
                .padding(.bottom, Self.actionPadding + (filter.kind.parameters.isEmpty ? 0 : 5))
            ForEach(filter.kind.parameters, id: \.key) { parameter in
                FilterParameterControl(filter: binding, parameter: parameter)
                    .disabled(!filter.enabled)
            }
            HStack(spacing: 8) {
                action("Move up", "chevron.up") { move(filter.id, by: -1) }
                    .disabled(model.filters.first?.id == filter.id)
                action("Move down", "chevron.down") { move(filter.id, by: 1) }
                    .disabled(model.filters.last?.id == filter.id)
                Spacer()
                if !filter.kind.parameters.isEmpty {
                    action("Reset values", "arrow.counterclockwise") {
                        binding.wrappedValue.values.removeAll()
                        binding.wrappedValue.colors.removeAll()
                    }
                }
                action("Remove filter", "trash") { model.filters.removeAll { $0.id == filter.id } }
            }
            .controlSize(.small)
            .padding(.top, Self.actionPadding)
        }
    }

    private func action(_ label: String, _ symbol: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(height: 14)
        }
        .buttonHelp(label)
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let i = model.filters.firstIndex(where: { $0.id == id }),
              model.filters.indices.contains(i + offset) else { return }
        model.filters.swapAt(i, i + offset)
    }
}

private struct FilterParameterControl: View {
    @Binding var filter: VideoFilter
    let parameter: VideoFilter.Parameter

    var body: some View {
        let key = parameter.key
        switch parameter.control {
        case let .slider(range, initial):
            // Round in the binding so a large range never creates thousands of native ticks.
            let value = Binding(get: { filter.values[key] ?? initial }, set: {
                filter.values[key] = parameter.roundedValue($0)
            })
            VStack(spacing: SidebarSliderLayout.labelSpacing) {
                HStack {
                    Text(parameter.label)
                    Spacer()
                    Text(value.wrappedValue, format: .number.precision(.fractionLength(0...parameter.fractionDigits))).monospacedDigit()
                }
                DefaultValueSlider(value: value, range: range, defaultValue: initial)
                    .accessibilityValue(value.wrappedValue.formatted())
                    .accessibilityLabel(parameter.label)
                    .controlHelp("The tick marks the default of \(initial.formatted()).")
            }
            .padding(.bottom, 6)
        case let .color(initial):
            let color = Binding<Color>(get: {
                let rgb = filter.colors[key] ?? initial
                return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
            }, set: { value in
                guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
                filter.colors[key] = VideoFilter.RGB(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
            })
            HStack {
                Text(parameter.label)
                Spacer()
                ColorPicker(parameter.label, selection: color, supportsOpacity: false).labelsHidden()
            }
        }
    }
}
