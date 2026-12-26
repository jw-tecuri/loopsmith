import Testing
import AVFoundation
import ImageIO
import CWebPTestSupport
@testable import LoopsmithCore

struct TimingTests {
    @Test func editsMapOnlyTheirOwnPicturesInPresentationOrder() throws {
        func range(_ start: Int64, _ length: Int64) -> CMTimeRange {
            CMTimeRange(start: CMTime(value: start, timescale: 2), duration: CMTime(value: length, timescale: 2))
        }
        let media = [4, 0, 3, 1, 2, 1].map { CMTime(value: $0, timescale: 1) } + [.invalid]
        let edits = [
            CMTimeMapping(source: range(5, 3), target: range(2, 6)), // 2.5..<4 at half speed
            CMTimeMapping(source: range(0, 4), target: range(10, 4)),
            CMTimeMapping(source: range(0, 4), target: range(14, 2)), // repeat at double speed
            CMTimeMapping(source: range(9, 1), target: range(16, 1)) // held last picture
        ]
        let times = try VideoInfo.presentationTimes(media: media, edits: edits)
        #expect(times == [1, 2, 5, 6, 7, 7.5, 8])
        #expect(try VideoInfo.presentationTimes(media: [], edits: edits).isEmpty)
    }

    @Test func gifLoopDelayRoundsHalfTicksUp() {
        var settings = ExportSettings(start: 0, end: 0.1, fps: 10, width: 40, height: 24, crop: Crop())
        for delay in stride(from: 5, through: 59_995, by: 10) {
            settings.loopDelayMS = delay
            let ticks = settings.outputDelayTicks(outputIndex: 0, sourceIndex: 0)
            #expect(ticks == Double(10 + (delay + 5) / 10))
        }
    }

    @Test func clipTailAtExactlyTheRoundingToleranceAgreesWithExport() {
        let url = URL(fileURLWithPath: "/unused.mov")
        let end = 2.202
        let times = (0..<55).map { Double($0) / 25 }
        let settings = ExportSettings(start: 0, end: end, fps: 25, width: 40, height: 24, crop: Crop())
        for (frameTimes, expected) in [(times, 55), (times + [2.2], 56)] {
            let video = VideoInfo(url: url, duration: end, width: 40, height: 24, fps: 25, frameTimes: frameTimes)
            #expect(video.frameCount == expected)
            #expect(settings.forVideo(video).sourceFrameCount == expected)
        }
    }

    @Test func earlyPresentationForTheFinalRasterTickIsNotRoundedAway() {
        let times = (0..<14).map { Double($0) / 25 } + [0.559]
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 0.562, width: 40, height: 24, fps: 25, frameTimes: times)
        let settings = ExportSettings(start: 0, end: video.duration, fps: 25, width: 40, height: 24, crop: Crop())
        #expect(video.frameCount == 15)
        #expect(settings.forVideo(video).sourceFrameCount == 15)
    }

    @Test func coarseSourceClockCanPlaceTheFinalPictureMoreThanTwoMillisecondsEarly() {
        let times = (0...10).map { (Double($0) * 100 / 30).rounded() / 100 }
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 10.0 / 30 + 0.001,
                              width: 40, height: 24, fps: 30, frameTimes: times, frameTimeRounding: 0.01)
        let settings = ExportSettings(start: 0, end: video.duration, fps: 30, width: 40, height: 24, crop: Crop())
        #expect(video.frameCount == 11)
        #expect(settings.forVideo(video).sourceFrameCount == 11)
    }

    @Test func roundingDoesNotDropRealTailFramesAtHighSourceRates() {
        let times = (0...10).map { Double($0) / 1000 }
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 0.0105,
                              width: 40, height: 24, fps: 1000, frameTimes: times)
        #expect(video.frameCount == 11)
    }

    @Test func verifiedTailSampleWithinOneRequestTickOfCutoffIsNotRoundedAway() {
        let times = (0...10).map { Double($0) / 10 }
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1.001, width: 40, height: 24, fps: 10, frameTimes: times)
        let settings = ExportSettings(start: 0.000998999, end: video.duration, fps: 10, width: 40, height: 24, crop: Crop())
        #expect(settings.forVideo(video).sourceFrameCount == 11)
    }

    @Test func validRoundedLeadInStartStillIncludesTheLastPicture() {
        let times = (0...10).map { 0.125 + Double($0) / 10 }
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1.126, width: 40, height: 24, fps: 10, frameTimes: times)
        let settings = ExportSettings(start: 0.1249995, end: video.duration, fps: 10, width: 40, height: 24, crop: Crop())
        #expect(settings.problem(duration: video.duration, firstFrameTime: video.firstFrameTime) == nil)
        #expect(settings.forVideo(video).sourceFrameCount == 11)
    }

    @Test func roundedStartBeforeASourceTickDoesNotExportItsHeldTailPicture() {
        let times = (0...9).map { 0.125 + Double($0) / 10 }
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1.126, width: 40, height: 24, fps: 10, frameTimes: times)
        let settings = ExportSettings(start: 0.1245, end: video.duration, fps: 5, width: 40, height: 24, crop: Crop())
        #expect(settings.problem(duration: video.duration, firstFrameTime: video.firstFrameTime) == nil)
        #expect(settings.forVideo(video).sourceFrameCount == 5)
    }

    @Test func roundedStartDoesNotExportAHeldTailPictureAtALargerFrameStep() {
        let video = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1.001, width: 40, height: 24, fps: 10,
                             frameTimes: (0..<10).map { Double($0) / 10 })
        let settings = ExportSettings(start: 0.199995, end: video.duration, fps: 5, width: 40, height: 24, crop: Crop())
        #expect(settings.problem(duration: video.duration, firstFrameTime: video.firstFrameTime) == nil)
        #expect(settings.forVideo(video).sourceFrameCount == 4)
    }

    @Test func rasterFollowsTheMostCommonFrameInterval() {
        func info(_ frameTimes: [Double], fps: Double, duration: Double, rounding: Double = 0) -> VideoInfo {
            VideoInfo(url: URL(fileURLWithPath: "/dev/null"), duration: duration, width: 1, height: 1, fps: fps,
                      frameTimes: frameTimes, frameTimeRounding: rounding)
        }
        // A screen recording: 60 Hz while something moves, one frame held 2 s while nothing does, and one
        // stray 4 ms frame. The raster is 1/60 s; neither the long frame nor the outlier skews it, and the
        // file's average rate (here about 23 fps) is ignored.
        var times = (0..<30).map { Double($0) / 60 }
        times += [times.last! + 2, times.last! + 2 + 0.004]
        times += (1...30).map { times.last! + Double($0) / 60 }
        let screen = info(times, fps: 23, duration: times.last! + 1.0 / 60)
        #expect(abs(screen.frameInterval - 1.0 / 60) < 1e-9)
        #expect(screen.frameCount == 181) // 3.004 s is 180.24 raster frames; the partial last one counts
        // Inside the long frame, positions continue on the raster (each showing the held picture).
        let inside = times[29] + 1.0
        #expect(abs(screen.nearestFrameStart(inside) - inside) < 1.0 / 120 && screen.frameIndex(at: inside) == 29 + 60)
        // Constant rate stays exact: 23.976 fps on 90 kHz alternates 3753 and 3754 ticks; the raster is the
        // nominal frame duration, not the shorter of the two.
        let ticksPerSecond: Double = 90_000
        let filmInterval: Double = 1001.0 / 24_000
        let film: [Double] = (0..<240).map { index in
            let numerator = Double(index) * ticksPerSecond * 1001.0
            let ticks = numerator / 24_000.0
            return ticks.rounded() / ticksPerSecond
        }
        let filmInfo = info(film, fps: 1 / filmInterval, duration: 240 * filmInterval, rounding: 1 / ticksPerSecond)
        #expect(abs(filmInfo.frameInterval - 1001.0 / 24000) < 1e-12 && filmInfo.frameCount == 240)
        // A tie between two durations takes the shorter one.
        #expect(VideoInfo.commonInterval([0.02, 0.02, 0.04, 0.04], tolerance: 0.001) == 0.02)
    }
    @Test func dominantCadenceCanOverlapAShortOutlierWindow() {
        let durations = [0.032, 0.035] + Array(repeating: 0.033, count: 6) + Array(repeating: 0.034, count: 3)
        let interval = VideoInfo.commonInterval(durations, tolerance: 0.001)
        #expect(abs((interval ?? 0) - 1.0 / 30) < 1e-9)
        #expect(VideoInfo.commonInterval([0.032, 0.033, 0.034], tolerance: 0.001) == (0.032 + 0.033) / 2)
    }

    @Test func extremeSeekRequestsClampBeforeIntegerConversion() {
        let clip = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1, width: 40, height: 24,
                             fps: 10, frameTimes: [0.2, 0.3])
        let far = Double.greatestFiniteMagnitude
        #expect(!clip.time(far).isValid)
        #expect(clip.frameIndex(at: far) == clip.frameCount - 1)
        #expect(clip.nearestFrameStart(-far) == clip.firstFrameTime)
        #expect(clip.frameTime(-far) == clip.time(clip.firstFrameTime))
        #expect(clip.frameTime(far, before: 0.5) == clip.frameTime(0.5, before: 0.5))
        #expect(clip.frameTime(far, before: 0.5).seconds < 0.5)
    }

    @Test func unknownRateIgnoresDuplicateTimestamps() {
        let clip = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1, width: 40, height: 24,
                             fps: 0, frameTimes: [0, 0])
        #expect(clip.frameRate == 30)
        #expect(clip.frameCount == 30)
    }

    @Test func playbackClockStaysInRangeAndRespectsHeldPictures() {
        let info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 0.3, width: 80, height: 48,
                             fps: 30, frameTimes: [0, 0.033, 0.067, 0.1, 0.167, 0.2, 0.233, 0.267], frameTimeRounding: 0.001)
        let start = info.rasterTime(2), end = info.rasterTime(3)
        #expect(info.playbackBoundary(at: start) == 0.067)
        #expect(info.playbackBoundary(at: info.rasterTime(4)) == info.rasterTime(4))
        #expect(info.playbackBoundary(at: info.duration) == info.duration)
        #expect(info.playbackFrameStart(at: 0.065, in: start..<end) == start)
        #expect(info.playbackFrameStart(at: 0.102, in: start..<end) == start)
        #expect(info.playbackFrameStart(at: 0.0669, in: 0..<0.3) == info.rasterTime(1))
        #expect(info.playbackFrameStart(at: 0.2331, in: 0..<0.3) == info.rasterTime(7))
    }

    @Test func validationNamesTheProblemAndLimitsImageIOMemory() throws {
        let gib = 1 << 30
        // A streaming APNG never holds all 15,000 output frames in ImageIO.
        var large = ExportSettings(start: 0, end: 62.5, fps: 240, width: 4096, height: 4096, crop: Crop(), format: .apng)
        #expect(large.imageIOMemoryEstimate == 0)
        try large.validate(duration: 62.5, memoryLimit: 0)
        large.colorMode = .automatic; large.format = .gif
        #expect(large.imageIOMemoryEstimate == 2 * 4096 * 4096 * 4 * 15_000)
        #expect(large.problem(duration: 62.5, memoryLimit: 16 * gib)?.contains("Custom GIF, APNG or WebP") == true)
        #expect(throws: LoopsmithError.self) { try large.validate(duration: 62.5, memoryLimit: 16 * gib) }
        // Custom GIF and WebP do not use the ImageIO estimate. WebP checks compressed bytes during export.
        large.colorMode = .custom
        #expect(large.imageIOMemoryEstimate == 0 && large.problem(duration: 62.5, memoryLimit: 16 * gib) == nil)
        large.format = .webp
        #expect(large.problem(duration: 62.5, memoryLimit: 16 * gib) == nil)
        // A small APNG fits easily.
        large.format = .apng; large.width = 320; large.height = 180; large.fps = 2.4 // 150 frames
        #expect(large.problem(duration: 62.5, memoryLimit: 16 * gib) == nil)
        // Each failure keeps its own reason, which the thrown error carries.
        let reversed = ExportSettings(start: 2, end: 1, fps: 10, width: 20, height: 20, crop: Crop())
        let reason = try #require(reversed.problem(duration: 10))
        #expect(reason.hasPrefix("Set End on or after Start"))
        #expect(throws: LoopsmithError.invalidSettings(reason)) { try reversed.validate(duration: 10) }
        // A negative Start is rejected even within the rounding tolerance; it would time the export from
        // before the first frame while its requests are clamped to it.
        var negative = reversed; negative.start = -0.001
        #expect(negative.problem(duration: 10)?.hasPrefix("Set End on or after Start") == true)
        negative.start = 0
        #expect(negative.problem(duration: 10) == nil)
        var tooMany = reversed; tooMany.start = 0; tooMany.fps = 50; tooMany.loopType = .palindrome
        tooMany.end = 200
        #expect(tooMany.problem(duration: 200)?.contains("output frames") == true)
    }
    @Test func slowSamplingUsesEncoderDelayAndTimestampLimits() {
        var settings = ExportSettings(start: 0, end: 12, fps: 0.25, width: 40, height: 24, crop: Crop(), speedPercent: 12.5)
        for format in [OutputFormat.gif, .apng, .webp] {
            settings.format = format
            #expect(settings.problem(duration: 12) == nil)
            #expect(settings.outputDuration == 96)
        }
        settings.speedPercent = 100
        for fps in [0, -0.25, .infinity, .nan, 241] {
            settings.fps = fps
            #expect(settings.problem(duration: 12)?.contains("frame rate") == true)
        }
        settings.fps = .leastNonzeroMagnitude
        #expect(settings.problem(duration: 12)?.contains("WebP frame") == true)

        for (format, limit, increment) in [(OutputFormat.gif, 655.35, 10), (.apng, 65.535, 1), (.webp, 16_777.215, 1)] {
            settings.format = format
            settings.loopType = .reverse
            settings.loopDelayMS = increment
            settings.fps = 1 / (limit - Double(increment) / 1000)
            settings.end = 2 / settings.fps
            #expect(settings.problem(duration: settings.end) == nil)
            settings.loopDelayMS += increment
            #expect(settings.problem(duration: settings.end)?.contains("\(format.rawValue) frame") == true)
        }

        // The per-frame delays all fit; the final timestamp must include every frame and the loop pause.
        let seconds = Double(Int32.max) / 129 / 1000
        settings = ExportSettings(start: 0, end: seconds * 129, fps: 1 / seconds, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(settings.frameCount == 129)
        #expect(settings.problem(duration: settings.end) == nil)
        settings.loopDelayMS = 1
        #expect(settings.problem(duration: settings.end)?.contains("WebP animation") == true)
        settings.loopDelayMS = 0
        settings.loopType = .palindrome
        #expect(settings.problem(duration: settings.end)?.contains("WebP animation") == true)
    }

    @Test func samplesSpeedAndLoopTypes() throws {
        // 4 samples of 10 fps at 200%: 50 ms each, plus a 250 ms loop delay on the last.
        var settings = ExportSettings(start: 2, end: 2.4, fps: 10, width: 40, height: 24, crop: Crop(),
            loopType: .reverse, loopCount: 3, loopDelayMS: 250, speedPercent: 200)
        #expect(settings.frameIndices == [3,2,1,0])
        #expect(abs(settings.sourceOffset(3) - 0.3) < 1e-12)
        #expect(abs(settings.outputDuration-0.45) < 0.001)
        settings.loopType = .palindrome
        #expect(settings.frameIndices == [0,1,2,3,2,1])
        #expect(abs(settings.outputDuration-0.55) < 0.001)
        settings.loopCount = 1
        #expect(settings.frameIndices == [0,1,2,3,2,1,0])
        settings.end = 1502.1 // 15,001 samples
        #expect(throws: LoopsmithError.self) { try settings.validate(duration: 2000) }
        settings.end = 2.4; settings.loopDelayMS = -1
        #expect(throws: LoopsmithError.self) { try settings.validate(duration: 10) }
        // Speed spans 12.5–800%.
        settings.loopDelayMS = 0; settings.speedPercent = 12.5
        try settings.validate(duration: 10)
        settings.speedPercent = 12.4
        #expect(throws: LoopsmithError.self) { try settings.validate(duration: 10) }
        settings.speedPercent = 801
        #expect(throws: LoopsmithError.self) { try settings.validate(duration: 10) }
        // APNG's 16-bit millisecond delay field caps each frame at 65.535 s: 0.5 fps at 12.5% is 16 s a frame.
        settings = ExportSettings(start: 0, end: 4, fps: 0.5, width: 40, height: 24, crop: Crop(), format: .apng,
                                  loopDelayMS: 49_535, speedPercent: 12.5)
        #expect(abs(settings.longestOutputDelay - 65.535) < 1e-9)
        try settings.validate(duration: 10)
        settings.loopDelayMS = 49_536
        #expect(throws: LoopsmithError.self) { try settings.validate(duration: 10) }
        settings.format = .gif
        try settings.validate(duration: 10)
        settings.loopDelayMS = 0; settings.speedPercent = 100; settings.fps = 30; settings.end = 600; settings.start = 0
        #expect(settings.requestedSourceFrameCount == 18_000)
        #expect(settings.sourceFrameCount == ExportSettings.maximumFrameCount + 1)
        // End copied from the player at frame 39 of a 30 fps clip (AVPlayer reports 1.266666667 s, a few
        // nanoseconds past 38/30) must not add a near-zero final sample.
        let stepped = ExportSettings(start: 1, end: 1.266666667, fps: 15, width: 40, height: 24, crop: Crop())
        #expect(stepped.sourceFrameCount == 4)
        #expect(abs(stepped.outputDuration - 0.27) < 0.001)
        // Every frame lasts a whole output interval, the last included: a partial final interval rounds up to a
        // whole frame instead of a short one.
        #expect(ExportSettings(start: 1, end: 1.267, fps: 15, width: 40, height: 24, crop: Crop()).sourceFrameCount == 4)
        let partial = ExportSettings(start: 1, end: 1.30, fps: 15, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(partial.sourceFrameCount == 5 && (0..<5).allSatisfy { abs(partial.frameDelay(sourceIndex: $0) - 1.0 / 15) < 0.0011 })
        #expect(abs(partial.outputDuration - 5.0 / 15) < 0.0011)
        // 17 frames of 30 fps at 15 fps: nine equal frames (0.6 s), not eight and a 33 ms one.
        let odd = ExportSettings(start: 0, end: 17.0 / 30, fps: 15, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(odd.sourceFrameCount == 9 && abs(odd.frameDelay(sourceIndex: 8) - 0.067) < 0.0011 && abs(odd.outputDuration - 0.6) < 0.0011)
        // 300 frames of 29.97 fps (10.01 s) at 15 fps: 151 frames of 67 ms, the last showing the final source frames.
        let ntsc = ExportSettings(start: 0, end: 300 * 1001 / 30000.0, fps: 15, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(ntsc.sourceFrameCount == 151 && abs(ntsc.frameDelay(sourceIndex: 150) - 0.067) < 0.0011)
        // GIF's 10 ms steps alternate (70, 60, 70 ms for 15 fps) so the total stays on the grid.
        let gif = ExportSettings(start: 0, end: 1, fps: 15, width: 40, height: 24, crop: Crop())
        #expect((0..<3).map { gif.frameDelay(sourceIndex: $0) } == [0.07, 0.06, 0.07] && abs(gif.outputDuration - 1) < 1e-9)
        // Frames shorter than the format plays are held at its minimum: 20 ms for GIF, 11 ms for WebP and APNG.
        let fiftyFast = ExportSettings(start: 0, end: 1, fps: 50, width: 40, height: 24, crop: Crop(), format: .webp, speedPercent: 200)
        #expect(fiftyFast.sourceFrameCount == 50 && fiftyFast.frameDelay(sourceIndex: 49) == 0.011)
        #expect(fiftyFast.framesHeldAtMinimum && abs(fiftyFast.effectiveSpeedPercent - 200 * 10 / 11) < 1e-9)
        var sixty = ExportSettings(start: 0, end: 1, fps: 60, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(!sixty.framesHeldAtMinimum && abs(sixty.frameDelay(sourceIndex: 1) - 0.017) < 0.0011)
        sixty.format = .gif
        #expect(sixty.framesHeldAtMinimum && sixty.frameDelay(sourceIndex: 1) == 0.02 && abs(sixty.effectiveSpeedPercent - 100 / 1.2) < 1e-9)
        let fifteenFast = ExportSettings(start: 0, end: 2, fps: 15, width: 40, height: 24, crop: Crop(), format: .webp, speedPercent: 400)
        #expect(fifteenFast.sourceFrameCount == 30)
        // Speed scales every interval alike: 65/60 s at 50 fps and 25 % is 55 frames of 80 ms.
        let slow = ExportSettings(start: 0, end: 65.0 / 60, fps: 50, width: 40, height: 24, crop: Crop(), format: .webp, speedPercent: 25)
        #expect(slow.sourceFrameCount == 55 && abs(slow.frameDelay(sourceIndex: 54) - 0.08) < 0.0011)
        let fifty = ExportSettings(start: 0, end: 1, fps: 50, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(fifty.sourceFrameCount == 50 && abs(fifty.frameDelay(sourceIndex: 49) - 0.02) < 0.0011)
        // At 1 fps, a 2.033 s selection has three frames of one second.
        let oneFPS = ExportSettings(start: 0, end: 61.0 / 30, fps: 1, width: 40, height: 24, crop: Crop())
        #expect(oneFPS.sourceFrameCount == 3 && oneFPS.frameDelay(sourceIndex: 2) == 1)
        // Requests use a nanosecond clock and round to the nearest nanosecond, even from slightly low values.
        let clip = VideoInfo(url: URL(fileURLWithPath: "/dev/null"), duration: 10, width: 1, height: 1, fps: 30,
                             frameTimes: (0..<300).map { Double($0) / 30 })
        #expect(clip.time(65.0 / 15).value == 4_333_333_333) // CMTime(seconds:) truncates this to the previous tick
        #expect(clip.time(0.041711112).value == 41_711_112)  // AVPlayer's time for frame 1 of 23.976 fps at 90 kHz
        #expect(clip.frameCount == 300)
        // The frame on screen comes from the frame times with only rounding slack: a nanosecond below a
        // frame's start is on it, a millisecond below is still the earlier frame.
        #expect(clip.frameIndex(at: 0.333333333) == 10 && clip.frameIndex(at: 0.0323) == 0 && clip.frameIndex(at: 0.0334) == 1)
        // Positions and edges land on the nearest frame start; a frame's end is the next start or the clip end.
        #expect(abs(clip.nearestFrameStart(0.049) - 1.0 / 30) < 1e-12 && clip.nearestFrameStart(10) == 299.0 / 30)
        #expect(clip.nearestFrameStart(-1) == 0 && abs(clip.nearestFrameStart(0.051) - 2.0 / 30) < 1e-12)
        #expect(abs(clip.frameEnd(at: 0) - 1.0 / 30) < 1e-12 && clip.frameEnd(at: 9.99) == 10)
        // A time is requested as given, plus rounding slack, and every request stays inside the clip.
        func seconds(_ time: CMTime) -> Double { time.seconds }
        #expect(abs(seconds(clip.frameTime(0.0997)) - 0.0997) < 2e-6)
        #expect(abs(seconds(clip.frameTime(9.9995)) - 9.9995) < 2e-6)
        #expect(seconds(clip.frameTime(10)) < 10 - VideoInfo.roundingSlack + 1e-9 && seconds(clip.frameTime(10)) > 9.999)
        // Sampling aim: none on a clock that stores frame times exactly; on a millisecond clock just under a
        // tick from a frame-exact Start, less from a Start inside its frame, and none a tick or more in.
        #expect(clip.samplingAim(phase: 0) == 0)
        let rounded = VideoInfo(url: clip.url, duration: 10, width: 1, height: 1, fps: 30, frameTimes: clip.frameTimes, frameTimeRounding: 0.001)
        #expect(abs(rounded.samplingAim(phase: 0) - 0.001) < 3e-6 && rounded.samplingAim(phase: 0) < 0.001)
        #expect(abs(rounded.samplingAim(phase: 0.0004) - 0.0006) < 3e-6 && rounded.samplingAim(phase: 0.001) == 0)
        #expect(abs(seconds(rounded.frameTime(0.0663, aim: rounded.samplingAim(phase: 0))) - 0.0673) < 3e-6)
        // Requests never precede the first frame (here 23.2 ms, an empty edit before the video).
        let late = VideoInfo(url: URL(fileURLWithPath: "/dev/null"), duration: 10, width: 1, height: 1, fps: 30,
                             frameTimes: (0..<299).map { 0.0232 + Double($0) / 30 })
        #expect(abs(seconds(late.frameTime(0)) - 0.0232) < 1e-8 && abs(seconds(late.frameTime(1)) - 1) < 2e-6)
        // Dense manual samples (1.67 ms apart) must not reach past a frame-exact selection End at 1 s.
        #expect(seconds(clip.frameTime(1 - 1.0 / 600, before: 1)) < 1)
        // Samples a third of a millisecond apart just before End stay before it, also when End is reported a
        // nanosecond off a frame boundary.
        #expect([0.099, 0.099 + 1.0 / 3000, 0.099 + 2.0 / 3000].allSatisfy { seconds(clip.frameTime($0, before: 0.1)) < 0.1 - VideoInfo.roundingSlack / 2 })
        #expect(seconds(clip.frameTime(0.0999, before: 0.1 + 1e-9)) < 0.1 && seconds(clip.frameTime(0.0999, before: 0.1 - 1e-9)) < 0.1)
        // ImageIO drops the GIF loop extension above 32,767 plays, so Automatic GIF rejects those totals.
        var looping = ExportSettings(start: 0, end: 1, fps: 10, width: 20, height: 20, crop: Crop(), colorMode: .automatic,
                                     loopCount: ExportSettings.maximumAutomaticGIFLoopCount)
        try looping.validate(duration: 1)
        looping.loopCount += 1
        #expect(throws: LoopsmithError.self) { try looping.validate(duration: 1) }
        looping.colorMode = .custom
        try looping.validate(duration: 1)
        #expect(looping.allowedLoopCounts == ExportSettings.loopCountRange)
        // A Start inside an empty edit before the first frame is rejected; at the first frame it is fine.
        looping.start = 0
        #expect(throws: LoopsmithError.self) { try looping.validate(duration: 1, firstFrameTime: 0.1) }
        looping.start = 0.1
        try looping.validate(duration: 1, firstFrameTime: 0.1)
        // Output sizes keep their proportions at the dimension limit.
        #expect(ExportSettings.fittedOutputSize(width: 2400, height: 2400 / 0.5625) == (2304, 4096))
        #expect(ExportSettings.fittedOutputSize(width: 320, height: 179.6) == (320, 180))
        #expect(ExportSettings.fittedOutputSize(width: 0, height: 0.2) == (1, 1))
        // A temporarily narrow crop must not shrink the user's chosen width for later crops.
        let anchor = OutputSizeAnchor.width(640)
        #expect(anchor.size(aspect: 50.0 / 1080) == (190, 4096))
        #expect(anchor.size(aspect: 500.0 / 1080) == (640, 1382))
        #expect(OutputSizeAnchor.height(360).size(aspect: 16.0 / 9) == (640, 360))
    }

    @Test func automaticGIFAndCustomGIFEncodeTimingAndFiniteLoops() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        for mode in GIFColorMode.allCases {
            let url = folder.appendingPathComponent("\(mode).gif")
            // 4 samples 0.32 s apart (frames 0, 3, 6, 9) at 800%: 40 ms each.
            let settings = ExportSettings(start: 0, end: 1.28, fps: 3.125, width: 40, height: 24, crop: Crop(),
                colorMode: mode, loopType: .reverse, loopCount: 3, loopDelayMS: 250, speedPercent: 800)
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceGetCount(source) == 4)
            let props = CGImageSourceCopyProperties(source, nil)! as NSDictionary
            let gif = props[kCGImagePropertyGIFDictionary] as! NSDictionary
            #expect((gif[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue == 3)
            let bytes = try Data(contentsOf: url)
            let loopExtension = try #require(bytes.range(of: Data("NETSCAPE2.0".utf8)))
            let countOffset = loopExtension.upperBound+2
            #expect(Int(bytes[countOffset]) | Int(bytes[countOffset+1])<<8 == 2)
            var delays = [Double]()
            for index in 0..<4 {
                let props = CGImageSourceCopyPropertiesAtIndex(source,index,nil)! as NSDictionary
                let gif = props[kCGImagePropertyGIFDictionary] as! NSDictionary
                delays.append((gif[kCGImagePropertyGIFUnclampedDelayTime] as! NSNumber).doubleValue)
                #expect(CGImageSourceCreateImageAtIndex(source,index,nil) != nil)
            }
            #expect(zip(delays,[0.04,0.04,0.04,0.29]).allSatisfy { abs($0-$1) < 0.001 })
            let forwardURL = folder.appendingPathComponent("\(mode)-forward.gif")
            var forward = settings; forward.loopType = .normal
            try await AnimationExporter().export(info: info, settings: forward, to: forwardURL) { _ in }
            let forwardSource = try #require(CGImageSourceCreateWithURL(forwardURL as CFURL,nil))
            let firstReverse = try #require(CGImageSourceCreateImageAtIndex(source,0,nil))
            let lastForward = try #require(CGImageSourceCreateImageAtIndex(forwardSource,3,nil))
            #expect(try rgbaBytes(firstReverse) == rgbaBytes(lastForward))
            var single = settings; single.loopCount = 1
            let singleURL = folder.appendingPathComponent("\(mode)-once.gif")
            try await AnimationExporter().export(info: info, settings: single, to: singleURL) { _ in }
            #expect(try Data(contentsOf: singleURL).range(of: Data("NETSCAPE2.0".utf8)) == nil)
        }
    }

    @Test func webpAndAPNGEncodeFiniteLoopsAndEndPause() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        for format in [OutputFormat.webp,.apng] {
            let url = folder.appendingPathComponent("finite.\(format.fileExtension)")
            let settings = ExportSettings(start: 0, end: 1.28, fps: 3.125, width: 40, height: 24, crop: Crop(),
                format: format, webpLossless: true, loopType: .reverse, loopCount: 3, loopDelayMS: 250, speedPercent: 800)
            let recorder = ProgressRecorder()
            try await AnimationExporter().export(info: info, settings: settings, to: url) { await recorder.add($0) }
            let values = await recorder.values
            #expect(values.last == 1)
            if format == .apng {
                #expect(values == values.sorted())
                #expect(values.count == settings.frameCount + 1)
                #expect(values.dropLast().allSatisfy { $0 < 1 })
            }
            if format == .webp {
                let data = try Data(contentsOf: url)
                var width: Int32 = 0, height: Int32 = 0, count: Int32 = 0, loops: Int32 = 0, duration: Int32 = 0
                #expect(data.withUnsafeBytes { LoopsmithWebPInspect($0.bindMemory(to: UInt8.self).baseAddress,data.count,&width,&height,&count,&loops,&duration) } == 1)
                #expect(count == 4 && loops == 3 && duration == 410)
                let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
                let original = try await generator.image(at: info.time(0.96)).image // the last sample, first in reverse
                let expected = try rgbaBytes(FrameProcessor.render(original, crop: Crop(),width:40,height:24))
                var decoded = [UInt8](repeating:0,count:expected.count)
                #expect(decoded.withUnsafeMutableBufferPointer { output in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to:UInt8.self).baseAddress,data.count,0,output.baseAddress,output.count) } } == 1)
                #expect(decoded == expected)
            } else {
                let source = try #require(CGImageSourceCreateWithURL(url as CFURL,nil))
                #expect(CGImageSourceGetCount(source) == 4)
                let props = CGImageSourceCopyProperties(source,nil)! as NSDictionary
                #expect(((props[kCGImagePropertyPNGDictionary] as? NSDictionary)?[kCGImagePropertyAPNGLoopCount] as? NSNumber)?.intValue == 3)
                let last = CGImageSourceCopyPropertiesAtIndex(source,3,nil)! as NSDictionary
                let png = last[kCGImagePropertyPNGDictionary] as! NSDictionary
                #expect(abs((png[kCGImagePropertyAPNGUnclampedDelayTime] as! NSNumber).doubleValue-0.29) < 0.001)
            }
        }
    }
}

private actor ProgressRecorder {
    private(set) var values: [Double] = []
    func add(_ value: Double) { values.append(value) }
}
