import AppKit
import SwiftUI

enum SidebarSliderLayout {
    static let labelSpacing: CGFloat = 4
    static let height: CGFloat = 25
    static let filterTicks = 7
}

struct DefaultValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let defaultValue: Double
    private var tickX = State<CGFloat?>(initialValue: nil)

    init(value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil, defaultValue: Double) {
        _value = value
        self.range = range
        self.step = step
        self.defaultValue = defaultValue
    }

    @ViewBuilder private var slider: some View {
        if let step {
            Slider(value: $value, in: range, step: step)
        } else {
            TickedSlider(value: $value, range: range, ticks: SidebarSliderLayout.filterTicks)
        }
    }

    var body: some View {
        slider
            .frame(height: SidebarSliderLayout.height)
            .overlay(alignment: .bottom) {
                GeometryReader { track in
                    let marker = Marker(value: defaultValue, range: range, step: step, width: track.size.width)
                    Capsule().fill(.secondary).frame(width: 2, height: 6)
                        .position(x: tickX.wrappedValue ?? 0, y: 7)
                        .opacity(tickX.wrappedValue == nil ? 0 : 1)
                        .task(id: marker) {
                            // Measuring a native knob during insertion can reenter SwiftUI layout.
                            await Task.yield()
                            guard !Task.isCancelled, marker.width > 0 else { return }
                            tickX.wrappedValue = marker.position()
                        }
                }
                .frame(height: 6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    // Match AppKit's rounding and tick spacing without moving the user's slider.
    struct Marker: Equatable {
        let value: Double
        let range: ClosedRange<Double>
        let step: Double?
        let width: CGFloat

        @MainActor func position() -> CGFloat {
            let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                                  target: nil, action: nil)
            slider.numberOfTickMarks = step.map {
                Int(((range.upperBound - range.lowerBound) / $0).rounded()) + 1
            } ?? SidebarSliderLayout.filterTicks
            slider.allowsTickMarkValuesOnly = step != nil
            let rect = NSRect(x: 0, y: 0, width: width, height: slider.intrinsicContentSize.height)
            slider.frame = slider.frame(forAlignmentRect: rect)
            slider.doubleValue = value
            guard let cell = slider.cell as? NSSliderCell else { return width / 2 }
            return cell.knobRect(flipped: slider.isFlipped).midX - slider.alignmentRectInsets.left
        }
    }
}

/// Native tick marks set the knob style without restricting the selectable values.
struct TickedSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let ticks: Int

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.tickMarkPosition = .below
        slider.allowsTickMarkValuesOnly = false
        slider.isContinuous = true
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.value = $value
        if slider.numberOfTickMarks != ticks { slider.numberOfTickMarks = ticks }
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.doubleValue = value
        slider.isEnabled = context.environment.isEnabled
    }

    final class Coordinator: NSObject {
        var value: Binding<Double>
        init(value: Binding<Double>) { self.value = value }
        @MainActor @objc func changed(_ slider: NSSlider) {
            value.wrappedValue = slider.doubleValue
        }
    }
}
