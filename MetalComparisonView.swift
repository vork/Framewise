import SwiftUI
import MetalKit
import CoreImage
import AVFoundation

/// Max analyzer rects we'll pass to the shader in one frame. Anything past
/// this cap is culled by score. The cap is small on purpose — beyond ~32 the
/// outlines start to merge visually anyway, and the per-fragment loop in the
/// shader scales linearly.
let kMaxHighlightRects: Int = 32

// MARK: - NSViewRepresentable

struct MetalComparisonView: NSViewRepresentable {
    let engine: MediaEngine

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine)
    }

    func makeNSView(context: Context) -> ComparisonMTKView {
        let view = context.coordinator.createView()
        return view
    }

    func updateNSView(_ nsView: ComparisonMTKView, context: Context) {
        // Engine reference doesn't change; Metal view reads from it directly
    }
}

// MARK: - Custom MTKView with mouse handling

class ComparisonMTKView: MTKView {
    weak var engine: MediaEngine?
    weak var coordinator: MetalComparisonView.Coordinator?

    private var isDraggingSlider = false
    private var isDraggingPan = false
    private var lastMousePoint: CGPoint = .zero

    override var acceptsFirstResponder: Bool { true }

    // Track which cursor is set
    private var isOpenHandCursor = false

    // Drag-and-drop state
    var dropSide: MediaSide? = nil  // which side is highlighted during drag

    /// Last hover texCoord (post aspect/zoom/pan), in [0,1]² when the cursor
    /// is over the image and `nil` otherwise. Read by the renderer to refresh
    /// the readout when a new video frame arrives.
    private(set) var lastHoverTexCoord: SIMD2<Float>?

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        registerForDraggedTypes([.fileURL])
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        lastHoverTexCoord = nil
        guard let engine else { return }
        Task { @MainActor in engine.clearHover() }
    }

    /// Convert a mouse location in view coordinates into the same texCoord
    /// space that the vertex shader produces (post aspect-fit / zoom / pan),
    /// then push the result into the engine for sampling.
    func updateHover(at loc: CGPoint) {
        guard let engine, bounds.width > 0, bounds.height > 0 else { return }

        var u = Double(loc.x / bounds.width)
        var v = Double(loc.y / bounds.height)

        let viewAR = Double(bounds.width / bounds.height)
        let videoAR = engine.referenceAspectRatio
        if viewAR > videoAR {
            let scale = videoAR / viewAR
            u = (u - 0.5) / scale + 0.5
        } else {
            let scale = viewAR / videoAR
            v = (v - 0.5) / scale + 0.5
        }
        u = (u - 0.5) / engine.zoom + 0.5 + Double(engine.panOffset.x)
        v = (v - 0.5) / engine.zoom + 0.5 + Double(engine.panOffset.y)

        if u >= 0, u < 1, v >= 0, v < 1 {
            lastHoverTexCoord = SIMD2<Float>(Float(u), Float(v))
            Task { @MainActor in engine.setHover(viewU: u, viewV: v) }
        } else {
            lastHoverTexCoord = nil
            Task { @MainActor in engine.clearHover() }
        }
    }

    // MARK: - Drag and Drop

    /// Read all file URLs from a drag, filter to media we support, preserving
    /// the user's drop order.
    private func mediaURLs(from info: NSDraggingInfo) -> [URL] {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return [] }
        // Folders are kept too — they may contain an image sequence.
        return items.filter { MediaType.isSupported($0) || SequenceScan.isDirectory($0) }
    }

    private func sideForDrag(_ info: NSDraggingInfo) -> MediaSide {
        let loc = convert(info.draggingLocation, from: nil)
        return loc.x < bounds.width / 2 ? .a : .b
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !mediaURLs(from: sender).isEmpty else { return [] }
        dropSide = sideForDrag(sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !mediaURLs(from: sender).isEmpty else { dropSide = nil; return [] }
        dropSide = sideForDrag(sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropSide = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropSide = nil }
        let urls = mediaURLs(from: sender)
        guard !urls.isEmpty, let engine else { return false }

        // The engine decides still vs. A/B pair vs. sequence vs. folder based on
        // what was dropped; drop position picks the side for single/sequence loads.
        let side = sideForDrag(sender)
        Task { @MainActor in engine.loadDropped(urls, dropSide: side) }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard let engine else { return }
        let loc = convert(event.locationInWindow, from: nil)
        let normX = loc.x / bounds.width
        let sliderX = engine.activeDivider

        if engine.canDivide && abs(normX - sliderX) < 0.025 {
            isDraggingSlider = true
            NSCursor.resizeLeftRight.set()
        } else {
            isDraggingPan = true
            lastMousePoint = loc
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let engine else { return }
        let loc = convert(event.locationInWindow, from: nil)

        if isDraggingSlider {
            let newPos = max(0.01, min(0.99, loc.x / bounds.width))
            engine.activeDivider = newPos
        } else if isDraggingPan {
            let fitted = engine.fittedMediaSize(in: bounds.size)
            let dx = (loc.x - lastMousePoint.x) / fitted.width
            let dy = (loc.y - lastMousePoint.y) / fitted.height
            lastMousePoint = loc
            engine.panOffset = CGPoint(x: engine.panOffset.x - dx / engine.zoom,
                                       y: engine.panOffset.y - dy / engine.zoom)
        }
        updateHover(at: loc)
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingSlider = false
        isDraggingPan = false
        let loc = convert(event.locationInWindow, from: nil)
        updateCursorForPosition(loc)
        updateHover(at: loc)
    }

    override func mouseMoved(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        updateCursorForPosition(loc)
        updateHover(at: loc)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let engine else { return }
        let loc = convert(event.locationInWindow, from: nil)

        // Use scrollingDeltaY for zoom
        var factor: Double
        if event.hasPreciseScrollingDeltas {
            factor = 1.0 + Double(event.scrollingDeltaY) * 0.005
        } else {
            factor = 1.0 + Double(event.scrollingDeltaY) * 0.05
        }
        factor = max(0.8, min(1.25, factor))

        engine.zoomAtPoint(factor: factor, viewPoint: loc, viewSize: bounds.size)
        updateHover(at: loc)
    }

    override func magnify(with event: NSEvent) {
        guard let engine else { return }
        let loc = convert(event.locationInWindow, from: nil)
        let factor = 1.0 + Double(event.magnification)
        engine.zoomAtPoint(factor: factor, viewPoint: loc, viewSize: bounds.size)
        updateHover(at: loc)
    }

    override func keyDown(with event: NSEvent) {
        // Let the SwiftUI key handlers deal with it
        super.keyDown(with: event)
    }

    private func updateCursorForPosition(_ loc: CGPoint) {
        guard let engine else {
            NSCursor.arrow.set()
            return
        }
        let normX = loc.x / bounds.width
        if engine.canDivide && abs(normX - engine.activeDivider) < 0.025 {
            NSCursor.resizeLeftRight.set()
            isOpenHandCursor = false
        } else if engine.zoom > 1.05 {
            NSCursor.openHand.set()
            isOpenHandCursor = true
        } else {
            NSCursor.arrow.set()
            isOpenHandCursor = false
        }
    }
}

// MARK: - Coordinator (Metal rendering)

extension MetalComparisonView {
    @MainActor
    class Coordinator: NSObject, MTKViewDelegate {
        let engine: MediaEngine
        var device: MTLDevice!
        var commandQueue: MTLCommandQueue!
        var pipelineState: MTLRenderPipelineState!
        var ciContext: CIContext!

        // Intermediate textures (rendered from CIImage, sampled in comparison pass)
        var textureA: MTLTexture?
        var textureB: MTLTexture?
        var textureSizeA: CGSize = .zero
        var textureSizeB: CGSize = .zero

        // Tracks the last image-version uploaded into textureA/B so we re-render
        // the static image only when the user loads a new file.
        var renderedImageVersionA: Int = -1
        var renderedImageVersionB: Int = -1

        // Placeholder 1x1 black texture for when no video is loaded
        var placeholderTexture: MTLTexture!

        init(engine: MediaEngine) {
            self.engine = engine
            super.init()
        }

        func createView() -> ComparisonMTKView {
            guard let device = MTLCreateSystemDefaultDevice() else {
                fatalError("Metal is not supported on this device")
            }
            self.device = device
            self.commandQueue = device.makeCommandQueue()!

            // CIContext for color-managed pixel buffer → texture rendering
            // Keep inspection textures linear through comparison and tone mapping.
            self.ciContext = CIContext(mtlDevice: device, options: [
                .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                .cacheIntermediates: false
            ])

            // Create render pipeline
            do {
                let library = try device.makeLibrary(source: metalShaderSource, options: nil)
                if let fn = library.makeFunction(name: "measureFrame") {
                    scopePipeline = try device.makeComputePipelineState(function: fn)
                }
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = library.makeFunction(name: "vertexMain")
                desc.fragmentFunction = library.makeFunction(name: "fragmentMain")
                desc.colorAttachments[0].pixelFormat = .rgba16Float
                pipelineState = try device.makeRenderPipelineState(descriptor: desc)
            } catch {
                fatalError("Failed to create Metal pipeline: \(error)")
            }

            // Placeholder texture
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
            desc.usage = [.shaderRead]
            placeholderTexture = device.makeTexture(descriptor: desc)!

            // Create MTKView
            let view = ComparisonMTKView(frame: .zero, device: device)
            view.engine = engine
            view.coordinator = self
            view.delegate = self
            view.colorPixelFormat = .rgba16Float
            // Match Theme.bg (#0B0B0F) so letterbox bars blend into the canvas.
            view.clearColor = MTLClearColor(red: 0.043, green: 0.043, blue: 0.059, alpha: 1)
            view.framebufferOnly = true
            view.preferredFramesPerSecond = 120 // Match ProMotion if available

            // The final shader encodes its output for the extended sRGB layer.
            if let metalLayer = view.layer as? CAMetalLayer {
                metalLayer.wantsExtendedDynamicRangeContent = true
                metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedSRGB)
            }

            return view
        }

        // MARK: - MTKViewDelegate

        nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            // Nothing to do; we use drawableSize each frame
        }

        nonisolated func draw(in view: MTKView) {
            // Bridge to MainActor since engine is @MainActor
            MainActor.assumeIsolated {
                self.performDraw(in: view)
            }
        }

        // Track transforms use a top-left origin. Convert into Core Image's
        // bottom-left coordinates, then normalize the transformed extent.
        private func orientedFrame(_ buffer: CVPixelBuffer, transform: CGAffineTransform) -> CIImage {
            let frame = CIImage(cvPixelBuffer: buffer)
            guard !transform.isIdentity else { return frame }
            let flip = CGAffineTransform(scaleX: 1, y: -1)
            let result = frame.transformed(by: flip.concatenating(transform).concatenating(flip))
            return result.transformed(by: CGAffineTransform(translationX: -result.extent.minX,
                                                            y: -result.extent.minY))
        }

        private var scopePipeline: MTLComputePipelineState?
        private var needsScopes = true
        private var readingScopes = false
        private var lastScopes = 0.0
        private var previous: Uniforms?

        private func updateScopes(_ cb: MTLCommandBuffer, _ u: Uniforms) {
            guard engine.scopesOpen, let scopePipeline else { needsScopes = true; return }
            if previous != u { needsScopes = true }
            guard needsScopes, !readingScopes, CACurrentMediaTime() - lastScopes >= 1.0 / 24 else { return }
            func make(_ texture: MTLTexture?, _ b: Bool) -> ScopeReadback? {
                guard let texture, let readback = ScopeReadback(texture: texture, hdr: u.scopeHDR != 0,
                    output: u.scopeOutput != 0), let encoder = cb.makeComputeCommandEncoder() else { return nil }
                encoder.setComputePipelineState(scopePipeline)
                readback.encode(encoder, texture: texture, uniforms: u, sideB: b)
                encoder.endEncoding()
                return readback
            }
            let a = make(textureA, false), b = make(textureB, true)
            guard a != nil || b != nil else { return }
            let generation = engine.mediaGeneration
            previous = u
            needsScopes = false
            readingScopes = true
            lastScopes = CACurrentMediaTime()
            cb.addCompletedHandler { [weak self] buffer in
                let ok = buffer.status == .completed
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let da = ok ? a?.finish() : nil
                    let db = ok ? b?.finish() : nil
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.readingScopes = false
                        guard ok, generation == self.engine.mediaGeneration else { self.needsScopes = true; return }
                        self.engine.scopeDataA = da
                        self.engine.scopeDataB = db
                    }
                }
            }
        }

        private func performDraw(in view: MTKView) {
            guard let drawable = view.currentDrawable,
                  let rpd = view.currentRenderPassDescriptor else { return }

            let cb = commandQueue.makeCommandBuffer()!
            let drawableSize = view.drawableSize

            // Update texture A based on what's loaded on side A.
            var newFrameA = false
            switch engine.mediaKindA {
            case .video:
                if engine.latestCIImageA == nil { textureA = nil }
                if engine.videoReady(.a), let itemTime = engine.playerA?.currentTime(),
                   let output = engine.videoOutputA,
                   output.hasNewPixelBuffer(forItemTime: itemTime),
                   let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                    let ci = orientedFrame(pb, transform: engine.videoTransformA)
                    engine.latestCIImageA = ci
                    textureA = renderCIImage(ci,
                                             targetWidth: Int(ci.extent.width),
                                             targetHeight: Int(ci.extent.height),
                                             existingTexture: textureA,
                                             sizeMemo: &textureSizeA,
                                             commandBuffer: cb)
                    newFrameA = true
                }
                renderedImageVersionA = -1
            case .image, .sequence:
                if let img = engine.imageA, engine.imageVersionA != renderedImageVersionA {
                    textureA = renderCIImageToTexture(img, existingTexture: textureA, sizeMemo: &textureSizeA, commandBuffer: cb)
                    renderedImageVersionA = engine.imageVersionA
                    newFrameA = true
                }
            case .none:
                textureA = nil
                renderedImageVersionA = -1
            }

            // Update texture B based on what's loaded on side B.
            var newFrameB = false
            switch engine.mediaKindB {
            case .video:
                if engine.latestCIImageB == nil { textureB = nil }
                if engine.videoReady(.b), let itemTime = engine.playerB?.currentTime(),
                   let output = engine.videoOutputB,
                   output.hasNewPixelBuffer(forItemTime: itemTime),
                   let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                    let ci = orientedFrame(pb, transform: engine.videoTransformB)
                    engine.latestCIImageB = ci
                    textureB = renderCIImage(ci,
                                             targetWidth: Int(ci.extent.width),
                                             targetHeight: Int(ci.extent.height),
                                             existingTexture: textureB,
                                             sizeMemo: &textureSizeB,
                                             commandBuffer: cb)
                    newFrameB = true
                }
                renderedImageVersionB = -1
            case .image, .sequence:
                if let img = engine.imageB, engine.imageVersionB != renderedImageVersionB {
                    textureB = renderCIImageToTexture(img, existingTexture: textureB, sizeMemo: &textureSizeB, commandBuffer: cb)
                    renderedImageVersionB = engine.imageVersionB
                    newFrameB = true
                }
            case .none:
                textureB = nil
                renderedImageVersionB = -1
            }

            // If a new video frame arrived and the user is currently hovering,
            // re-sample so the readout reflects the freshly-decoded frame.
            if (newFrameA || newFrameB),
               let hover = (view as? ComparisonMTKView)?.lastHoverTexCoord {
                engine.setHover(viewU: Double(hover.x), viewV: Double(hover.y))
            }

            // When the explorer panel is open and the player is settled, run
            // analysis on the new frame. `triggerAutoAnalysisIfNeeded` handles
            // the playing/scrubbing/no-media guards.
            if newFrameA || newFrameB {
                engine.triggerAutoAnalysisIfNeeded()
                needsScopes = true
            }

            // Gather analyzer highlight rects (already in tc-space). The
            // engine produces them off the main thread but we read here on
            // the main actor, so the slice we capture is consistent.
            var highlightRects: [SIMD4<Float>] = engine.highlightShaderRects()
            if highlightRects.count > kMaxHighlightRects {
                highlightRects = Array(highlightRects.prefix(kMaxHighlightRects))
            }
            let focusedIdx = engine.highlightFocusedIndex(in: highlightRects.count)

            // Build uniforms
            let ar = engine.referenceAspectRatio
            var uniforms = Uniforms(
                viewportSize: SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height)),
                sliderPosition: Float(engine.activeDivider),
                zoom: Float(engine.zoom),
                panOffset: SIMD2<Float>(Float(engine.panOffset.x), Float(engine.panOffset.y)),
                mediaAspect: SIMD2<Float>(Float(ar), 1.0),
                viewAspect: SIMD2<Float>(Float(drawableSize.width / drawableSize.height), 1.0),
                mediaSizeA: SIMD2<Float>(Float(max(1, engine.mediaSizeA.width)),
                                         Float(max(1, engine.mediaSizeA.height))),
                mediaSizeB: SIMD2<Float>(Float(max(1, engine.mediaSizeB.width)),
                                         Float(max(1, engine.mediaSizeB.height))),
                hasMediaA: engine.hasMediaA ? 1 : 0,
                hasMediaB: engine.hasMediaB ? 1 : 0,
                showSlider: engine.canDivide ? 1 : 0,
                displayMode: Int32(engine.displayMode.rawValue),
                errorMetric: Int32(engine.errorMetric.rawValue),
                tonemapMode: Int32(engine.tonemapMode.rawValue),
                exposure: Float(engine.exposure),
                gamma: Float(engine.gamma),
                dropHighlight: {
                    guard let view = view as? ComparisonMTKView, let side = view.dropSide else { return -1 }
                    return side == .a ? 0 : 1
                }(),
                pixelInspect: engine.pixelInspect ? 1 : 0,
                highlightCount: Int32(highlightRects.count),
                highlightMode: engine.highlightShaderMode(),
                highlightFocus: Int32(focusedIdx),
                highlightTintR: 1.0,
                highlightTintG: 0.8,
                highlightTintB: 0.2,
                reinhardWhitepoint: Float(engine.reinhardWhitepoint),
                pwX0: engine.piecewiseKnots.x0,
                pwX1: engine.piecewiseKnots.x1,
                pwToeLnA: engine.piecewiseKnots.toeLnA,
                pwToeB: engine.piecewiseKnots.toeB,
                pwMidOffsetX: engine.piecewiseKnots.midOffsetX,
                pwMidLnA: engine.piecewiseKnots.midLnA,
                pwMidB: engine.piecewiseKnots.midB,
                pwShOffsetX: engine.piecewiseKnots.shoulderOffsetX,
                pwShOffsetY: engine.piecewiseKnots.shoulderOffsetY,
                pwShLnA: engine.piecewiseKnots.shoulderLnA,
                pwShB: engine.piecewiseKnots.shoulderB,
                pwInvScale: engine.piecewiseKnots.invScale,
                blinkSide: engine.blinkActive ? (engine.blinkShowingA ? 0 : 1) : -1,
                channelMode: Int32(engine.channelMode.rawValue),
                clipWarn: engine.clipWarning ? 1 : 0,
                gamutWarn: engine.gamutWarning ? 1 : 0,
                hdrView: engine.hdrOpen ? Int32(engine.hdr.view.rawValue) : 0,
                targetSpace: Int32(engine.hdr.gamut.rawValue),
                hdrMap: engine.hdrOpen && engine.hdr.mapOutput ? 1 : 0,
                scopeHDR: engine.scopeHDR ? 1 : 0,
                scopeOutput: engine.scopeOutput ? 1 : 0,
                scaleA: Float(engine.signalA.scale(engine.hdr)),
                scaleB: Float(engine.signalB.scale(engine.hdr)),
                peak: Float(engine.hdr.peak), diffuse: Float(engine.hdr.white),
                blackFloor: Float(engine.hdr.floor), rolloff: Float(engine.hdr.rolloff),
                divider: engine.diagnosticSplit ? Float(engine.hdr.divider) : -1
            )

            if engine.diagnosticSplit {
                // Both halves inspect the same source, regardless of the previous A/B split.
                uniforms.blinkSide = engine.diagnosticSide == .b ? 1 : 0
            }
            updateScopes(cb, uniforms)

            // Render comparison
            let encoder = cb.makeRenderCommandEncoder(descriptor: rpd)!
            encoder.setRenderPipelineState(pipelineState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)

            // `setFragmentBytes` requires non-empty data; always pass at least
            // one rect so the shader's `constant float4 *highlights` is bound.
            // `highlightCount = 0` makes the shader's loop a no-op.
            if highlightRects.isEmpty {
                var placeholder = SIMD4<Float>(0, 0, 0, 0)
                encoder.setFragmentBytes(&placeholder,
                                          length: MemoryLayout<SIMD4<Float>>.stride,
                                          index: 1)
            } else {
                highlightRects.withUnsafeBufferPointer { ptr in
                    encoder.setFragmentBytes(ptr.baseAddress!,
                                              length: MemoryLayout<SIMD4<Float>>.stride * highlightRects.count,
                                              index: 1)
                }
            }

            encoder.setFragmentTexture(textureA ?? placeholderTexture, index: 0)
            encoder.setFragmentTexture(textureB ?? placeholderTexture, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            cb.present(drawable)
            cb.commit()
        }

        // MARK: - CIImage (still image) → Texture
        // Uses the image's natural extent, clamped to Metal's max texture size.

        private func renderCIImageToTexture(
            _ image: CIImage,
            existingTexture: MTLTexture?,
            sizeMemo: inout CGSize,
            commandBuffer: MTLCommandBuffer
        ) -> MTLTexture? {
            let maxDim = 16384
            var w = max(1, Int(image.extent.width))
            var h = max(1, Int(image.extent.height))
            if w > maxDim || h > maxDim {
                let scale = Double(maxDim) / Double(max(w, h))
                w = Int(Double(w) * scale)
                h = Int(Double(h) * scale)
            }
            return renderCIImage(image,
                                 targetWidth: w, targetHeight: h,
                                 existingTexture: existingTexture,
                                 sizeMemo: &sizeMemo,
                                 commandBuffer: commandBuffer)
        }

        // Shared upload path. Allocates / reuses an rgba16Float texture and
        // renders the image into it via CIContext, with extended linear sRGB output so
        // both SDR and HDR content (HDR HEIC, EXR, HDR video) flow through.
        private func renderCIImage(
            _ ciImage: CIImage,
            targetWidth width: Int,
            targetHeight height: Int,
            existingTexture: MTLTexture?,
            sizeMemo: inout CGSize,
            commandBuffer: MTLCommandBuffer
        ) -> MTLTexture? {
            let newSize = CGSize(width: width, height: height)

            var texture = existingTexture
            if texture == nil || sizeMemo != newSize {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba16Float,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                desc.usage = [.shaderRead, .renderTarget, .shaderWrite]
                texture = device.makeTexture(descriptor: desc)
                sizeMemo = newSize
            }

            guard let tex = texture else { return nil }

            var image = ciImage
            // Translate so the image's extent origin lands at (0,0) — files
            // and pixel buffers can have non-zero origins after orientation fixes.
            if image.extent.origin != .zero {
                image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x,
                                                                y: -image.extent.origin.y))
            }
            // Scale to texture size if needed (typically only when we clamped).
            if Int(image.extent.width) != width || Int(image.extent.height) != height {
                let sx = CGFloat(width) / max(image.extent.width, 1)
                let sy = CGFloat(height) / max(image.extent.height, 1)
                image = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            }

            let targetColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            ciContext.render(image, to: tex, commandBuffer: commandBuffer,
                             bounds: bounds, colorSpace: targetColorSpace)

            return tex
        }
    }
}
