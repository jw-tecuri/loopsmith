import AppKit
import SwiftUI

enum SidebarSliderLayout {
    static let labelSpacing: CGFloat = 4
    static let height: CGFloat = 25
}

struct DefaultValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let defaultValue: Double
    private static let thumbCenterInset = measureThumbInset()
    // Select the property wrapper explicitly. Bare @State can resolve to
    // a macro whose plug-in is missing from the Command Line Tools.
    private typealias SliderState = SwiftUI.State<CGFloat?>
    @SliderState private var thumbInset: CGFloat?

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
            TickedSlider(value: $value, range: range, ticks: 7)
        }
    }

    var body: some View {
        slider
            .frame(height: SidebarSliderLayout.height)
            .overlay(alignment: .bottom) {
                GeometryReader { track in
                    if let inset = thumbInset {
                        let x = Self.tickPosition(value: defaultValue, range: range,
                                                  width: track.size.width, inset: inset)
                        Capsule().fill(.secondary).frame(width: 2, height: 6).position(x: x, y: 7)
                    }
                }
                .frame(height: 6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onAppear {
                // AppKit can trigger another layout pass while measuring the knob.
                // Wait until SwiftUI has finished inserting the slider.
                guard thumbInset == nil else { return }
                DispatchQueue.main.async { thumbInset = Self.thumbCenterInset }
            }
    }

    // SwiftUI lays out the alignment rect. AppKit measures the thumb from the full frame.
    static func measureThumbInset() -> CGFloat {
        let slider = NSSlider(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        slider.numberOfTickMarks = 2
        guard let cell = slider.cell as? NSSliderCell else { return 0 }
        return cell.knobRect(flipped: slider.isFlipped).width / 2 - slider.alignmentRectInsets.left
    }

    static func tickPosition(value: Double, range: ClosedRange<Double>, width: CGFloat, inset: CGFloat) -> CGFloat {
        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return inset + (width - 2 * inset) * fraction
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
