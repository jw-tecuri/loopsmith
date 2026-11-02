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
                                    Text(String(format: "%.2f", model.playhead)).gridColumnAlignment(.trailing)
                                    Text("/")
                                    Text(String(format: "%.2f s", info.duration)).gridColumnAlignment(.leading)
                                }
                                GridRow {
                                    Text("\(model.currentFrame)")
                                    Text("/")
                                    Text("\(model.videoFrameCount) frames")
                                }.foregroundStyle(.secondary)
                            }.font(.system(size: 12, design: .monospaced)).frame(width: 165)
                                .help("Source frame numbers; estimated for variable-frame-rate footage.")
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
                    Text(status).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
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
        .onChange(of: model.crop) { _, _ in model.cropChanged() }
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
            PlayerSurface(player: model.player, sourceSize: CGSize(width: info.width, height: info.height),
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
        VStack(alignment: .leading, spacing: 6) {
            trimRow("Start", color: .green, value: $model.start, setIcon: "pin.fill", goIcon: "arrow.left.to.line")
            trimRow("End", color: .red, value: $model.end, setIcon: "pin.fill", goIcon: "arrow.right.to.line")
        }
    }
    func trimRow(_ name: String, color: Color, value: Binding<Double>, setIcon: String, goIcon: String) -> some View {
        let edge: Editor.SelectionEdge = name == "Start" ? .start : .end
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name).font(.system(size: 12)).frame(width: 30, alignment: .leading)
            seconds(value, edge: edge, in: (model.info?.firstFrameTime ?? 0)...(model.info?.duration ?? 0), label: "Selection \(name.lowercased())")
            Button { model.setSelectionEdge(edge) } label: {
                HStack(spacing: 5) {
                    Image(systemName: setIcon).frame(width: 16)
                    Text("Set \(name)").frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 74)
            }.help(name == "End" ? "End the selection at the start of the frame shown; that frame is not exported. At the end of the clip, the last frame is included."
                                 : "Start the selection at the start of the frame shown; it is the first exported frame.")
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
                    .onChange(of: model.cropping) { _, _ in model.pause() }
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
                    .onChange(of: model.linked) { _, value in if value { model.updateWidth() } }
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
                Toggle("Calculate count & delay", isOn: Binding(get: { model.automaticTiming }, set: { model.setAutomaticTiming($0) }))
                    .help("Calculate frames and timing from FPS. Turn off to set the sample count and playback delay independently.")
                if model.automaticTiming {
                    integerControl("Frames per second", value: $model.fps, range: ExportSettings.fpsRange)
                } else {
                    HStack(spacing: 4) {
                        Text("Frames per second").font(.system(size: 12)).fixedSize()
                        Spacer(minLength: 0)
                        TextField("Frames per second", value: .constant(model.settings.requestedFrameRate),
                                  format: .number.precision(.fractionLength(0...2)).grouping(.never))
                            .frame(width: 76).multilineTextAlignment(.trailing).accessibilityLabel("Frames per second")
                        // Hidden stepper only reserves its width, keeping this row aligned with the other timing rows.
                        Stepper("Frames per second", value: .constant(model.fps), in: ExportSettings.fpsRange).labelsHidden().fixedSize()
                            .hidden().accessibilityHidden(true)
                    }.disabled(true)
                        .help("Calculated from frame delay at 100% speed. Frame count changes duration, not FPS. GIF timing may round the encoded rate.")
                }
                integerControl("Frame count", value: Binding(get: { model.automaticTiming ? model.settings.requestedSourceFrameCount : model.manualFrameCount }, set: { model.manualFrameCount = $0 }), range: 1...ExportSettings.maximumFrameCount)
                    .disabled(model.automaticTiming)
                    .help("Source samples spread across the entire selection, before Reverse or Palindrome is applied.")
                integerControl("Frame delay (ms)", value: Binding(get: { model.automaticTiming ? model.automaticFrameDelayMS : model.manualFrameDelayMS }, set: { model.manualFrameDelayMS = $0 }), range: ExportSettings.frameDelayRangeMS)
                    .disabled(model.automaticTiming)
                    .help("Delay per frame at 100% speed. Every format has a \(Int(ExportSettings.minimumFrameDelay * 1000)) ms minimum; GIF delays round to 10 ms; automatic timing distributes rounding across frames.")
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
                VStack(spacing: 4) {
                    HStack {
                        Text("Speed (%)").font(.system(size: 12))
                        Spacer()
                        Text("\(model.speedPercent)%").monospacedDigit()
                    }
                    SpeedSlider(speed: $model.speedPercent).frame(height: 25)
                }
                    .help("100% uses the timing set above. 200% halves each frame’s delay; 50% doubles it. The same frames are exported, except that a final partial frame that would play under \(Int(ExportSettings.minimumFrameDelay * 1000)) ms joins the previous one. FPS and frame delay above show values before Speed is applied. Loop delay is unchanged; source preview stays at normal speed.")
                if model.settingsAreValid {
                    note("\(model.settings.frameCount) frames · \(String(format: "%.2f", model.settings.outputDuration)) s per play")
                    if model.loopType != .normal {
                        note("\(model.loopType.rawValue) on export. Source preview stays forward-only.")
                    }
                } else if model.info != nil {
                    Text("Check the trim range (End after Start), timing, dimensions, loop count, and frame count (up to \(ExportSettings.maximumFrameCount.formatted()) output frames; APNG frames up to \(ExportSettings.maximumAPNGFrameDelay.formatted()) s each).")
                        .font(.system(size: 12)).foregroundStyle(.orange)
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
    func seconds(_ value: Binding<Double>, edge: Editor.SelectionEdge, in range: ClosedRange<Double>, label: String) -> some View {
        // Focus changes send back the displayed value; ignoring exactly that value (same style, so the
        // same tie rounding) keeps frame-exact times from Set Start / Set End intact.
        let style = Self.secondsStyle
        let value = Binding(get: { value.wrappedValue }, set: { new in
            guard new != (try? style.parseStrategy.parse(style.format(value.wrappedValue))) else { return }
            model.cancelSelectionLookup(edge) // a typed time wins over a pending Set Start / Set End for this edge
            value.wrappedValue = min(range.upperBound, max(range.lowerBound, new))
        })
        return TextField(label, value: value, format: style)
            .textFieldStyle(.roundedBorder).frame(width: 62).accessibilityLabel(label)
    }
}

/// Logarithmic speed slider with a tick at each doubling; 100% is centered when the range is
/// symmetric around it (25...400).
struct SpeedSlider: NSViewRepresentable {
    @Binding var speed: Int
    private let range = ExportSettings.speedPercentRange

    func makeCoordinator() -> Coordinator { Coordinator(speed: $speed) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: 0, minValue: log2(Double(range.lowerBound) / 100), maxValue: log2(Double(range.upperBound) / 100),
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = Int(log2(Double(range.upperBound) / Double(range.lowerBound)).rounded()) + 1
        slider.tickMarkPosition = .below
        slider.allowsTickMarkValuesOnly = false
        slider.isContinuous = true
        slider.setAccessibilityLabel("Speed (%)")
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.speed = $speed
        slider.doubleValue = log2(Double(min(range.upperBound, max(range.lowerBound, speed))) / 100)
        slider.isEnabled = context.environment.isEnabled
    }

    final class Coordinator: NSObject {
        var speed: Binding<Int>
        init(speed: Binding<Int>) { self.speed = speed }
        @objc func changed(_ slider: NSSlider) {
            let range = ExportSettings.speedPercentRange
            speed.wrappedValue = min(range.upperBound, max(range.lowerBound, Int((100 * pow(2, slider.doubleValue)).rounded())))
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
                Text("Exported \(model.exportedFormat.rawValue)").font(.system(size: 12)).foregroundStyle(.secondary)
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
