import SwiftUI
import UniformTypeIdentifiers

// MARK: - Enum Display Labels

extension DisplayMode {
    var label: String {
        switch self {
        case .split: return "Split"
        case .blink: return "Blink"
        case .error: return "Error"
        }
    }
    var icon: String {
        switch self {
        case .split: return "rectangle.split.2x1"
        case .blink: return "arrow.left.arrow.right"
        case .error: return "waveform.path.ecg"
        }
    }
}

extension ErrorMetric {
    var label: String {
        switch self {
        case .error: return "Error"
        case .absoluteError: return "Abs Error"
        case .squaredError: return "Sq Error"
        case .relativeAbsolute: return "Rel Abs"
        case .relativeSquared: return "Rel Sq"
        case .logLuminance: return "Log-Lum"
        }
    }

    /// Compact symbolic label for the hover-readout chip — short enough to sit
    /// inline with the channel values.
    var symbol: String {
        switch self {
        case .error:            return "\u{0394}"          // Δ
        case .absoluteError:    return "|\u{0394}|"        // |Δ|
        case .squaredError:     return "\u{0394}\u{00B2}"  // Δ²
        case .relativeAbsolute: return "|\u{0394}|/B"
        case .relativeSquared:  return "(\u{0394}/B)\u{00B2}"
        case .logLuminance:     return "log\u{2081}\u{2080}A\u{2212}log\u{2081}\u{2080}B"
        }
    }
}

extension TonemapMode {
    var label: String {
        switch self {
        case .linear:           return "Linear"
        case .gamma:            return "Gamma"
        case .reinhard:         return "Reinhard"
        case .aces:             return "ACES"
        case .filmic:           return "Filmic"
        case .piecewise:        return "Piecewise"
        case .falseColor:       return "False Color"
        case .positiveNegative: return "Pos/Neg"
        }
    }

    /// Canonical ordering for menus and the F-key cycle: real tonemap
    /// operators first, then the two error-visualization aids.
    static var orderedCases: [TonemapMode] {
        [.linear, .gamma, .reinhard, .aces, .filmic, .piecewise,
         .falseColor, .positiveNegative]
    }
}

// MARK: - Content View

struct ContentView: View {
    @StateObject private var engine = MediaEngine()
    @State private var frameInput: String = ""
    @State private var showHelp = false
    @State private var dockHeight: CGFloat = 160
    @State private var hostWindow: NSWindow?

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 0) {
            ViewerSplit(engine: engine) { viewer }
            if engine.hasMediaA || engine.hasMediaB { controlsBar }
        }
        .frame(minWidth: 640, minHeight: 520)
        .overlay(alignment: .leading) {
            if engine.jogOpen && engine.hasTimeline {
                JogWheel(engine: engine).padding(.leading, 14)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: engine.jogOpen)
        .overlay { if showHelp { helpOverlay } }
        .alert("Unable to load media", isPresented: Binding(
            get: { engine.loadError != nil },
            set: { if !$0 { engine.loadError = nil } }
        )) {
            Button("OK") { engine.loadError = nil }
        } message: {
            Text(engine.loadError ?? "")
        }
        .animation(.easeInOut(duration: 0.18), value: engine.scopesOpen)
        .animation(.easeInOut(duration: 0.18), value: engine.explorerOpen)
        .animation(.easeInOut(duration: 0.18), value: engine.temporalOpen)
        .animation(.easeInOut(duration: 0.18), value: engine.displayMode)
        .background(Theme.bg)
        .tint(Theme.accentA)
        .preferredColorScheme(.dark)
        .focusable()
        // Capture our hosting NSWindow so we can detect when WE become key.
        .background(WindowAccessor(window: $hostWindow))
        // Register this engine with the URLRouter so files opened from
        // Finder, the Dock, or `open` reach the front-most window.
        .onAppear {
            URLRouter.shared.register(engine: engine)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let win = note.object as? NSWindow, win === hostWindow {
                URLRouter.shared.register(engine: engine)
            }
        }
        // SwiftUI single-URL fallback for environments where
        // `application(_:open:)` isn't invoked. Idempotent with the AppDelegate
        // path; both ultimately call into the router.
        .onOpenURL { url in URLRouter.shared.deliver(urls: [url]) }
        // ── Playback ─────────────────────────────────────────
        .onKeyPress(.space) { engine.togglePlayPause(); return .handled }
        .onKeyPress(.leftArrow) { engine.stepBackward(); return .handled }
        .onKeyPress(.rightArrow) { engine.stepForward(); return .handled }
        .onKeyPress(.home) { engine.seekToStart(); return .handled }
        .onKeyPress(.end) { engine.seekToEnd(); return .handled }
        // ── Zoom ─────────────────────────────────────────────
        .onKeyPress(.upArrow) { engine.zoom = min(MediaEngine.maxZoom, engine.zoom * 1.25); return .handled }
        .onKeyPress(.downArrow) { engine.zoom = max(0.1, engine.zoom / 1.25); return .handled }
        .onKeyPress("r") { engine.resetView(); return .handled }
        .onKeyPress("1") { engine.zoom = 1.0; return .handled }
        .onKeyPress("2") { engine.zoom = 2.0; return .handled }
        .onKeyPress("4") { engine.zoom = 4.0; return .handled }
        .onKeyPress("8") { engine.zoom = 8.0; return .handled }
        // ── Display mode ─────────────────────────────────────
        .onKeyPress("e") {
            if engine.hasMediaA && engine.hasMediaB {
                let all = DisplayMode.allCases
                let idx = (all.firstIndex(of: engine.displayMode) ?? 0) + 1
                engine.displayMode = all[idx % all.count]
            }
            return .handled
        }
        .onKeyPress("m") {
            let next = (engine.errorMetric.rawValue + 1) % ErrorMetric.allCases.count
            engine.errorMetric = ErrorMetric(rawValue: next)!
            return .handled
        }
        .onKeyPress("f") {
            let ordered = TonemapMode.orderedCases
            let idx = ordered.firstIndex(of: engine.tonemapMode) ?? 0
            engine.tonemapMode = ordered[(idx + 1) % ordered.count]
            return .handled
        }
        // ── Exposure & Gamma ─────────────────────────────────
        .onKeyPress("]") { engine.exposure = min(10, engine.exposure + 0.1); return .handled }
        .onKeyPress("[") { engine.exposure = max(-10, engine.exposure - 0.1); return .handled }
        .onKeyPress("}") { engine.gamma = min(5, engine.gamma + 0.1); return .handled }
        .onKeyPress("{") { engine.gamma = max(0.1, engine.gamma - 0.1); return .handled }
        .onKeyPress("0") { engine.exposure = 0; engine.gamma = 2.2; return .handled }
        // ── Pixel inspection ─────────────────────────────────
        .onKeyPress("p") { engine.pixelInspect.toggle(); return .handled }
        // ── Blink / channels / loop ──────────────────────────
        .onKeyPress("b") {
            if engine.displayMode == .blink {
                engine.blinkShowingA.toggle()
            } else if engine.hasMediaA && engine.hasMediaB {
                engine.displayMode = .blink
            }
            return .handled
        }
        .onKeyPress("c") { engine.cycleChannel(); return .handled }
        .onKeyPress("i") { engine.setLoopIn(); return .handled }
        .onKeyPress("o") { engine.setLoopOut(); return .handled }
        .onKeyPress(keys: ["j"], phases: .down) { _ in engine.shuttleKey(-1); return .handled }
        .onKeyPress("k") { engine.pause(); return .handled }
        .onKeyPress(keys: ["l", "L"], phases: .down) { key in
            if key.modifiers.contains(.shift) { engine.toggleLoop() } else { engine.shuttleKey(1) }
            return .handled
        }
        .onKeyPress("g") {
            if engine.hasTimeline { engine.jogOpen.toggle() }
            return .handled
        }
        .onKeyPress("h") {
            if engine.hasMediaA || engine.hasMediaB { engine.hdrOpen.toggle() }
            return .handled
        }
        .onKeyPress("s") { engine.toggleScopes(); return .handled }
        .onKeyPress("t") {
            if engine.hasMediaA && engine.hasMediaB && engine.hasTimeline { engine.toggleTemporal() }
            return .handled
        }
        // ── Error exploration ────────────────────────────────
        .onKeyPress("x") {
            if engine.hasMediaA && engine.hasMediaB {
                engine.explorerOpen.toggle()
            }
            return .handled
        }
        // ── Help ─────────────────────────────────────────────
        .onKeyPress("?") { showHelp.toggle(); return .handled }
        .onKeyPress(.escape) {
            if showHelp { showHelp = false; return .handled }
            if engine.jogOpen { engine.jogOpen = false; return .handled }
            if engine.displayMode == .blink { engine.displayMode = .split; return .handled }
            return .ignored
        }
    }

    private var viewer: some View {
        ZStack {
            MetalComparisonView(engine: engine)

            if engine.hasMediaA || engine.hasMediaB {
                VStack {
                    HStack(spacing: engine.blinkActive ? 100 : 12) {
                        mediaLabel(.a, name: engine.mediaNameA)
                        Spacer(minLength: 0)
                        mediaLabel(.b, name: engine.mediaNameB)
                    }
                    .padding(14)
                    Spacer()
                }
            } else {
                emptyStateView
            }

            // Blink: center-top badge naming the side currently shown.
            if engine.blinkActive && !engine.diagnosticSplit {
                VStack {
                    blinkBadge.padding(.top, 10)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .transition(.opacity)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if engine.hasMediaA || engine.hasMediaB { inspectionOverlay }
        }
    }

    // MARK: - Media Label

    private func mediaLabel(_ side: MediaSide, name: String?) -> some View {
        let letter = side == .a ? "A" : "B"
        let color = side == .a ? Theme.sideA : Theme.sideB
        return HStack(spacing: 8) {
            Button { openFile(for: side) } label: {
                HStack(spacing: 8) {
                    Text(letter)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.bg)
                        .frame(width: 21, height: 21)
                        .background(color, in: Circle())
                    Text(name ?? "Open \(letter)")
                        .lineLimit(1).truncationMode(.middle)
                    if name == nil { Image(systemName: "plus") }
                }
                .contentShape(Capsule())
            }
            .help(name.map { "\($0) — Click to replace \(letter)" } ?? "Open \(letter)")
            if name != nil {
                Button { engine.unloadMedia(side: side) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .help("Close \(letter)")
                .accessibilityLabel("Close \(letter)")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .buttonStyle(.plain)
        .padding(.leading, 7).padding(.trailing, name == nil ? 14 : 7)
        .padding(.vertical, 7)
        .inspectionSurface()
    }

    // MARK: - Blink Badge

    /// Center-top pill naming the side currently shown during blink, colored to
    /// match that side's identity (A purple, B amber).
    var blinkBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .bold))
            Text(engine.blinkShowingA ? "A" : "B")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
            if engine.blinkAuto {
                Image(systemName: "timer")
                    .font(.system(size: 10, weight: .bold))
            }
        }
        .foregroundStyle(Theme.bg)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(engine.blinkShowingA ? Theme.sideA : Theme.sideB, in: Capsule())
        .shadow(color: .black.opacity(0.45), radius: 6, y: 1)
    }

    // MARK: - Pixel Readout

    var pixelReadout: some View {
        let a = engine.hoverSampleA
        let b = engine.hoverSampleB
        // Pixel coords come from whichever side is loaded. If both are loaded
        // and have the same dimensions the values match; if dimensions differ,
        // we report A's coords (it's the reference for aspect anyway).
        let coord: CGPoint? = a?.pixel ?? b?.pixel

        let samples = HStack(spacing: 12) {
            if let a { sampleChip(label: "A", color: Theme.sideA, sample: a) }
            if let b { sampleChip(label: "B", color: Theme.sideB, sample: b) }
        }
        let details = HStack(spacing: 12) {
            if let a, let b { deltaChip(a: a, b: b) }
            Spacer(minLength: 4)
            if let p = coord {
                Text("x \(Int(p.x))  y \(Int(p.y))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { samples; details }
            VStack(alignment: .leading, spacing: 5) { samples; details }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .inspectionSurface(radius: 14)
    }

    private func sampleChip(label: String, color: Color, sample: MediaEngine.PixelSample) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .foregroundStyle(.white.opacity(0.85))
            channelText("R", sample.rgba.x, tint: .red)
            channelText("G", sample.rgba.y, tint: .green)
            channelText("B", sample.rgba.z, tint: Color(red: 0.4, green: 0.6, blue: 1.0))
            if sample.hasAlpha && abs(sample.rgba.w - 1.0) > 0.001 {
                channelText("A", sample.rgba.w, tint: .white)
            }
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
    }

    private func channelText(_ name: String, _ v: Float, tint: Color) -> some View {
        HStack(spacing: 2) {
            Text(name).foregroundStyle(tint.opacity(0.85))
            Text(formatChannel(v)).foregroundStyle(.white)
        }
    }

    /// Emit a monospaced fixed-width number suitable for HDR-range floats.
    private func formatChannel(_ v: Float) -> String {
        guard v.isFinite else { return v.isNaN ? " NaN " : (v < 0 ? " -Inf" : " +Inf") }
        let mag = abs(v)
        if mag >= 1000 { return String(format: "%6.0f", v) }
        if mag >= 100  { return String(format: "%6.1f", v) }
        if mag >= 10   { return String(format: "%6.2f", v) }
        return String(format: "%+6.3f", v)
    }

    private func deltaChip(a: MediaEngine.PixelSample, b: MediaEngine.PixelSample) -> some View {
        // Use the same per-channel formula the shader uses for the active error
        // metric so the chip readout matches the rendered error-mode pixels.
        let metric = engine.errorMetric
        let aRGB = SIMD3<Float>(a.rgba.x, a.rgba.y, a.rgba.z)
        let bRGB = SIMD3<Float>(b.rgba.x, b.rgba.y, b.rgba.z)
        let d = metric.apply(a: aRGB, b: bRGB)
        return HStack(spacing: 6) {
            Text(metric.symbol)
                .foregroundStyle(.white.opacity(0.85))
            channelText("R", d.x, tint: .red.opacity(0.8))
            channelText("G", d.y, tint: .green.opacity(0.8))
            channelText("B", d.z, tint: Color(red: 0.4, green: 0.6, blue: 1.0).opacity(0.8))
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .help("Error metric: \(metric.label)")
    }

    // MARK: - Empty State

    var emptyStateView: some View {
        ZStack {
            // Leave the Metal view reachable for file drops on either half.
            HStack(spacing: 0) {
                ForEach([Theme.sideA, Theme.sideB], id: \.self) { color in
                    RadialGradient(colors: [color.opacity(0.12), .clear], center: .center,
                                   startRadius: 0, endRadius: 360)
                }
            }
            .allowsHitTesting(false)

            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 88, height: 88)
                Text("Framewise")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                Text("Compare videos, images, or frame sequences")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    openButton(.a)
                    openButton(.b)
                }
                .padding(.vertical, 16)
                Text("Drop files or a folder on the left for A or the right for B")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            helpButton.padding(16)
        }
    }

    private func openButton(_ side: MediaSide) -> some View {
        Button { openFile(for: side) } label: {
            Label(side == .a ? "Open A" : "Open B", systemImage: "folder")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(side == .a ? Theme.sideA : Theme.sideB)
                .frame(width: 132, height: 42)
                .contentShape(Capsule())
                .controlSurface(radius: 21)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Help Overlay

    var helpOverlay: some View {
        ZStack {
            Color.black.opacity(0.75)
                .ignoresSafeArea()
                .onTapGesture { showHelp = false }

            VStack(spacing: 0) {
                // Header
                HStack {
                    Text("Keyboard Shortcuts")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button { showHelp = false } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 12)

                Divider().opacity(0.3)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        shortcutSection("Playback", shortcuts: [
                            ("Space", "Play / Pause"),
                            ("\u{2190} \u{2192}", "Step back / forward one frame"),
                            ("Home / End", "Go to start / end"),
                            ("Color strip", "Hover for time, click or drag to seek. Colors follow the longest clip (A on ties)."),
                            ("Right-click", "Choose Dominant Hue or Whole Frame Mean on the color strip."),
                        ])

                        shortcutSection("View", shortcuts: [
                            ("\u{2191} \u{2193}", "Zoom in / out"),
                            ("1  2  4  8", "Zoom presets"),
                            ("R", "Reset zoom, pan, exposure, and gamma"),
                            ("Drag", "Pan (when zoomed in)"),
                            ("Scroll / Pinch", "Zoom at cursor"),
                        ])

                        shortcutSection("Comparison", shortcuts: [
                            ("E", "Cycle Split / Blink / Error modes"),
                            ("B", "Blink \u{2014} swap A\u{2194}B in place (works during playback)"),
                            ("M", "Cycle error metric"),
                            ("F", "Cycle visualization mode"),
                            ("Drag handle", "Move split slider"),
                        ])

                        shortcutSection("Channels & Playback", shortcuts: [
                            ("C", "Cycle channel isolation (RGB / R / G / B / A / Luma)"),
                            ("S", "Show or hide scopes"),
                            ("Move scopes", "Use the panel menu to dock, float or detach. Double-click a plot to focus it."),
                            ("T", "Error over time — per-frame metric graph"),
                            ("I  /  O", "Set loop in / out point"),
                            ("Shift L", "Toggle segment loop"),
                            ("J  K  L", "Reverse, stop, forward. Repeat to accelerate."),
                            ("G", "Jog dial and shuttle ring. Hold Shift to jog slowly."),
                            ("H", "HDR Inspector with A/B pixel loupe"),
                            ("Timeline", "Use − and + to zoom. Click the scale to reset."),
                            ("Options", "Warnings, speed, B offset, sequence fps, and timeline colors"),
                        ])

                        shortcutSection("Exposure & Gamma", shortcuts: [
                            ("]  /  [", "Increase / decrease exposure (\u{00B1}0.1 EV)"),
                            ("}  /  {", "Increase / decrease gamma (\u{00B1}0.1)"),
                            ("0", "Reset exposure & gamma"),
                        ])

                        shortcutSection("Pixel Inspection", shortcuts: [
                            ("P", "Toggle pixel grid + RGB values overlay"),
                            ("Zoom in", "Auto-shows when pixels are large enough"),
                            ("Hover", "RGB readout (linear sRGB) appears at the bottom"),
                        ])

                        shortcutSection("Error Exploration", shortcuts: [
                            ("X", "Toggle HDR error exploration panel"),
                            ("Click tile", "Zoom into a top-error region"),
                            ("Categories", "Highlights · Shadows · Color · Fireflies · Blur · Texture · Ringing"),
                        ])

                        shortcutSection("Loading Media", shortcuts: [
                            ("Drop / Open", "Videos: mov, mp4, mkv, webm, avi, …"),
                            ("Drop / Open", "Images: png, jpg, webp, heic, exr, hdr, raw, …"),
                            ("Mix", "Compare a video against a still image"),
                        ])

                        shortcutSection("General", shortcuts: [
                            ("?", "Show / hide this help"),
                            ("Esc", "Close help"),
                        ])
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }
            }
            .frame(width: 460)
            .frame(maxHeight: 520)
            .controlSurface(radius: 22)
            .padding(16)
            .shadow(color: .black.opacity(0.55), radius: 30)
        }
    }

    func shortcutSection(_ title: String, shortcuts: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            ForEach(Array(shortcuts.enumerated()), id: \.offset) { _, shortcut in
                HStack(alignment: .top, spacing: 0) {
                    Text(shortcut.0)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.accentA)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accentA.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Theme.accentA.opacity(0.25), lineWidth: 1)
                        )
                        .frame(width: 120, alignment: .trailing)

                    Text(shortcut.1)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)

                    Spacer()
                }
            }
        }
    }

    // Reserve fixed space for the readout even while hovering a scope. Its
    // appearance must never move a control out from under the pointer.
    private var inspectionOverlay: some View {
        GeometryReader { proxy in
            let pixels = CGSize(width: proxy.size.width * displayScale,
                                height: proxy.size.height * displayScale)
            let dockOpen = engine.hasMediaA && engine.hasMediaB &&
                (engine.explorerOpen || (engine.temporalOpen && engine.hasTimeline))
            let floating = engine.scopesOpen && engine.scopeLocation == .floating
            let reserved: CGFloat = floating ? 336 : (engine.hdrOpen ? 225 : 130)
            let analysisHeight = dockOpen ? min(dockHeight, max(80, proxy.size.height - reserved)) : 0
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    if !engine.jogOpen, engine.hoverSampleA != nil || engine.hoverSampleB != nil {
                        if engine.hdrOpen {
                            HDRProbe(engine: engine).allowsHitTesting(false)
                        } else if !engine.inShaderTextOverlayActive(viewSize: pixels) {
                            pixelReadout.allowsHitTesting(false)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                if dockOpen {
                    ScrollView([.horizontal, .vertical]) {
                        analysisDock
                            .frame(width: max(610,proxy.size.width-24))
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                dockHeight = $0
                            }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: analysisHeight)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            if floating {
                FloatingScopes(engine: engine)
                    .padding(.horizontal, 12)
                    .padding(.top, min(56, max(6, proxy.size.height - analysisHeight - 280)))
                    .padding(.bottom, analysisHeight + 12)
            }
        }
    }

    private var analysisDock: some View {
        VStack(spacing: 6) {
            if engine.explorerOpen {
                ExplorerPanel(engine: engine).inspectionSurface()
            }
            if engine.temporalOpen && engine.hasTimeline {
                TemporalStrip(engine: engine).inspectionSurface()
            }
        }
    }

    // MARK: - Controls Bar

    var controlsBar: some View {
        VStack(spacing: 6) {
            if engine.hasTimeline {
                ColorTimeline(engine: engine)
                    .padding(.horizontal, 4)
                    .zIndex(1)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    transport
                    Spacer(minLength: 0)
                    comparisonControls
                    toneControls
                    Spacer(minLength: 0)
                    viewTools
                }
                VStack(spacing: 8) {
                    HStack { transport; Spacer(); viewTools }
                    HStack { comparisonControls; Spacer(); toneControls }
                }
                VStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack { transport; Spacer(); viewTools }
                        VStack(spacing: 4) { transport; viewTools }
                    }
                    comparisonControls
                    toneControls
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .controlSurface(radius: 22)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var transport: some View {
        if engine.hasTimeline {
            HStack(spacing: 5) {
                iconButton("backward.end.fill") { engine.seekToStart() }
                    .accessibilityLabel("Go to start")
                    .help("Go to start (Home)")
                iconButton("backward.frame.fill") { engine.stepBackward() }
                    .help("Previous frame (←)")
                Button { engine.togglePlayPause() } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.bg)
                        .frame(width: 34, height: 34)
                        .background(Theme.text, in: Circle())
                }
                .buttonStyle(.plain)
                .help(engine.isPlaying ? "Pause (Space)" : "Play (Space)")
                iconButton("forward.frame.fill") { engine.stepForward() }
                    .help("Next frame (→)")
                iconButton("forward.end.fill") { engine.seekToEnd() }
                    .accessibilityLabel("Go to end")
                    .help("Go to end (End)")

                HStack(spacing: 6) {
                    if engine.shuttleRate != 0 {
                        Text(String(format:"%+.2g×",engine.shuttleRate)).foregroundStyle(Theme.accentA)
                    } else { Text("Frame").foregroundStyle(.secondary) }
                    TextField("Frame number", text: $frameInput,
                              prompt: Text("\(engine.currentFrame)").foregroundColor(Theme.text))
                        .textFieldStyle(.plain)
                        .frame(width: 62)
                        .onSubmit {
                            if let frame = Int(frameInput) { engine.seekToFrame(frame) }
                            frameInput = ""
                            hostWindow?.makeFirstResponder(nil)
                        }
                        .help("Enter a frame number and press Return")
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(.black.opacity(0.25), in: Capsule())
            }
            .fixedSize()
        }
    }

    private var viewTools: some View {
        HStack(spacing: 6) {
            Button { engine.resetView() } label: {
                Label("\(engine.zoom, specifier: engine.zoom >= 10 ? "%.0f" : "%.1f")×", systemImage: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .padding(6)
            }
            .buttonStyle(IconButtonStyle())
            .help("Reset view (R)")

            if engine.hasTimeline { JogButton(engine: engine) }
            Button { engine.hdrOpen.toggle() } label: {
                Text("HDR").font(.system(size: 11,weight: .bold)).frame(height: 22)
            }
            .buttonStyle(GhostButtonStyle(active: engine.hdrOpen))
            .help("HDR Inspector (H)")
            Button { engine.toggleScopes() } label: {
                Image(systemName: "waveform").frame(width: 20, height: 22)
            }
            .buttonStyle(GhostButtonStyle(active: engine.scopesOpen))
            .help("Video scopes (S)")

            if engine.hasMediaA && engine.hasMediaB && engine.hasTimeline {
                Button { engine.toggleTemporal() } label: {
                    Image(systemName: "chart.xyaxis.line").frame(width: 20, height: 22)
                }
                .buttonStyle(GhostButtonStyle(active: engine.temporalOpen))
                .help("Error over time (T)")
            }
            ViewOptionsButton(engine: engine)
            helpButton
        }
        .fixedSize()
    }

    private var helpButton: some View {
        iconButton("questionmark.circle", size: 15) { showHelp.toggle() }
            .help("Keyboard shortcuts (?)")
    }

    // MARK: - Error Controls

    @ViewBuilder
    private var comparisonControls: some View {
        if engine.hasMediaA && engine.hasMediaB {
            HStack(spacing: 10) { comparisonOptions }.fixedSize()
        }
    }

    @ViewBuilder
    private var comparisonOptions: some View {
        Picker("", selection: $engine.displayMode) {
            ForEach(DisplayMode.allCases, id: \.self) { mode in
                Label(mode.label, systemImage: mode.icon).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 190)
        .help("Display mode: Split / Blink / Error (E to cycle)")

        // Error metric picker: always visible when both sides are loaded.
        // In split mode the picker still matters because the hover readout
        // and per-pixel value overlay display the chosen metric.
        Divider().frame(height: 16)

        Picker("Metric", selection: $engine.errorMetric) {
            ForEach(ErrorMetric.allCases, id: \.self) { m in
                Text(m.label).tag(m)
            }
        }
        .frame(width: 157)
        .help("Error metric (M to cycle) — drives both error-mode rendering and the hover/value readouts")

        Button { engine.explorerOpen.toggle() } label: {
            Label("Explore", systemImage: "scope")
                .font(.system(size: 12, weight: .medium))
                .frame(height: 22)
        }
        .buttonStyle(GhostButtonStyle(active: engine.explorerOpen))
        .help("Toggle HDR error exploration (X)")
    }

    private var toneControls: some View {
        HStack(spacing: 8) { toneOptions }.fixedSize()
    }

    @ViewBuilder
    private var toneOptions: some View {
        // Visualization mode + per-operator inline params.
        // Modes with a single knob (gamma, reinhard) get an inline slider so
        // the popover gear only appears for the multi-knob piecewise mode.
        Picker("Tone", selection: $engine.tonemapMode) {
            ForEach(TonemapMode.orderedCases, id: \.self) { m in
                Text(m.label).tag(m)
            }
        }
        .frame(width: 146)
        .help("Visualization mode (F to cycle)")

        switch engine.tonemapMode {
        case .gamma:
            inlineSlider(label: "γ",
                         value: $engine.gamma,
                         range: 0.1...5.0,
                         step: 0.1,
                         format: "%.1f",
                         width: 60)
        case .reinhard:
            inlineSlider(label: "Wp",
                         value: $engine.reinhardWhitepoint,
                         range: 0.1...16.0,
                         step: 0.1,
                         format: "%.1f",
                         width: 60)
        case .piecewise:
            TonemapSettingsButton(engine: engine)
        case .linear, .aces, .filmic, .falseColor, .positiveNegative:
            EmptyView()
        }

        // Exposure applies before tone mapping.
        Divider().frame(height: 16)

        inlineSlider(label: "EV",
                     value: $engine.exposure,
                     range: -10...10,
                     step: 0.1,
                     format: "%+.1f",
                     width: 70)
    }

    // MARK: - Button Helpers

    /// Compact inline slider with monospaced label + readout. Used for the
    /// single-knob tonemap operators that don't justify opening the popover.
    @ViewBuilder
    func inlineSlider(label: String,
                      value: Binding<Double>,
                      range: ClosedRange<Double>,
                      step: Double,
                      format: String,
                      width: CGFloat) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.text.opacity(0.8))
            Text(String(format: format, value.wrappedValue))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.text)
                .frame(width: 38, alignment: .trailing)
        }
        Slider(value: value, in: range, step: step)
            .accessibilityLabel(label == "EV" ? "Exposure" : (label == "γ" ? "Gamma" : "White point"))
            .frame(width: width)
            .controlSize(.mini)
    }

    func iconButton(_ systemName: String, size: CGFloat = 13, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(Theme.text.opacity(0.82))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(IconButtonStyle())
    }

    // MARK: - File Open

    func openFile(for side: MediaSide) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = mediaContentTypes()
        // Allow a single file, multiple frames, or a folder. Multiple files or a
        // folder load as an image sequence on this side.
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = "Select a video/image, multiple frames, or a folder for \(side == .a ? "A (left)" : "B (right)")"
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            engine.loadForSide(panel.urls, side: side)
        }
    }

    func mediaContentTypes() -> [UTType] {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .mpeg2Video, .image]
        // Resolve any extra extensions the system knows by file extension (covers
        // image formats like webp / exr / hdr / raw and exotic video containers).
        let extras = MediaType.videoExtensions.union(MediaType.imageExtensions)
        for ext in extras {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        return types
    }
}

// MARK: - Window discovery
// Tiny NSViewRepresentable that captures its parent NSWindow when the view is
// added to the hierarchy. Used so each ContentView can tell when its own
// window becomes key (vs. some other window in the app).
private struct WindowAccessor: NSViewRepresentable {
    @Binding var window: NSWindow?
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            self.window = view?.window
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
