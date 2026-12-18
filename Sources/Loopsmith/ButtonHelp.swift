import AppKit
import SwiftUI

extension View {
    /// Apply before .disabled so the cursor follows the button's enabled state.
    func buttonHelp(_ text: String) -> some View {
        modifier(ButtonHelp(text: text, pointingHand: true))
    }

    /// Keep the native cursor on text fields and sliders.
    func controlHelp(_ text: String) -> some View {
        modifier(ButtonHelp(text: text, pointingHand: false))
    }

    /// Draw at window level so nearby controls and the preview cannot clip the tip.
    func buttonHelpOverlay() -> some View {
        overlayPreferenceValue(HelpAnchor.self) { tip in
            if let tip {
                GeometryReader { geometry in
                    let button = geometry[tip.bounds]
                    let width = geometry.size.width
                    Text(tip.text)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .visualEffect { content, proxy in
                            let x = min(max(4, button.midX - proxy.size.width / 2), width - proxy.size.width - 4)
                            let above = button.minY - proxy.size.height - 5
                            return content.offset(x: x, y: above >= 4 ? above : button.maxY + 5)
                        }
                        .frame(maxWidth: 276, alignment: .leading)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct HelpAnchor: PreferenceKey {
    let text: String
    let bounds: Anchor<CGRect>
    static var defaultValue: HelpAnchor? { nil }
    static func reduce(value: inout HelpAnchor?, nextValue: () -> HelpAnchor?) {
        value = nextValue() ?? value
    }
}

private struct ButtonHelp: ViewModifier {
    let text: String
    let pointingHand: Bool
    @Environment(\.isEnabled) private var enabled
    private final class Hover: ObservableObject { @Published var visible = false }
    @StateObject private var hover = Hover()

    @ViewBuilder private func button(_ content: Content) -> some View {
        if #available(macOS 15, *), pointingHand {
            content.pointerStyle(enabled ? .link : nil)
        } else {
            content
        }
    }

    func body(content: Content) -> some View {
        button(content).accessibilityHint(Text(text))
            .overlay(ButtonHover(text: text, pointingHand: pointingHand, visible: $hover.visible).allowsHitTesting(false))
            .anchorPreference(key: HelpAnchor.self, value: .bounds) {
                hover.visible ? HelpAnchor(text: text, bounds: $0) : nil
            }
    }
}

private struct ButtonHover: NSViewRepresentable {
    let text: String
    let pointingHand: Bool
    @Binding var visible: Bool

    func makeNSView(context: Context) -> ButtonHoverView { ButtonHoverView() }

    func updateNSView(_ view: ButtonHoverView, context: Context) {
        view.onVisibility = { visible = $0 }
        view.configure(text: text, enabled: context.environment.isEnabled, pointingHand: pointingHand)
    }

    static func dismantleNSView(_ view: ButtonHoverView, coordinator: ()) {
        view.dismiss()
    }
}

/// Keep hover timing independent of SwiftUI redraws while the playhead advances.
final class ButtonHoverView: NSView {
    private var text = ""
    private var enabled = false
    private var pointingHand = false
    private var pending: Task<Void, Never>?
    var onVisibility: (Bool) -> Void = { _ in }
    private var monitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        var options: NSTrackingArea.Options = [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow]
        if #unavailable(macOS 15) { options.insert(.cursorUpdate) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // macOS 14 has no SwiftUI pointerStyle. The transparent overlay can receive
    // tracking events even though the button underneath wins hit testing.
    override func cursorUpdate(with event: NSEvent) {
        if enabled && pointingHand { NSCursor.pointingHand.set() }
    }

    func configure(text: String, enabled: Bool, pointingHand: Bool = true) {
        guard self.text != text || self.enabled != enabled || self.pointingHand != pointingHand else { return }
        dismiss()
        self.text = text
        self.enabled = enabled
        self.pointingHand = pointingHand
        if #unavailable(macOS 15) { window?.invalidateCursorRects(for: self) }
    }

    override func mouseEntered(with event: NSEvent) {
        guard enabled, pending == nil else { return }
        if #unavailable(macOS 15), pointingHand { NSCursor.pointingHand.set() }
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            self?.dismiss()
            return event
        }
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.onVisibility(true)
        }
    }

    @objc private func windowResignedKey(_ notification: Notification) { dismiss() }

    override func mouseExited(with event: NSEvent) { dismiss() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        dismiss()
        super.viewWillMove(toWindow: newWindow)
    }

    func dismiss() {
        guard let task = pending else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        task.cancel()
        pending = nil
        Task { @MainActor [onVisibility] in onVisibility(false) }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
}
