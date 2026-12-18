import AVFoundation
import CoreImage
import Metal

extension TimelineTests {
    @MainActor static func checkTransport(_ frames: [URL]) async throws {
        let engine = MediaEngine()
        engine.loadSequence(urls: frames, side: .a)
        engine.sequenceFrameRate = 4
        engine.seekToFrame(4)
        engine.shuttleKey(-1)
        precondition(engine.shuttleRate == -1 && engine.isPlaying)
        try await Task.sleep(for: .milliseconds(325))
        engine.pause()
        precondition(engine.currentFrame < 4 && engine.currentFrame == engine.sequenceA?.index)
        engine.shuttleKey(1)
        engine.shuttleKey(1)
        precondition(engine.shuttleRate == 2)
        engine.pause()
        engine.seekToFrame(0)
        for i in 0..<18 {
            engine.shuttle(1.0 + Double(i) / 100)
            try await Task.sleep(for: .milliseconds(20))
        }
        engine.pause()
        precondition(engine.currentFrame > 0)
        engine.loopStart = 0.5
        engine.loopEnd = 1.5
        engine.loopEnabled = true
        engine.seekToFrame(2)
        engine.shuttle(-1)
        try await Task.sleep(for: .milliseconds(180))
        engine.pause()
        precondition((2..<6).contains(engine.currentFrame))
        engine.shuttle(50)
        engine.unloadMedia(side: .a)
        precondition(!engine.isPlaying && engine.shuttleRate == 0)
        precondition(JogMath.rate(0) == 0 && abs(JogMath.rate(2.65) - 50) < 0.001)
        precondition(JogMath.rate(-1) < 0 && JogMath.rate(-1) == -JogMath.rate(1))
        precondition(abs(JogMath.arc(from: 3.1, to: -3.1) - 0.0831853) < 0.00001)
        precondition(JogMath.wrapped(-2.1, start: 1, end: 3) == 1.9)
        for pos in [0.0, 0.2, 0.5, 0.99, 1] {
            for zoom in [1.0, 4, 16, 128, 54000] {
                let v = JogMath.window(position: pos, zoom: zoom)
                precondition(v.contains(pos) && v.lowerBound >= 0 && v.upperBound <= 1)
                precondition(abs(v.upperBound - v.lowerBound - 1 / zoom) < 1e-10)
            }
        }
        print("Jog, shuttle, loops and frame windows passed")
    }

    @MainActor static func checkPQ(_ url: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("Skipping HEVC pattern without libx265")
            return
        }
        let engine = MediaEngine()
        engine.loadVideo(url: url, side: .a)
        try await waitForDuration(3, engine)
        let signal = engine.signalA
        precondition(signal.isPQ && signal.primaries == "Rec.2020" && signal.bits == 10)
        precondition(signal.maxCLL == 10000 && signal.maxFALL == 3000 && signal.masterPeak == 10000)
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .video).first!
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            ])
        reader.add(output)
        precondition(reader.startReading())
        let image = CIImage(cvPixelBuffer: CMSampleBufferGetImageBuffer(output.copyNextSampleBuffer()!)!)
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        for (index, expected) in [100.0, 203, 1000, 10000].enumerated() {
            var pixel = SIMD4<Float>.zero
            ScopeSampler.context.render(
                image, toBitmap: &pixel, rowBytes: 16,
                bounds: CGRect(x: 80 + index * 160, y: 180, width: 1, height: 1), format: .RGBAf,
                colorSpace: space)
            let nits = Double(pixel.x) * signal.scale(engine.hdr)
            precondition(abs(nits - expected) < expected * 0.01)
        }
        print("10-bit PQ calibration, Rec.2020, mastering and content light data passed")
    }

    static func checkMetal() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Metal required")
        }
        let library = try device.makeLibrary(source: metalShaderSource, options: nil)
        let pipeline = try device.makeComputePipelineState(
            function: library.makeFunction(name: "measureFrame")!)
        let render = MTLRenderPipelineDescriptor()
        render.vertexFunction = library.makeFunction(name: "vertexMain")
        render.fragmentFunction = library.makeFunction(name: "fragmentMain")
        render.colorAttachments[0].pixelFormat = .rgba32Float
        let viewer = try device.makeRenderPipelineState(descriptor: render)
        let w = 17
        let h = 9
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = device.makeTexture(descriptor: desc)!
        let target = device.makeTexture(descriptor: desc)!
        let region = MTLRegionMake2D(0, 0, w, h)
        var u = Uniforms()
        u.hasMediaA = 1
        u.viewportSize = SIMD2(Float(w), Float(h))
        u.showSlider = 0
        u.pixelInspect = 0
        u.scopeHDR = 1
        u.scaleA = 203
        u.scaleB = 100
        u.diffuse = 203
        u.peak = 1000
        u.blackFloor = 0.005
        u.divider = -1
        func upload(_ levels: [Float]) {
            let rgba = levels.map { SIMD4<Float>($0, $0, $0, 1) }
            rgba.withUnsafeBytes {
                tex.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 16)
            }
        }
        func measure(_ b: Bool = false) -> ScopeData {
            let read = ScopeReadback(texture: tex, hdr: u.scopeHDR != 0, output: u.scopeOutput != 0)!
            let cb = queue.makeCommandBuffer()!
            let encoder = cb.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipeline)
            read.encode(encoder, texture: tex, uniforms: u, sideB: b)
            encoder.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            precondition(cb.status == .completed)
            return read.finish()
        }
        func draw(_ view: HDRView) -> SIMD4<Float> {
            u.hdrView = Int32(view.rawValue)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].storeAction = .store
            let cb = queue.makeCommandBuffer()!
            let e = cb.makeRenderCommandEncoder(descriptor: pass)!
            e.setRenderPipelineState(viewer)
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            var noHighlights = SIMD4<Float>.zero
            e.setFragmentBytes(&noHighlights, length: 16, index: 1)
            e.setFragmentTexture(tex, index: 0)
            e.setFragmentTexture(tex, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            precondition(cb.status == .completed)
            var out = SIMD4<Float>.zero
            target.getBytes(&out, bytesPerRow: 16, from: MTLRegionMake2D(2, 2, 1, 1), mipmapLevel: 0)
            return out
        }
        var previous = 0
        for level: Float in [0.18, 1, 2, 4, 8] {
            upload(Array(repeating: level, count: w * h))
            let data = measure()
            let bin = data.histL.firstIndex(where: { $0 > 0 })!
            print("Linear", level, "nits", data.peak, "bin", bin)
            precondition(bin > previous && abs(data.peak - Double(level) * 203) < 0.02)
            previous = bin
            for image in [data.waveform, data.vectorscope, data.cie, data.parade] {
                precondition((image.dataProvider!.data! as Data).contains { $0 != 0 })
            }
        }
        let clip = draw(.clipping)
        precondition(clip.x == 1 && clip.y < 0.1 && clip.z > 0.5)
        precondition(draw(.falseColor).z < 0.2 && draw(.nitMap).x > 0.9)
        precondition(draw(.gamut).x == draw(.gamut).y)
        u.divider = 0.5
        precondition(draw(.clipping).y > 1)
        u.scopeOutput = 1
        u.tonemapMode = 3
        precondition(abs(measure().peak - 203) < 0.1)
        u.hdrMap = 1
        u.rolloff = 0.5
        let rolled = measure().peak
        precondition(rolled > 800 && rolled <= 1001)
        upload(Array(repeating: 0, count: w * h))
        let floor = measure()
        precondition(abs(floor.average - Double(u.blackFloor)) < 0.00001)
        u.scopeOutput = 0
        u.scopeHDR = 0
        upload(Array(repeating: 0.18, count: w * h))
        let expected = Int(((1.055 * pow(0.18, 1.0 / 2.4) - 0.055) * 255).rounded())
        precondition(measure().histL.firstIndex(where: { $0 > 0 }) == expected)
        u.scopeHDR = 1
        upload(Array(repeating: 0, count: w * h - 1) + [8])
        let spike = measure(true)
        precondition(
            abs(spike.average - 800 / Double(w * h)) < 0.001 && spike.minimum == 0
                && abs(spike.peak - 800) < 0.001)
        precondition(abs(HDRMath.pq(1000) - 0.751827) < 0.00001)
        precondition(abs(HDRMath.pqScale - 203) < 1 || abs(HDRMath.pqScale - 100) < 1)
        precondition(HDRMath.gamut(SIMD4(1, 0, 0, 1)) == "709")
        precondition(HDRMath.gamut(SIMD4(1.22474, -0.04206, -0.01964, 1)) == "P3")
        print("GPU source/output, HDR overlays, scope traces and single-pixel peaks passed")
    }
}
