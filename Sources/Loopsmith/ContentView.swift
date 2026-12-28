import SwiftUI
import AppKit
import AVFoundation
import WebKit
import UniformTypeIdentifiers
import LoopsmithCore

extension DitherMethod {
    var strengthLabel: String {
        switch self {
        case .none: "Disabled"
        case .bayer5: "Almost imperceptible"
        case .bayer4: "Very subtle"
        case .bayer3: "Subtle"
        case .bayer2: "Moderate"
        case .bayer1: "Strong"
        case .bayer0: "Very strong"
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: Editor
    private var webpThumbInset = State<CGFloat?>(initialValue: nil)
    @Environment(\.openWindow) private var openWindow

    init(model: Editor) {
        self.model = model
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 8) {
                    preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if model.info != nil {
                        Timeline(model: model).id(model.clipID).frame(maxWidth: .infinity).frame(height: 36)
                            .zIndex(1) // Keep the marker readout above the video surface.
                    }
                    HStack(spacing: 5) {
                        playbackControls.controlSize(.small).frame(maxWidth: .infinity)
                        Divider()
                        cropControls
                        cropActions
                        Divider()
                        sizeControls
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                    .disabled(model.info == nil)
                }.padding(12)
                Divider()
                // Let the scrollbar use the existing outer margin, keeping the
                // controls at their original width and distance from the edge.
                VStack(spacing: 12) {
                    Picker("Sidebar", selection: $model.showingFilters) {
                        Text("Export").tag(false)
                        Text(model.filters.isEmpty ? "Filters" : "Filters (\(model.filters.count))").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).padding(.trailing, 14)
                    if model.showingFilters {
                        FilterControls(model: model)
                    } else {
                        outputControls
                    }
                }.frame(width: 222).padding(.leading, 14).padding(.vertical, 14)
            }.disabled(model.busy)
            Divider()
            HStack(spacing: 10) {
                Button("Open Video…", systemImage: "folder") { model.open() }.buttonHelp("Open a video (⌘O)").disabled(model.busy)
                if model.loading { ProgressView().controlSize(.small) }
                Text(model.status).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let status = model.exportStatus {
                    Text(status).font(.system(size: 12)).lineLimit(1)
                        .truncationMode(model.exportOutcome == .stillImage ? .tail : .middle)
                        .controlHelp(status)
                }
                if model.exporting {
                    ProgressView(value: model.progress).frame(width: 90)
                    Text("\(Int(model.progress * 100))%").font(.system(size: 12)).monospacedDigit()
                    Button("Cancel") { model.exportTask?.cancel() }
                        .buttonHelp("Stops between frames. If macOS is finalizing an Automatic GIF, cancellation waits for that step to finish.")
                } else {
                    if let url = model.exported {
                        Button("Preview \(model.exportedFormat.rawValue)") { openWindow(id: ExportPreviewWindow.id) }
                            .buttonHelp("Preview the exported file")
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .buttonHelp("Reveal the exported file in Finder")
                    }
                    Button("Export \(model.format.rawValue)…", systemImage: "square.and.arrow.up") { model.export() }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        .buttonHelp("Export the selected range as \(model.format.rawValue)").disabled(!model.canExport)
                }
            }.padding(12)
        }
        .buttonHelpOverlay()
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
            PlayerSurface(player: model.player, openingFrame: model.playing ? model.openingFrame : nil,
                          sourceSize: CGSize(width: info.width, height: info.height),
                          crop: $model.crop, editing: model.cropping, previewIncludesCrop: model.previewIncludesCrop,
                          outputRatio: Double(model.width) / Double(max(1, model.height)),
                          lockedCropAspect: model.keepCropRatio ? model.cropAspect : nil)
                .frame(minHeight: 240).background(.black)
        } else {
            ZStack {
                Color.black.opacity(0.9)
                VStack(spacing: 14) {
                    Image(systemName: "film").font(.system(size: 42)).foregroundStyle(.orange)
                    Text(model.loading ? "Reading video…" : "Open or drop a video file").font(.title3)
                    Button("Choose Video…") { model.open() }.buttonHelp("Open a video (⌘O)").disabled(model.busy)
                }.foregroundStyle(.white)
            }
        }
    }
    var playbackControls: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let spacing: CGFloat = 5
                let groupGap: CGFloat = 6
                let gaps = 6 * spacing + 2 * groupGap
                let side = min(44, max(22, (geometry.size.width - gaps) / 7.5))
                HStack(spacing: spacing) {
                    setMarkerButton(.start, side: side)
                    playbackButton("Go to Start", side: side, icon: "arrow.left.to.line") { model.seek(model.start) }
                        .padding(.trailing, groupGap)
                    playbackButton("Previous frame", side: side, icon: "backward.end.fill", help: "Previous frame (←)") { model.step(-1) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    playbackButton(model.playing ? "Pause" : "Play", side: side, icon: model.playing ? "pause.fill" : "play.fill",
                                   wide: true, help: model.playing ? "Pause (Space)" : "Play from current frame (Space)") { model.togglePlayback() }
                        .keyboardShortcut(.space, modifiers: [])
                    playbackButton("Next frame", side: side, icon: "forward.end.fill", help: "Next frame (→)") { model.step(1) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    playbackButton("Go to End", side: side, icon: "arrow.right.to.line") { model.seek(model.endMarker) }
                        .padding(.leading, groupGap)
                    setMarkerButton(.end, side: side)
                }
                .buttonStyle(PlaybackButtonStyle(side: side))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(height: 44)
            PositionReadout(model: model)
        }
    }

    private struct PositionReadout: View {
        @ObservedObject var model: Editor

        var body: some View {
            if let position = model.selectionPosition {
                let current = position.frame, total = position.count
                let seconds = String(format: "%.2f", position.seconds)
                let duration = String(format: "%.2f", position.duration)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text("\(current) / \(total) frames")
                        Text("\(seconds) / \(duration) s").foregroundStyle(.secondary)
                    }
                    // Scale both values together so neither half truncates first.
                    let frames = "\(current)/\(total) f"
                    let time = Text("\(seconds)/\(duration) s").foregroundStyle(.secondary)
                    Text("\(frames)  \(time)").minimumScaleFactor(0.7)
                }
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .frame(height: 15)
                .controlHelp("Source frames and time relative to Start. Negative values are before Start. Totals cover the selection before export settings.")
            }
        }
    }

    private func setMarkerButton(_ edge: Editor.SelectionEdge, side: CGFloat) -> some View {
        let title = edge == .start ? "Set Start" : "Set End"
        let color: Color = edge == .start ? .green : .red
        return Button { model.setSelectionEdge(edge) } label: {
            VStack(spacing: 0) {
                Text(edge == .start ? "S" : "E")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 16)
                    .background(color, in: RoundedRectangle(cornerRadius: 4))
                Rectangle().fill(color).frame(width: 2.5, height: 7)
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel(title)
        .buttonHelp(title)
    }

    private func playbackButton(_ title: String, side: CGFloat, icon: String, wide: Bool = false, help: String? = nil,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
        }
        .frame(width: wide ? side * 1.5 : side, height: side)
        .accessibilityLabel(title)
        .buttonHelp(help ?? title)
    }

    private struct PlaybackButtonStyle: ButtonStyle {
        let side: CGFloat
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: side / 5, style: .continuous)
            configuration.label
                .fixedSize()
                .scaleEffect(max(0.75, side / 44))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.primary.opacity(configuration.isPressed ? 0.18 : 0.065), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.1)))
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.4)
        }
    }

    // Keep the crop fields, actions and output controls aligned across both rows.
    private static let controlRowHeight: CGFloat = 26
    private static let controlRowSpacing: CGFloat = 6
    private static let pixelFieldWidth: CGFloat = 57
    private static let buttonLabelHeight: CGFloat = 18

    private var cropControls: some View {
        let menuWidth: CGFloat = 84
        return VStack(alignment: .leading, spacing: Self.controlRowSpacing) {
            HStack(spacing: 6) {
                Toggle(isOn: $model.cropping) {
                    Text("Crop").frame(maxWidth: .infinity, minHeight: Self.buttonLabelHeight)
                }.toggleStyle(.button).frame(width: menuWidth)
                    .accessibilityLabel("Edit Crop")
                    .buttonHelp(model.cropping ? "Show the cropped preview" : "Edit the crop rectangle")
                cropField("X", field: .x)
                cropField("Y", field: .y)
            }.frame(height: Self.controlRowHeight)
            HStack(spacing: 6) {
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
                }.frame(width: menuWidth).accessibilityLabel("Crop aspect ratio")
                    .buttonHelp("Choose crop proportions, lock the current proportions, or choose Free to resize freely")
                cropField("W", field: .width)
                cropField("H", field: .height)
            }.frame(height: Self.controlRowHeight)
        }.textFieldStyle(.roundedBorder)
    }

    private var cropActions: some View {
        // Match icon widths and let the native button padding determine the column width.
        let iconWidth: CGFloat = 15
        return VStack(spacing: Self.controlRowSpacing) {
            Button { model.confirmingCropReset = true } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: iconWidth, height: Self.buttonLabelHeight)
            }.frame(height: Self.controlRowHeight)
                .accessibilityLabel("Reset crop").buttonHelp("Reset crop")
                .alert("Reset crop?", isPresented: $model.confirmingCropReset) {
                    Button("Cancel", role: .cancel) { }
                    Button("Reset Crop", role: .destructive) { model.resetCrop() }
                } message: {
                    Text("Restore the crop to the full video frame?")
                }
            Button { model.useCropSizeForOutput() } label: {
                Image(systemName: "arrow.right").frame(width: iconWidth, height: Self.buttonLabelHeight)
            }.frame(height: Self.controlRowHeight)
                .accessibilityLabel("Use crop size for output").buttonHelp("Set output dimensions to the crop’s pixel size (up to \(ExportSettings.maximumDimension) pixels per side)")
        }
    }

    private func cropAspectItem(_ preset: CropAspectPreset) -> some View {
        Toggle(preset.menuLabel, isOn: Binding(
            get: { preset == model.cropAspectPreset },
            set: { selected in if selected { model.setCropAspect(preset) } }))
    }
    private func cropField(_ label: String, field: CropPixelField) -> some View {
        let title = "Crop \(label) in source pixels"
        let help = "\(title). Editing this value turns on Crop."
        let value = Binding(get: { model.pixelCrop(field) }, set: {
            if $0 != model.pixelCrop(field) { model.setPixelCrop(field, $0) }
        })
        return HStack(spacing: 2) {
            Text(label).font(.system(size: 12)).frame(width: 11)
            TextField(title, value: value, format: .number.grouping(.never))
                .frame(width: Self.pixelFieldWidth).multilineTextAlignment(.trailing).accessibilityLabel(title).controlHelp(help)
            Stepper(title,
                    onIncrement: model.canStepCrop(field, by: 1) ? { value.wrappedValue += 1 } : nil,
                    onDecrement: model.canStepCrop(field, by: -1) ? { value.wrappedValue -= 1 } : nil)
                .labelsHidden().fixedSize().buttonHelp(help)
        }
    }
    // Numeric TextFields also call their setter with the unchanged (displayed) value when focus
    // moves; the crop and output setters ignore that so focusing never counts as an edit.
    private var sizeControls: some View {
        let labelWidth: CGFloat = 42
        return VStack(alignment: .leading, spacing: Self.controlRowSpacing) {
            HStack(spacing: 6) {
                Text("Output").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: labelWidth, alignment: .trailing)
                HStack(spacing: 6) {
                    TextField("Output width", value: Binding(get: { model.width }, set: { if $0 != model.width { model.width = $0; model.updateWidth() } }), format: .number.grouping(.never)).frame(width: Self.pixelFieldWidth)
                    Text("×").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 10)
                    TextField("Output height", value: Binding(get: { model.height }, set: { if $0 != model.height { model.height = $0; model.updateHeight() } }), format: .number.grouping(.never)).frame(width: Self.pixelFieldWidth)
                }.multilineTextAlignment(.trailing).controlHelp("Output width and height in pixels. Lock proportions to follow the crop.")
            }.frame(height: Self.controlRowHeight)
            HStack(spacing: 6) {
                Toggle(isOn: $model.linked) {
                    Image(systemName: model.linked ? "lock.fill" : "lock.open").frame(maxWidth: .infinity, minHeight: Self.buttonLabelHeight)
                }.toggleStyle(.button).frame(width: labelWidth, alignment: .trailing).accessibilityLabel("Keep output proportions")
                    .buttonHelp(model.linked ? "Unlock output proportions" : "Keep output proportions")
                HStack(spacing: 3) {
                    ForEach([320, 480, 640], id: \.self) { width in
                        Button { model.width = width; model.updateWidth() } label: {
                            Text("\(width)").frame(maxWidth: .infinity, minHeight: Self.buttonLabelHeight)
                        }.buttonHelp("Set output width to \(width) pixels")
                    }
                }.frame(width: 136)
            }.frame(height: Self.controlRowHeight)
        }.textFieldStyle(.roundedBorder)
    }
    private func pickerOption<Value: Hashable>(_ value: Value, defaultValue: Value, title: String) -> some View {
        let isDefault = value == defaultValue
        return Text(isDefault ? "\(title)  ☆" : title)
            .accessibilityLabel(isDefault ? "\(title), default" : title)
            .tag(value)
    }

    var outputControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Format", selection: $model.format) {
                    ForEach(OutputFormat.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .buttonHelp("Choose the file format for the exported animation.")
                Toggle("Grayscale", isOn: $model.grayscale)
                    .buttonHelp("Convert to grayscale after filters. This affects the export only.")
                Divider()
                integerControl("Frame step", value: $model.frameStep, range: 1...model.maximumFrameStep,
                               help: "Export every Nth frame of the source, for uniform motion. Each exported frame lasts N source frames at 100% speed.")
                VStack(spacing: 4) {
                    HStack {
                        Text("Speed (%)").font(.system(size: 12))
                        Spacer()
                        Text("\(model.speedPercent.formatted(.number.precision(.fractionLength(0...1))))%").monospacedDigit()
                    }
                    SpeedSlider(speed: $model.speedPercent).frame(height: 25)
                }
                .controlHelp("At 100% the export plays at source speed. At 200% each frame lasts half as long. At 50% it lasts twice as long. The frame selection, loop delay, and preview speed stay the same.")
                let step = model.frameStep == 1 ? "Every frame" : "Every \(model.frameStep) frames"
                note("\(step) · \(Self.frameTimingReadout(delay: model.settings.playedFrameDelay))")
                if model.settings.framesHeldAtMinimum {
                    let settings = model.settings
                    Text("At this speed frames would last \((settings.nominalFrameDelay * 1000).formatted(.number.precision(.fractionLength(0...1)))) ms, but \(model.format.rawValue) plays at least \(Int((settings.minimumFrameDelay * 1000).rounded())) ms per frame, so the animation plays at \(Int(settings.effectiveSpeedPercent.rounded()))%. Use a larger frame step for a faster result.")
                        .font(.system(size: 12)).foregroundStyle(.orange)
                }
                Divider()
                Picker("Loop type", selection: $model.loopType) {
                    ForEach(LoopType.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .buttonHelp("Choose forward, reverse, or back-and-forth playback for the export. The preview always plays forward.")
                let loopCounts = model.settings.allowedLoopCounts
                integerControl("Loop count", value: $model.loopCount, range: loopCounts,
                               help: "Use 0 for continuous looping or enter the total number of plays. Automatic GIF supports up to \(ExportSettings.maximumAutomaticGIFLoopCount.formatted()) plays.")
                note(!loopCounts.contains(model.loopCount)
                     ? "Automatic GIF supports up to \(ExportSettings.maximumAutomaticGIFLoopCount.formatted()) plays"
                     : model.loopCount == 0 ? "0 = forever" : model.loopCount == 1 ? "Play once" : "Play \(model.loopCount) times")
                integerControl("Loop delay (ms)", value: $model.loopDelayMS, range: ExportSettings.loopDelayRangeMS,
                               help: "Hold the final output frame before restarting. Also holds the final frame on a single play.")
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
                        .buttonHelp("Let macOS choose the GIF palette and frame optimization.")
                    if model.colorMode == .automatic {
                        note("macOS chooses the palette and optimizes frames. Often faster, but uses more memory. Turn off to control colors and dithering.")
                    } else {
                        paletteControls
                    }
                case .webp:
                    Toggle("Lossless", isOn: $model.webpLossless)
                        .buttonHelp("Preserve the rendered pixels without lossy compression.")
                    if model.webpLossless {
                        webpSlider("Effort", value: $model.compression.webpEffort, defaultValue: ExportSettings.Compression().webpEffort,
                                   help: "Higher effort can reduce file size but takes longer. All settings preserve the same pixels.")
                    } else {
                        webpSlider("Quality", value: $model.webpQuality, defaultValue: ExportSettings.defaultWebPQuality,
                                   help: "Higher quality preserves more detail and usually increases file size.")
                    }
                    Picker("Method", selection: $model.compression.webpMethod) {
                        ForEach(ExportSettings.Compression.webpMethods, id: \.self) {
                            pickerOption($0, defaultValue: ExportSettings.Compression().webpMethod, title: String($0))
                        }
                    }
                    .buttonHelp("WebP encoding method. 0 is fastest, 4 is standard and 6 can be much slower.")
                    let minimizeSize = model.webpLossless
                        ? $model.compression.webpMinimizeLosslessSize
                        : $model.compression.webpMinimizeLossySize
                    Toggle("Minimize size", isOn: minimizeSize)
                        .buttonHelp("Compare additional frame encoding options to reduce file size. May increase export time.")
                    if model.compression.webpMethod == 6 || minimizeSize.wrappedValue {
                        note("Extra compression can make export much slower.")
                    }
                case .apng:
                    Picker("Compression", selection: $model.compression.pngLevel) {
                        ForEach(ExportSettings.Compression.pngLevels, id: \.self) {
                            pickerOption($0, defaultValue: ExportSettings.Compression().pngLevel, title: String($0))
                        }
                    }
                    .buttonHelp("Lossless PNG compression (1–9). Higher levels usually take longer and may produce smaller files.")
                    heading("PALETTE")
                    Toggle("Reduce colors", isOn: $model.reduceAPNGColors)
                        .buttonHelp(model.grayscale
                            ? "Use a shared palette of up to 128 shades. Turn off to preserve all 256 gray levels."
                            : "Use one shared palette for the animation. Reducing colors can reduce file size at the cost of color fidelity.")
                    if model.reduceAPNGColors {
                        paletteControls
                    } else {
                        note(model.grayscale ? "Lossless grayscale with all 256 shades." : "Full-color lossless animation. Files can be substantially larger than GIF or WebP.")
                    }
                }
            }.textFieldStyle(.roundedBorder).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 14)
        }.disabled(model.info == nil)
    }

    // SwiftUI lays out the alignment rect. AppKit measures the thumb from the full frame.
    static func measureWebPThumbInset() -> CGFloat {
        let slider = NSSlider(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        slider.numberOfTickMarks = 2
        guard let cell = slider.cell as? NSSliderCell else { return 0 }
        return cell.knobRect(flipped: slider.isFlipped).width / 2 - slider.alignmentRectInsets.left
    }

    static func webpTickPosition(value: Double, width: CGFloat, inset: CGFloat) -> CGFloat {
        let range = ExportSettings.webpQualityRange
        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return inset + (width - 2 * inset) * fraction
    }

    @ViewBuilder
    private func webpSlider(_ label: String, value: Binding<Double>, defaultValue: Double, help: String) -> some View {
        HStack { Text(label); Spacer(); Text("\(Int(value.wrappedValue))").monospacedDigit() }
        Slider(value: value, in: ExportSettings.webpQualityRange, step: 1)
            .overlay(alignment: .bottom) {
                GeometryReader { track in
                    if let inset = webpThumbInset.wrappedValue {
                        let x = Self.webpTickPosition(value: defaultValue, width: track.size.width, inset: inset)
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
                guard webpThumbInset.wrappedValue == nil else { return }
                DispatchQueue.main.async { webpThumbInset.wrappedValue = Self.measureWebPThumbInset() }
            }
            .accessibilityLabel("WebP \(label.lowercased())")
            .accessibilityHint("Default: \(Int(defaultValue))")
            .controlHelp("\(help) The tick marks the default of \(Int(defaultValue)).")
        note(help)
    }

    var paletteControls: some View {
        let settings = model.settings
        return Group {
            let size = settings.usesAPNGShades ? $model.apngShades : $model.colors
            Picker(model.grayscale ? "Shades" : "Colors", selection: size) {
                ForEach(settings.paletteChoices, id: \.self) {
                    pickerOption($0, defaultValue: settings.defaultPaletteSize, title: String($0))
                }
            }
            .buttonHelp(settings.reservesTransparency
                        ? "Set the palette size. One entry is reserved for transparent pixels in delta frames."
                        : "Set the maximum number of colors in the animation’s palette.")
            if model.grayscale {
                if settings.canAdjustPalette {
                    Toggle("Optimize palette", isOn: $model.optimizeGrayscalePalette)
                        .buttonHelp("Choose shades from the cropped selection. This can reduce grain but may increase file size and export time.")
                }
                note(settings.usesOptimizedPalette
                     ? "All frames share shades chosen for this clip, including black and white."
                     : "Evenly spaced shades from black to white. Animations reserve one entry for transparency.")
            } else {
                Toggle("Optimize palette", isOn: $model.optimizePalette)
                    .buttonHelp("Choose colors from the selected clip. A shared palette keeps colors consistent between frames.")
                note(model.optimizePalette ? "Chooses colors from the selected time range and cropped area. One palette keeps colors consistent across frames." : "Uses a fixed RGB palette, independent of the video content.")
            }
            if settings.canAdjustPalette {
                ditheringSlider
            }
        }
    }

    private var ditheringSlider: some View {
        let strength = Binding<Double>(
            get: { Double(model.dither.rawValue) },
            set: { if let method = DitherMethod(rawValue: Int($0.rounded())) { model.dither = method } }
        )
        let setting = model.dither.bayerScale.map { "Bayer \($0)" } ?? model.dither.strengthLabel
        return VStack(spacing: 4) {
            HStack {
                Text("Dithering").font(.system(size: 12))
                Spacer(minLength: 4)
                Text(model.dither.strengthLabel).lineLimit(1).minimumScaleFactor(0.9)
            }
            .accessibilityHidden(true)
            Slider(value: strength, in: 0...Double(DitherMethod.bayer0.rawValue), step: 1)
                .accessibilityLabel("Dithering")
                .accessibilityValue(model.dither.strengthLabel)
        }
        .controlHelp("\(setting). Move right for stronger dithering to reduce banding. The default is \(ExportSettings.defaultDither.strengthLabel).")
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
    func integerControl(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, help: String) -> some View {
        // Typed values are clamped like stepper values, so a field can never hold an out-of-range number.
        let value = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) })
        return HStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 12)).fixedSize()
                Spacer(minLength: 0)
                TextField(label, value: value, format: .number.grouping(.never))
                    .frame(width: 76).multilineTextAlignment(.trailing).accessibilityLabel(label)
            }.controlHelp(help)
            Stepper(label, value: value, in: range).labelsHidden().fixedSize().buttonHelp(help)
        }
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
        @MainActor @objc func changed(_ slider: NSSlider) {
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
    isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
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
            Button("Done") { dismissWindow(id: Self.id) }.buttonHelp("Close the preview").keyboardShortcut(.defaultAction)
        }.padding(20)
        // Never linger without an export: not restored at launch, and closed when a new video loads or
        // a new export starts (a failed or cancelled re-export leaves no preview).
        .buttonHelpOverlay()
        .background(PreviewWindowConfiguration())
        .onAppear { if model.exported == nil { DispatchQueue.main.async { dismissWindow(id: Self.id) } } }
        .onChange(of: model.exported) { _, url in if url == nil { dismissWindow(id: Self.id) } }
    }
}

/// Keep the preview above the editor only while Loopsmith is active.
private struct PreviewWindowConfiguration: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowHook() }
    func updateNSView(_ view: NSView, context: Context) {}
    final class WindowHook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.level = .floating
            window.hidesOnDeactivate = true
            window.isRestorable = false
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
