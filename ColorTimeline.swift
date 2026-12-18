import AVFoundation
import ImageIO
import SwiftUI

/// Both renderings come from the same thumbnails, so changing the display
/// mode never triggers another scan.
struct TimelineStrips: Sendable {
    let dominant: CGImage
    let mean: CGImage
}

struct FrameColors {
    typealias Pixel = SIMD4<UInt8>
    let dominant: Pixel
    let mean: Pixel

    private struct Bucket {
        var red = 0, green = 0, blue = 0
        var weight = 0

        mutating func add(_ r: Int, _ g: Int, _ b: Int, weight w: Int) {
            red += r * w
            green += g * w
            blue += b * w
            weight += w
        }

        mutating func merge(_ other: Bucket, factor: Int) {
            red += other.red * factor
            green += other.green * factor
            blue += other.blue * factor
            weight += other.weight * factor
        }

        var color: Pixel {
            Pixel(UInt8(red / weight), UInt8(green / weight), UInt8(blue / weight), 255)
        }
    }

    /// Find a peak on the hue circle. Weight by chroma so gray pixels and
    /// shadow noise don't dominate, then average only the winning neighborhood.
    /// The five-bin window spans 75°, so complementary hues never share a vote.
    init(rgba: UnsafeBufferPointer<UInt8>) {
        let count = 24
        var hues = [Bucket](repeating: Bucket(), count: count)
        var all = Bucket()
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            all.add(r, g, b, weight: 1)
            let high = max(r, g, b)
            let chroma = high - min(r, g, b)
            guard chroma >= 12 else { continue }

            // HSV hue in sextants, wrapping red across the 0°/360° boundary.
            let hue: Double
            if high == r { hue = Double(g - b) / Double(chroma) }
            else if high == g { hue = 2 + Double(b - r) / Double(chroma) }
            else { hue = 4 + Double(r - g) / Double(chroma) }
            let bin = (Int((hue * 4).rounded()) + count) % count
            hues[bin].add(r, g, b, weight: chroma)
        }

        var peak = Bucket()
        for center in hues.indices {
            var window = Bucket()
            for offset in -2...2 {
                window.merge(hues[(center + offset + count) % count], factor: 3 - abs(offset))
            }
            // Stable ties for equally represented opposing colors.
            if window.weight > peak.weight { peak = window }
        }
        mean = all.color
        // Ignore isolated colored specks on an otherwise neutral frame.
        dominant = peak.weight >= all.weight * 3 * 6 ? peak.color : mean
    }
}

/// One immutable snapshot per load. Seeking and resizing never restart sampling.
struct TimelineSource: Identifiable, Sendable {
    enum Media: Sendable {
        case video(URL)
        case sequence([URL])
    }

    let id = UUID()
    let media: Media
    let duration: Double
    let fps: Double

    var sampleCount: Int {
        switch media {
        case .video: return Int(min(1024, max(1, (duration * fps).rounded())))
        case .sequence(let urls): return min(1024, urls.count)
        }
    }

    /// Build a small overview first, then fill in detail. Only one thumbnail is
    /// decoded at a time, independently of the AVPlayers and Metal renderer.
    func sampleColors(update: @MainActor @Sendable (TimelineStrips) -> Void) async {
        guard duration.isFinite, duration > 0, fps.isFinite, fps > 0 else { return }
        let count = sampleCount
        guard count > 0 else { return }
        let generator: AVAssetImageGenerator?
        if case .video(let url) = media {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.maximumSize = CGSize(width: 64, height: 64)
            // Exact frames on short clips. For long clips, allow a nearby
            // keyframe within the same sample interval to reduce seek work.
            let interval = duration / Double(count)
            let tolerance = CMTime(seconds: interval * fps < 2 ? 0 : interval * 0.45,
                                   preferredTimescale: 60000)
            gen.requestedTimeToleranceBefore = tolerance
            gen.requestedTimeToleranceAfter = tolerance
            generator = gen
        } else {
            generator = nil
        }

        var samples = [FrameColors?](repeating: nil, count: count)
        let strideSize = max(1, count / 64)
        let overview = Array(stride(from: 0, to: count, by: strideSize))
        let detail = (0..<count).filter { !$0.isMultiple(of: strideSize) }
        for pass in [overview, detail] where !pass.isEmpty {
            for (step, index) in pass.enumerated() {
                guard !Task.isCancelled else { return }
                let fraction = (Double(index) + 0.5) / Double(count)
                switch media {
                case .video:
                    let time = CMTime(seconds: fraction * duration, preferredTimescale: 600000)
                    if let frame = try? await generator?.image(at: time) {
                        samples[index] = Self.frameColors(frame.image)
                    }
                case .sequence(let urls):
                    let url = urls[Int(fraction * Double(urls.count))]
                    samples[index] = autoreleasepool {
                        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceThumbnailMaxPixelSize: 64
                              ] as CFDictionary) else { return nil }
                        return Self.frameColors(image)
                    }
                }
                if (step + 1).isMultiple(of: strideSize == 1 ? 16 : 64) || step == pass.count - 1 {
                    guard !Task.isCancelled else { return }
                    if let dominant = Self.strip(samples, color: \.dominant),
                       let mean = Self.strip(samples, color: \.mean) {
                        await update(TimelineStrips(dominant: dominant, mean: mean))
                    }
                }
            }
        }
    }

    /// Uniformly downsample into display RGB, with alpha over black.
    private static func frameColors(_ image: CGImage) -> FrameColors? {
        let size = 32
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        return withExtendedLifetime(context) {
            FrameColors(rgba: UnsafeBufferPointer(start: pixels, count: size * size * 4))
        }
    }

    /// Stretch a one-pixel-high image across the track. Missing samples hold
    /// the previous color so failed decodes never shift later scene boundaries.
    private static func strip(_ samples: [FrameColors?], color: KeyPath<FrameColors, FrameColors.Pixel>) -> CGImage? {
        guard var last = samples.lazy.compactMap({ $0 }).first else { return nil }
        let pixels = samples.map { sample in
            last = sample ?? last
            return last[keyPath: color]
        }
        let bytes = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: samples.count, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytes.count, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Scrubber

struct ColorTimeline: View {
    @ObservedObject var engine: MediaEngine
    @AppStorage("boostTimelineColors") private var boostColors = false
    @AppStorage("dominantTimelineColors") private var useDominant = true
    @State private var strips: TimelineStrips?
    @State private var hover: CGFloat?
    @State private var resumeAfterDrag = false
    @State private var resumeRate = 0.0
    @State private var dragWindow: ClosedRange<Double>?
    private var maxZoom: Double { max(1, engine.duration * engine.timelineFPS / 8) }

    private var zoomControls: some View {
        HStack(spacing: 5) {
            Button { engine.timelineZoom = max(1,engine.timelineZoom/4) } label: {
                Image(systemName:"minus").frame(width:18,height:24)
            }.disabled(engine.timelineZoom <= 1).help("Zoom timeline out")
            Button { engine.timelineZoom = 1 } label: {
                if engine.timelineZoom <= 1 { Image(systemName:"timeline.selection") }
                else { Text(String(format:"%.0f×",engine.timelineZoom)).font(.caption.monospacedDigit()) }
            }.help("Show full timeline").accessibilityLabel("Show full timeline")
            Button { engine.timelineZoom = min(maxZoom, engine.timelineZoom*4) } label: {
                Image(systemName:"plus").frame(width:18,height:24)
            }.disabled(engine.timelineZoom >= maxZoom).help("Zoom timeline in to frames")
        }.buttonStyle(.plain)
    }
    @GestureState private var dragging = false

    var body: some View {
        HStack(spacing: 14) {
            Text(engine.currentTimeString)
                .foregroundStyle(Theme.text)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let visible = dragWindow ?? JogMath.window(position: engine.seekPosition, zoom: min(maxZoom,engine.timelineZoom))
                let span = visible.upperBound - visible.lowerBound
                let position = width * (engine.seekPosition-visible.lowerBound) / span
                let frames = engine.duration * engine.timelineFPS
                ZStack(alignment: .leading) {
                    track(visible)
                    if span < 1 && frames > 0 && frames*span <= width/7 {
                        Canvas { ctx,size in
                            let first = Int(ceil(visible.lowerBound*frames))
                            let last = Int(floor(visible.upperBound*frames))
                            guard first <= last else { return }
                            for i in first...last {
                                let x = width * (Double(i)/frames-visible.lowerBound)/span
                                ctx.fill(Path(CGRect(x:x,y:0,width:1,height:18)),with:.color(.white.opacity(0.7)))
                                ctx.fill(Path(CGRect(x:x+1,y:0,width:1,height:18)),with:.color(.black.opacity(0.5)))
                            }
                        }.frame(height:18)
                    }
                    if engine.loopEnabled && engine.hasLoopRegion && engine.duration > 0 {
                        let start = width * max(0,(engine.loopStart / engine.duration-visible.lowerBound)/span)
                        let end = width * min(1,(engine.loopEnd / engine.duration-visible.lowerBound)/span)
                        if end > start {
                            Capsule().fill(Theme.sideB).frame(width:max(2,end-start),height:2)
                                .offset(x:start,y:12)
                        }
                    }
                    if let hover {
                        Rectangle().fill(.white.opacity(0.7)).frame(width: 1, height: 20)
                            .offset(x: hover)
                        let time = (visible.lowerBound + hover/width*span)*engine.duration
                        Text(span < 1 ? "Frame " + String(min(max(0,Int(frames.rounded())-1),Int(time*engine.timelineFPS))) : engine.formatTime(time))
                            .fixedSize()
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Theme.panel, in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
                            .frame(width: 100)
                            .offset(x: min(max(0, width - 100), max(0, hover - 50)), y: -31)
                            .allowsHitTesting(false)
                    }
                    Capsule().fill(.white)
                        .frame(width: dragging ? 7 : 5, height: dragging ? 30 : 26)
                        .overlay(Capsule().stroke(.black.opacity(0.65), lineWidth: 1))
                        .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
                        .offset(x: position - (dragging ? 3.5 : 2.5))
                }
                .frame(width: width, height: proxy.size.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hover = min(width, max(0, point.x))
                    case .ended: hover = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        if engine.isPlaying {
                            resumeAfterDrag = true
                            resumeRate = engine.shuttleRate
                            engine.pause()
                        }
                        if dragWindow == nil { dragWindow = visible }
                        let x = min(1,max(0,value.location.x/width))
                        let t = visible.lowerBound + x*span
                        if span < 1 && frames > 0 {
                            engine.seekToPosition(floor(t*frames)/frames)
                        } else { engine.seekToPosition(t) }
                    }
                    .onEnded { _ in
                        dragWindow = nil
                        if resumeAfterDrag {
                            if resumeRate != 0 { engine.shuttle(resumeRate) } else { engine.play() }
                        }
                        resumeAfterDrag = false
                    })
                .contextMenu {
                    Picker("Timeline Colors", selection: $useDominant) {
                        Text("Dominant Hue").tag(true)
                        Text("Whole Frame Mean").tag(false)
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Boost Timeline Colors", isOn: $boostColors)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(engine.currentTimeString) of \(engine.durationString)")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: engine.stepForward()
                    case .decrement: engine.stepBackward()
                    @unknown default: break
                    }
                }
            }
            .frame(height: 32)
            Text(engine.durationString)
                .foregroundStyle(.secondary)
            zoomControls
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .task(id: engine.timelineSource?.id, priority: .utility) {
            guard !Task.isCancelled else { return }
            strips = nil
            guard let source = engine.timelineSource else { return }
            await source.sampleColors { result in
                guard !Task.isCancelled, engine.timelineSource?.id == source.id else { return }
                strips = result
            }
        }
    }

    private func track(_ visible: ClosedRange<Double>) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape.fill(Theme.panel2)
            .overlay {
                if let strips {
                    let strip = useDominant ? strips.dominant : strips.mean
                    // Crop to the visible texels first. Even a multi-hour zoom
                    // never creates a full-length, millions-of-points view.
                    let start = visible.lowerBound*Double(strip.width)
                    let length = (visible.upperBound-visible.lowerBound)*Double(strip.width)
                    let crop = CGRect(x:start,y:0,width:length,height:1).integral
                    Canvas { context, size in
                        let visibleStrip = strip.cropping(to: crop) ?? strip
                        let target = CGRect(x: -(start-crop.minX)*size.width/length, y: 0,
                                            width: size.width*crop.width/length, height: size.height)
                        context.draw(Image(decorative: visibleStrip, scale: 1), in: target)
                    }
                    .saturation(boostColors ? 2.4 : 1)
                    .contrast(boostColors ? 1.12 : 1)
                    .clipShape(shape)
                }
            }
            .overlay(shape.strokeBorder(.white.opacity(0.22)))
            .frame(height: 18)
    }
}
