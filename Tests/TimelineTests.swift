import Foundation
import CoreGraphics

@main
struct TimelineTests {
    @MainActor
    static func main() async throws {
        checkHueAggregation()
        checkLayout()
        try checkMetal()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let frames = (1...9).map { folder.appendingPathComponent("Frame-0\($0).png") }
        try checkInspection(frames)
        try await checkTransport(frames)
        try await checkPQ(folder.appendingPathComponent("PQSteps.mp4"))
        let video = folder.appendingPathComponent("Scene-colors.mp4")
        let reference = folder.appendingPathComponent("Reference.mp4")

        for source in [TimelineSource(media: .sequence(frames), duration: 9, fps: 1),
                       TimelineSource(media: .video(video), duration: 9, fps: 30),
                       TimelineSource(media: .video(reference), duration: 4, fps: 24)] {
            var strips: TimelineStrips?
            await source.sampleColors { strips = $0 }
            guard let strips else { fatalError("Missing colors") }
            let strip = strips.dominant
            guard let data = strip.dataProvider?.data else { fatalError("Missing strip pixels") }
            precondition(strips.mean.width == strip.width)
            precondition(strip.width == source.sampleCount && strip.height == 1)
            let bytes = CFDataGetBytePtr(data)!
            for channel in 0..<3 {
                let x = strip.width * (1 + 2 * channel) / 6
                let rgb = (0...2).map { bytes[4 * x + $0] }
                print("Sample", x, "of", strip.width, "RGB", rgb)
                fflush(stdout)
                if source.duration == 9 {
                    // Video decoders can convert between different RGB primaries.
                    precondition(rgb[channel] > 220)
                    for other in 0..<3 where other != channel {
                        precondition(rgb[other] < 85)
                    }
                }
            }
        }
        let long = TimelineSource(media: .video(video), duration: 7200, fps: 60)
        precondition(long.sampleCount == 1024)

        let engine = MediaEngine()
        engine.loadSequence(urls: frames, side: .a)
        engine.seekToPosition(0.5)
        precondition(engine.seekPosition == 0.5 && engine.sequenceA?.index == 4)
        engine.seekToPosition(1.2)
        precondition(engine.seekPosition == 1 && engine.currentFrame == 8)
        engine.stepBackward()
        precondition(engine.sequenceA?.index == 7)
        engine.loadImage(url: frames[0], side: .a)
        precondition(engine.sequenceA == nil && engine.duration == 0 && !engine.hasTimeline)
        engine.loadVideo(url: video, side: .b)
        try await waitForDuration(9, engine)
        engine.seekToPosition(0.5)
        precondition(engine.currentFrame == 135 && engine.seekPosition == 0.5)
        engine.loadVideo(url: reference, side: .a)
        for _ in 0..<250 where abs(engine.frameRateA - 24) > 0.001 {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(abs(engine.frameRateA - 24) < 0.001 && engine.duration == 9 && abs(engine.timelineFPS - 30) < 0.001)
        engine.nudgeOffset(-30)
        precondition(engine.videoTiming(.b)!.frameTime(0.3).seconds == 0)
        engine.nudgeOffset(60)
        precondition(abs(engine.videoTiming(.b)!.frameTime(2).seconds - 3) < 0.001)
        engine.nudgeOffset(-30)
        engine.seekToPosition(0.9)
        precondition(engine.currentFrame == 243)
        engine.unloadMedia(side: .b)
        precondition(engine.duration == 4 && engine.currentFrame == 95)
        engine.seekToFrame(48)
        precondition(engine.currentFrame == 48)
        engine.loadVideo(url: video, side: .a)
        engine.loadImage(url: frames[0], side: .a)
        try await Task.sleep(for: .milliseconds(250))
        precondition(engine.duration == 0 && engine.timelineSource == nil)
        print("Timeline checks passed")
    }

    static func checkLayout() {
        for width: CGFloat in [640, 750, 1050, 1600, 3200] {
            for height: CGFloat in [130, 244, 400, 900] {
                let area = CGSize(width: (width - 36) / 2, height: height)
                for fromLeft in [false, true] {
                    var layout = ScopePlacement(x: fromLeft ? 1 : 0)
                    for dx: CGFloat in [-4000, -50, 0, 85, 4000] {
                        for dy: CGFloat in [-4000, -20, 0, 120, 4000] {
                            let delta = CGSize(width: dx, height: dy)
                            let moved = layout.frame(in: area, move: delta)
                            layout.save(moved, in: area, resizing: false)
                            let rect = layout.frame(in: area, resize: delta, fromLeft: fromLeft)
                            precondition(rect.minX >= -0.001 && rect.minY >= 0)
                            precondition(rect.maxX <= area.width + 0.001 && rect.maxY <= area.height + 0.001)
                            precondition(rect.width >= 267.99 && rect.height >= 129.99)
                            layout.save(rect, in: area, resizing: true)
                            let saved = layout.frame(in: area)
                            precondition(abs(saved.minX - rect.minX) < 0.001 && abs(saved.minY - rect.minY) < 0.001)
                        }
                    }
                }
            }
        }
        let area = CGSize(width: 497, height: 515)
        var a = ScopePlacement(x: 0)
        let moved = a.frame(in: area, move: CGSize(width: 615, height: 232))
        a.save(moved, in: area, resizing: false)
        precondition(a.frame(in: area).origin == CGPoint(x: 137, y: 232))
        let b = ScopePlacement(x: 1)
        let enlarged = b.frame(in: area, resize: CGSize(width: -213, height: 161), fromLeft: true)
        precondition(enlarged == CGRect(x: 0, y: 0, width: 497, height: 425))
        print("Scope placement and resizing passed")
    }

    @MainActor
    static func checkInspection(_ frames: [URL]) throws {
        let engine = MediaEngine()
        engine.loadDropped([frames[0], frames[3]], dropSide: .a)
        guard let a = engine.imageA, let b = engine.imageB else { fatalError("Pair missing") }
        let view = CGSize(width: 720, height: 720)
        let point = CGPoint(x: 125, y: 430)
        let fitted = engine.fittedMediaSize(in: view)
        engine.zoomAtPoint(factor: 4, viewPoint: point, viewSize: view)
        let x = (point.x - view.width / 2) / fitted.width
        let y = (point.y - view.height / 2) / fitted.height
        precondition(abs(x - x / engine.zoom - engine.panOffset.x) < 0.001)
        precondition(abs(y - y / engine.zoom - engine.panOffset.y) < 0.001)
        engine.hdrOpen = true
        engine.hdr.view = .nitMap
        engine.hdr.split = true
        let split = engine.sliderPosition
        engine.activeDivider = 0.3
        precondition(engine.diagnosticSplit && engine.hdr.divider == 0.3 && engine.sliderPosition == split)
        engine.setHover(viewU: 0.5, viewV: 0.5)
        precondition(engine.loupeA != nil && engine.loupeB != nil && engine.scopeHDR && engine.scopesOpen)
        engine.scopesOpen = false
        precondition(!engine.hdrOpen && !engine.diagnosticSplit && engine.loupeA == nil && engine.loupeB == nil)
        precondition((engine.hoverSampleA?.rgba.x ?? 0) > 0.9 && (engine.hoverSampleB?.rgba.y ?? 0) > 0.9)
        engine.resetView()
        precondition(engine.zoom == 1 && engine.panOffset == .zero)
        for _ in ChannelMode.allCases { engine.cycleChannel() }
        precondition(engine.channelMode == .rgb)
        for metric in ErrorMetric.allCases {
            let value = metric.apply(a: .zero, b: .zero)
            precondition(value == .zero)
        }
        guard let same = ErrorAnalyzer.shared.analyze(a: a, b: a),
              let different = ErrorAnalyzer.shared.analyze(a: a, b: b) else { fatalError("Analysis failed") }
        precondition(same.stats.mae == 0 && different.stats.mae > 0.5)
        for category in ErrorCategory.allCases {
            precondition(different.global(category).isFinite && !different.top(category, fraction: 0.01).isEmpty)
        }
        #if FRAMEWISE_VMAF
        guard let scores = VMAFEngine.analyzeFrame(a: a, b: a) else { fatalError("Missing frame scores") }
        precondition(scores.adm > 0.99 && scores.vif.allSatisfy { $0 > 0.99 })
        #endif
        let source = TemporalSource.sequence(frames, 24)
        for metric in TemporalMetric.allCases where !metric.requiresVMAF || engine.vmafAvailable {
            guard let series = TemporalAnalyzer.scan(sourceA: source, sourceB: .still(a),
                    duration: Double(frames.count) / 24, fps: 24, detailed: true, metric: metric,
                    cancel: TemporalAnalyzer.Cancel(), progress: { _ in }) else { fatalError("Missing series for \\(metric)") }
            precondition(series.times.count == frames.count && series.values.allSatisfy { $0.isFinite })
            precondition(abs(series.times.last! - 8.0 / 24) < 0.0001)
            if metric == .vif || metric == .adm { precondition(series.values[0] > 0.99) }
            print(metric.label, series.values.first!, series.values.last!)
        }
        let uneven = TemporalSeries(times: [0, 0.1, 0.9], values: [0, 1, 0], events: [1], worst: 1, metric: .mae)
        precondition(abs(uneven.position(1, duration: 1) - 0.1) < 0.0001)
        let cancelled = TemporalAnalyzer.Cancel()
        cancelled.cancelled = true
        precondition(TemporalAnalyzer.scan(sourceA: source, sourceB: source, duration: 1, fps: 24,
                                          detailed: false, metric: .mae, cancel: cancelled, progress: { _ in }) == nil)
        print("Inspection checks passed")
    }

    static func checkHueAggregation() {
        let red = FrameColors.Pixel(255, 0, 0, 255)
        let cyan = FrameColors.Pixel(0, 255, 255, 255)
        let gray = FrameColors.Pixel(100, 100, 100, 255)
        func colors(_ pixels: [FrameColors.Pixel]) -> FrameColors {
            pixels.withUnsafeBytes { FrameColors(rgba: $0.bindMemory(to: UInt8.self)) }
        }
        let split = colors([red, cyan])
        precondition(split.mean == FrameColors.Pixel(127, 127, 127, 255))
        precondition(split.dominant == red || split.dominant == cyan)
        precondition(colors([cyan, red]).dominant == split.dominant)
        precondition(colors([cyan, red, cyan]).dominant == cyan)
        precondition(colors([gray, gray]).dominant == gray)
        let speck = colors(Array(repeating: gray, count: 99) + [red])
        precondition(speck.dominant == speck.mean)
        let seam = colors([.init(255, 45, 0, 255), .init(255, 0, 45, 255), cyan])
        precondition(seam.dominant.x == 255 && seam.dominant.y == seam.dominant.z)
        print("Equal red and cyan — mean", split.mean, "dominant", split.dominant)
    }

    @MainActor
    static func waitForDuration(_ seconds: Double, _ engine: MediaEngine) async throws {
        for _ in 0..<250 where engine.duration != seconds {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(engine.duration == seconds)
    }
}
