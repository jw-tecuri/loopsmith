import SwiftUI
import AppKit
import AVFoundation
import WebKit
import UniformTypeIdentifiers
import LoopsmithCore

struct ContentView: View {
    @ObservedObject var model: Editor
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 8) {
                    preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let info = model.info {
                        HStack(spacing: 10) {
                            Button { model.step(-1) } label: { Image(systemName: "backward.end.fill") }.help("Previous frame").accessibilityLabel("Previous frame")
                                .keyboardShortcut(.leftArrow, modifiers: [])
                            Button { model.togglePlayback() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill") }
                                .accessibilityLabel(model.playing ? "Pause" : "Play").help("Play / pause selected range")
                                .keyboardShortcut(.space, modifiers: [])
                            Button { model.step(1) } label: { Image(systemName: "forward.end.fill") }.help("Next frame").accessibilityLabel("Next frame")
                                .keyboardShortcut(.rightArrow, modifiers: [])
                            Timeline(model: model).frame(height: 36)
                            Grid(horizontalSpacing: 5, verticalSpacing: 3) {
                                GridRow {
                                    Text("\(model.currentFrame)").gridColumnAlignment(.trailing)
                                    Text("/")
                                    Text("\(model.videoFrameCount) frames").gridColumnAlignment(.leading)
                                }
                                GridRow {
                                    Text(String(format: "%.2f", model.playhead))
                                    Text("/")
                                    Text(String(format: "%.2f s", info.duration))
                                }.foregroundStyle(.secondary)
                            }.font(.system(size: 12, design: .monospaced)).frame(width: 165)
                                .help("Source frame on screen and its start time. Positions and the selection always land on frames.")
                        }
                    }
                    HStack(alignment: .top, spacing: 12) {
                        trimControls
                        Divider()
                        cropControls
                        Spacer(minLength: 0)
                        Divider()
                        sizeControls
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .controlSize(.small)
                    .padding(.top, 4)
                    .disabled(model.info == nil)
                }.padding(12)
                Divider()
                // Let the scrollbar use the existing outer margin, keeping the
                // controls at their original width and distance from the edge.
                outputControls.frame(width: 222).padding(.leading, 14).padding(.vertical, 14)
            }.disabled(model.busy)
            Divider()
            HStack(spacing: 10) {
                Button("Open Video…", systemImage: "folder") { model.open() }.disabled(model.busy)
                if model.loading { ProgressView().controlSize(.small) }
                Text(model.status).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let status = model.exportStatus {
                    Text(status).font(.system(size: 12)).lineLimit(1)
                        .truncationMode(model.exportOutcome == .stillImage ? .tail : .middle)
                        .help(status)
                }
                if model.exporting {
                    ProgressView(value: model.progress).frame(width: 90)
                    Text("\(Int(model.progress * 100))%").font(.system(size: 12)).monospacedDigit()
                    Button("Cancel") { model.exportTask?.cancel() }
                        .help("Stops after the current frame. While APNG or Automatic GIF is finishing, the cancel takes effect when ImageIO is done.")
                } else {
                    if let url = model.exported {
                        Button("Preview \(model.exportedFormat.rawValue)") { openWindow(id: ExportPreviewWindow.id) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("Export \(model.format.rawValue)…", systemImage: "square.and.arrow.up") { model.export() }
                        .buttonStyle(.borderedProminent).tint(.orange).disabled(!model.canExport)
                }
            }.padding(12)
        }
        .background(WindowTitle(title: model.info?.url.lastPathComponent ?? "Loopsmith"))
        .background(WindowFocusDismissal())
        .onDisappear { model.pause() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard !model.busy, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.load(url) } }
            }
            return true
        }
        .alert("Loopsmith", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
    @ViewBuilder var preview: some View {
        if let info = model.info {
            PlayerSurface(player: model.player, openingFrame: model.openingFrame,
                          loopEnd: info.playbackBoundary(at: model.selectionEnd),
                          sourceSize: CGSize(width: info.width, height: info.height),
                          crop: $model.crop, editing: model.cropping, outputRatio: Double(model.width) / Double(max(1, model.height)),
                          lockedCropRatio: model.normalizedCropRatio, beginCrop: { model.pause() })
                .frame(minHeight: 240).background(.black)
        } else {
            ZStack {
                Color.black.opacity(0.9)
                VStack(spacing: 14) {
                    Image(systemName: "film").font(.system(size: 42)).foregroundStyle(.orange)
                    Text(model.loading ? "Reading video…" : "Open or drop a video file").font(.title3)
                    Button("Choose Video…") { model.open() }.disabled(model.busy)
                }.foregroundStyle(.white)
            }
        }
    }
    var trimControls: some View {
        let duration = model.info?.duration ?? 0
        let lastRaster = model.info.map { $0.rasterTime($0.frameCount - 1) } ?? duration
        let endStyle = Self.endSecondsStyle(duration: duration, lastRasterTime: lastRaster)
        let width = Self.trimSecondsWidth(duration: duration, lastRasterTime: lastRaster, currentEnd: model.endMarker, style: endStyle)
        return VStack(alignment: .leading, spacing: 6) {
            trimRow("Start", color: .green, value: Binding(get: { model.start }, set: { model.setStart($0) }), setIcon: "pin.fill", goIcon: "arrow.left.to.line", width: width)
            trimRow("End", color: .red, value: Binding(get: { model.endMarker }, set: { entered in
                guard let duration = model.info?.duration else { return }
                model.setEnd(Self.endFieldTime(entered, duration: duration, style: endStyle))
            }), setIcon: "pin.fill", goIcon: "arrow.right.to.line", style: endStyle, width: width)
        }
    }
    func trimRow(_ name: String, color: Color, value: Binding<Double>, setIcon: String, goIcon: String,
                 style: FloatingPointFormatStyle<Double> = Self.secondsStyle, width: CGFloat) -> some View {
        let edge: Editor.SelectionEdge = name == "Start" ? .start : .end
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name).font(.system(size: 12)).frame(width: 30, alignment: .leading)
            seconds(value, in: (model.info?.firstFrameTime ?? 0)...(model.info?.duration ?? 0), label: "Selection \(name.lowercased())", style: style, width: width)
            Button { model.setSelectionEdge(edge) } label: {
                HStack(spacing: 5) {
                    Image(systemName: setIcon).frame(width: 16)
                    Text("Set \(name)").frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 74)
            }.help(name == "End" ? "Snap End to the Frame step tick closest to the frame shown."
                                 : "Use the frame shown as the first export frame, up to End.")
            Button { model.seek(value.wrappedValue) } label: {
                HStack(spacing: 5) {
                    Image(systemName: goIcon).frame(width: 16)
                    Text("Go to \(name)").frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 87)
            }.help("Go to selection \(name.lowercased())")
        }.frame(height: 22)
    }
    var cropControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: $model.cropping) { Text("Crop").frame(width: 60) }.toggleStyle(.button)
                    .accessibilityLabel("Edit Crop")
                cropField("X", field: .x)
                cropField("Y", field: .y)
                Button { model.confirmingCropReset = true } label: { Image(systemName: "arrow.counterclockwise") }
                    .accessibilityLabel("Reset crop").help("Reset crop")
                    .alert("Reset crop?", isPresented: $model.confirmingCropReset) {
                        Button("Cancel", role: .cancel) { }
                        Button("Reset Crop", role: .destructive) { model.resetCrop() }
                    } message: {
                        Text("Restore the crop to the full video frame?")
                    }
            }.frame(height: 22)
            HStack(spacing: 8) {
                Menu {
                    ForEach(CropAspectPreset.standardPresets, id: \.self) { preset in
                        cropAspectItem(preset)
                    }
                    Menu("iPad") {
                        ForEach(CropAspectPreset.iPadPresets, id: \.self) { preset in
                            cropAspectItem(preset)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: model.keepCropRatio ? "lock.fill" : "lock.open")
                            .font(.system(size: 9))
                        Text(model.cropAspectPreset.shortLabel).font(.system(size: 12))
                    }
                }.frame(width: 72).accessibilityLabel("Crop aspect ratio")
                    .help("Choose crop proportions, lock the current proportions, or choose Free to resize freely")
                cropField("W", field: .width)
                cropField("H", field: .height)
                Button { model.useCropSizeForOutput() } label: { Image(systemName: "arrow.right") }
                    .accessibilityLabel("Use crop size for output").help("Set output dimensions to the crop’s pixel size (up to \(ExportSettings.maximumDimension) pixels per side)")
            }.frame(height: 22)
        }.textFieldStyle(.roundedBorder)
    }
    func cropAspectItem(_ preset: CropAspectPreset) -> some View {
        Toggle(preset.menuLabel, isOn: Binding(
            get: { preset == model.cropAspectPreset },
            set: { selected in if selected { model.setCropAspect(preset) } }))
    }
    func cropField(_ label: String, field: CropPixelField) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 12)).frame(width: 12)
            TextField("Crop \(label)", value: Binding(get: { model.pixelCrop(field) }, set: { if $0 != model.pixelCrop(field) { model.setPixelCrop(field, $0) } }), format: .number.grouping(.never))
                .frame(width: 54).accessibilityLabel("Crop \(label) in source pixels")
        }
    }
    // Numeric TextFields also call their setter with the unchanged (displayed) value when focus
    // moves; the crop, output, and Start/End setters ignore that so focusing never counts as an edit.
    var sizeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Output").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                HStack(spacing: 6) {
                    TextField("Output width", value: Binding(get: { model.width }, set: { if $0 != model.width { model.width = $0; model.updateWidth() } }), format: .number.grouping(.never)).frame(width: 57)
                    Text("×").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 10)
                    TextField("Output height", value: Binding(get: { model.height }, set: { if $0 != model.height { model.height = $0; model.updateHeight() } }), format: .number.grouping(.never)).frame(width: 57)
                }
            }.frame(height: 22)
            HStack(spacing: 6) {
                Toggle(isOn: $model.linked) {
                    Image(systemName: model.linked ? "lock.fill" : "lock.open").frame(width: 30)
                }.toggleStyle(.button).frame(width: 46, alignment: .trailing).accessibilityLabel("Keep output proportions")
                    .help("Keep output proportions")
                HStack(spacing: 4) {
                    ForEach([320, 480, 640], id: \.self) { width in
                        Button { model.width = width; model.updateWidth() } label: {
                            Text("\(width)").frame(maxWidth: .infinity)
                        }.help("Set output width to \(width) pixels")
                    }
                }.frame(width: 136)
            }.frame(height: 22)
        }.textFieldStyle(.roundedBorder)
    }
    var outputControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                heading("EXPORT SETTINGS")
                Picker("Format", selection: $model.format) {
                    ForEach(OutputFormat.allCases, id: \.self) { format in Text(format.rawValue).tag(format) }
                }
                Divider()
                integerControl("Frame step", value: $model.frameStep, range: 1...model.maximumFrameStep)
                    .help("Export every Nth frame of the source, for uniform motion. Each exported frame lasts N source frames at 100% speed.")
                VStack(spacing: 4) {
                    HStack {
                        Text("Speed (%)").font(.system(size: 12))
                        Spacer()
                        Text("\(model.speedPercent.formatted(.number.precision(.fractionLength(0...1))))%").monospacedDigit()
                    }
                    SpeedSlider(speed: $model.speedPercent).frame(height: 25)
                }
                    .help("100% plays the exported frames at the source's pace. 200% halves each frame’s delay; 50% doubles it. The same frames are exported. Loop delay is unchanged; source preview stays at normal speed.")
                let step = model.frameStep == 1 ? "Every frame" : "Every \(model.frameStep) frames"
                note("\(step) · \(Self.frameTimingReadout(delay: model.settings.playedFrameDelay))")
                if model.settings.framesHeldAtMinimum {
                    let settings = model.settings
                    Text("At this speed frames would last \((settings.nominalFrameDelay * 1000).formatted(.number.precision(.fractionLength(0...1)))) ms, but \(model.format.rawValue) plays at least \(Int((settings.minimumFrameDelay * 1000).rounded())) ms per frame, so the animation plays at \(Int(settings.effectiveSpeedPercent.rounded()))%. Use a larger frame step for a faster result.")
                        .font(.system(size: 12)).foregroundStyle(.orange)
                }
                Divider()
                Picker("Loop type", selection: $model.loopType) {
                    ForEach(LoopType.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                let loopCounts = model.settings.allowedLoopCounts
                integerControl("Loop count", value: $model.loopCount, range: loopCounts)
                    .help("0 = forever; 1 = play once; 2 or more = total number of plays. Automatic GIF supports up to \(ExportSettings.maximumAutomaticGIFLoopCount.formatted()) plays.")
                note(!loopCounts.contains(model.loopCount)
                     ? "Automatic GIF supports up to \(ExportSettings.maximumAutomaticGIFLoopCount.formatted()) plays"
                     : model.loopCount == 0 ? "0 = forever" : model.loopCount == 1 ? "Play once" : "Play \(model.loopCount) times")
                integerControl("Loop delay (ms)", value: $model.loopDelayMS, range: ExportSettings.loopDelayRangeMS)
                    .help("Hold the final output frame before restarting. Also holds the final frame on a single play.")
                if model.settingsAreValid {
                    let settings = model.settings
                    let unit = settings.frameCount == 1 ? "frame" : "frames"
                    note("\(settings.frameCount) \(unit) · \(String(format: "%.2f", settings.outputDuration)) s per play")
                    if let fit = model.selectionFitNote { note(fit) }
                    if model.loopType != .normal {
                        note("\(model.loopType.rawValue) on export. Source preview stays forward-only.")
                    }
                } else if let problem = model.settingsProblem {
                    Text(problem).font(.system(size: 12)).foregroundStyle(.orange)
                }
                Divider()
                switch model.format {
                case .gif:
                    heading("PALETTE")
                    Toggle("Automatic", isOn: Binding(get: { model.colorMode == .automatic },
                                                        set: { model.colorMode = $0 ? .automatic : .custom }))
                        .help("Let macOS choose the GIF palette and frame optimization.")
                    if model.colorMode == .automatic {
                        note("macOS chooses the GIF palette and frame optimization.")
                    } else {
                        paletteControls
                    }
                case .webp:
                    Toggle("Lossless", isOn: $model.webpLossless)
                    if !model.webpLossless {
                        HStack { Text("Quality"); Spacer(); Text("\(Int(model.webpQuality))").monospacedDigit() }
                        Slider(value: $model.webpQuality, in: ExportSettings.webpQualityRange, step: 1).accessibilityLabel("WebP quality")
                    }
                    note(model.webpLossless ? "Full-color lossless compression." : "Full-color compression. Higher quality preserves more detail and usually increases file size.")
                case .apng:
                    heading("PALETTE")
                    Toggle("Reduce colors", isOn: $model.reduceAPNGColors)
                        .help("Use one shared palette for the animation. Reducing colors can reduce file size at the cost of color fidelity.")
                    if model.reduceAPNGColors {
                        paletteControls
                    } else {
                        note("Full-color lossless animation. Files can be substantially larger than GIF or WebP.")
                    }
                }
                note("Silent preview · export has no audio").padding(.top, 8)
            }.textFieldStyle(.roundedBorder).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 14)
        }.disabled(model.info == nil)
    }
    var paletteControls: some View {
        Group {
            Picker("Colors", selection: $model.colors) {
                ForEach(ExportSettings.colorChoices, id: \.self) { Text("\($0)").tag($0) }
            }
            Toggle("Optimize palette", isOn: $model.optimizePalette)
                .help("Choose colors from the selected clip. A shared palette keeps colors consistent between frames.")
            note(model.optimizePalette ? "Chooses colors from the selected time range and cropped area. One palette keeps colors consistent across frames." : "Uses a fixed RGB palette, independent of the video content.")
            Picker("Dithering", selection: $model.dither) {
                ForEach(DitherMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            note(model.dither.explanation)
        }
    }
    static func frameTimingReadout(delay: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let number = FloatingPointFormatStyle<Double>.number.locale(locale)
        let rate = 1 / delay
        if rate < 0.01 {
            return "\(delay.formatted(number.precision(.fractionLength(0...3)))) s per frame"
        }
        let fps = rate.formatted(number.precision(.fractionLength(0...2)))
        let milliseconds = (delay * 1000).formatted(number.precision(.fractionLength(delay < 0.02 ? 0...1 : 0...0)))
        return "\(fps) fps · \(milliseconds) ms per frame"
    }

    /// Secondary 12-point explanation text used throughout the settings panel.
    func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
    }
    func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }
    func integerControl(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        // Typed values are clamped like stepper values, so a field can never hold an out-of-range number.
        let value = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) })
        return HStack(spacing: 4) {
            Text(label).font(.system(size: 12)).fixedSize()
            Spacer(minLength: 0)
            TextField(label, value: value, format: .number.grouping(.never))
                .frame(width: 76).multilineTextAlignment(.trailing).accessibilityLabel(label)
            Stepper(label, value: value, in: range).labelsHidden().fixedSize()
        }
    }
    static let secondsStyle = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...3)).grouping(.never)
    static func endSecondsStyle(duration: Double, lastRasterTime: Double) -> FloatingPointFormatStyle<Double> {
        secondsStyle.format(duration) == secondsStyle.format(lastRasterTime)
            ? secondsStyle.precision(.fractionLength(0...6)) : secondsStyle
    }
    static func endFieldTime(_ entered: Double, duration: Double, style: FloatingPointFormatStyle<Double> = secondsStyle) -> Double {
        let displayedDuration = try? style.parseStrategy.parse(style.format(duration))
        return entered == displayedDuration ? duration : entered
    }
    /// A Start or End field. The editor snaps the entered time.
    static func trimSecondsWidth(duration: Double, lastRasterTime: Double, currentEnd: Double, style: FloatingPointFormatStyle<Double>) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
        let textWidth = [duration, lastRasterTime, currentEnd].map {
            (style.format($0) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return max(62, ceil(textWidth) + 16)
    }
    func seconds(_ value: Binding<Double>, in range: ClosedRange<Double>, label: String, style: FloatingPointFormatStyle<Double>, width: CGFloat) -> some View {
        // Focus changes send back the displayed value; ignoring exactly that value (same style, so the
        // same tie rounding) keeps frame-exact times from Set Start / Set End intact.
        let value = Binding(get: { value.wrappedValue }, set: { new in
            guard new != (try? style.parseStrategy.parse(style.format(value.wrappedValue))) else { return }
            value.wrappedValue = min(range.upperBound, max(range.lowerBound, new))
        })
        return TextField(label, value: value, format: style)
            .textFieldStyle(.roundedBorder).frame(width: width).accessibilityLabel(label)
    }
}

/// Logarithmic speed slider with a tick at each doubling; 100% is centered because the range is
/// symmetric around it (12.5...800).
struct SpeedSlider: NSViewRepresentable {
    @Binding var speed: Double
    private let range = ExportSettings.speedPercentRange

    func makeCoordinator() -> Coordinator { Coordinator(speed: $speed) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: 0, minValue: log2(range.lowerBound / 100), maxValue: log2(range.upperBound / 100),
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = Int(log2(range.upperBound / range.lowerBound).rounded()) + 1
        slider.tickMarkPosition = .below
        slider.allowsTickMarkValuesOnly = false
        slider.isContinuous = true
        slider.setAccessibilityLabel("Speed (%)")
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.speed = $speed
        slider.doubleValue = log2(min(range.upperBound, max(range.lowerBound, speed)) / 100)
        slider.isEnabled = context.environment.isEnabled
    }

    final class Coordinator: NSObject {
        var speed: Binding<Double>
        init(speed: Binding<Double>) { self.speed = speed }
        @objc func changed(_ slider: NSSlider) {
            let range = ExportSettings.speedPercentRange
            // Whole percent from 100% up, tenths below, so the ends land on 12.5% and 800%.
            let value = 100 * pow(2, slider.doubleValue)
            let rounded = value < 100 ? (value * 10).rounded() / 10 : value.rounded()
            speed.wrappedValue = min(range.upperBound, max(range.lowerBound, rounded))
        }
    }
}

struct WindowTitle: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.window?.title = title }
    }
}

/// Clear the field editor before a click reaches another control, without consuming the click.
struct WindowFocusDismissal: NSViewRepresentable {
    func makeNSView(context: Context) -> FocusDismissalView { FocusDismissalView() }
    func updateNSView(_ view: FocusDismissalView, context: Context) {}
}

final class FocusDismissalView: NSView {
    private var monitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let window = self?.window, event.window === window,
                  let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event } // Escape
                window.makeFirstResponder(nil)
                return nil
            }
            guard let content = window.contentView else { return event }
            // hitTest takes a point in the receiver's superview coordinates; the hosting view is flipped and
            // its superview is not, so converting into the content view itself would mirror the point.
            var hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
            while let view = hit {
                if view is NSTextField || view is NSTextView { return event }
                hit = view.superview
            }
            window.makeFirstResponder(nil)
            return event
        }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

/// The latest export, animated, in its own window.
struct ExportPreviewWindow: View {
    static let id = "preview"
    @ObservedObject var model: Editor
    @Environment(\.dismissWindow) private var dismissWindow
    var body: some View {
        VStack {
            if let url = model.exported {
                // A new view per export, so re-exporting to the same path shows the new file.
                AnimationPreview(url: url).id(model.exportSerial).frame(minWidth: 500, minHeight: 400)
                if model.exportOutcome == .stillImage {
                    Text("Saved as a still image. Frame timing and looping were not saved.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text("Exported \(model.exportedFormat.rawValue)").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Button("Done") { dismissWindow(id: Self.id) }.keyboardShortcut(.defaultAction)
        }.padding(20)
        // Never linger without an export: not restored at launch, and closed when a new video loads or
        // a new export starts (a failed or cancelled re-export leaves no preview).
        .background(NonRestorableWindow())
        .onAppear { if model.exported == nil { DispatchQueue.main.async { dismissWindow(id: Self.id) } } }
        .onChange(of: model.exported) { _, url in if url == nil { dismissWindow(id: Self.id) } }
    }
}

/// Excludes the hosting window from state restoration.
struct NonRestorableWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowHook() }
    func updateNSView(_ view: NSView, context: Context) {}
    final class WindowHook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isRestorable = false
        }
    }
}

struct AnimationPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: Coordinator.scheme)
        return WKWebView(frame: .zero, configuration: configuration)
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.fileURL != url else { return }
        context.coordinator.fileURL = url
        // A fresh path per load keeps WebKit from reusing a cached earlier export.
        view.loadHTMLString("<html><head><meta name='viewport' content='width=device-width, initial-scale=1'></head><body style='margin:0;background:#181818;display:flex;align-items:center;justify-content:center;height:100vh'><img style='max-width:100%;max-height:100%;object-fit:contain' src='\(Coordinator.scheme):///\(UUID().uuidString)'></body></html>", baseURL: nil)
    }

    /// Serves the export from the app process (memory-mapped), so WebKit's sandboxed content
    /// process needs no file access and file names need no HTML/URL escaping.
    final class Coordinator: NSObject, WKURLSchemeHandler {
        static let scheme = "loopsmith-preview"
        var fileURL: URL?
        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let fileURL, let requestURL = task.request.url,
                  let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                task.didFailWithError(URLError(.fileDoesNotExist)); return
            }
            let mime = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            task.didReceive(URLResponse(url: requestURL, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }
}
