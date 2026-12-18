import SwiftUI

enum ScopeMode: Int, CaseIterable, Identifiable {
    case histogram, waveform, vectorscope, parade, cie
    var id: Int { rawValue }
    var label: String { ["Histogram", "Waveform", "Vectorscope", "RGB parade", "CIE 1931"][rawValue] }
}
enum ScopeArrangement: String, CaseIterable {
    case quad = "Quad"
    case single = "Single"
    case stacked = "Stack"
}
enum ScopeLocation: String, CaseIterable {
    case docked = "Dock"
    case floating = "Float"
    case detached = "Window"
}
enum ScopeSource: String, CaseIterable {
    case a = "A"
    case b = "B"
    case both = "A+B"
}

/// Store a fraction of the available travel. Shrinking a window temporarily
/// constrains the displayed frame without overwriting the user's preferred size.
struct ScopePlacement: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat = 0
    var width: CGFloat = 360
    var height: CGFloat = 255

    func frame(
        in area: CGSize, move: CGSize = .zero, resize: CGSize = .zero,
        fromLeft: Bool = false
    ) -> CGRect {
        let w = min(area.width, max(306, width))
        let h = min(area.height, max(264, height))
        let left = min(area.width - w, max(0, x * (area.width - w) + move.width))
        let top = min(area.height - h, max(0, y * (area.height - h) + move.height))
        let maxWidth = fromLeft ? left + w : area.width - left
        let newWidth = min(maxWidth, max(306, w + (fromLeft ? -resize.width : resize.width)))
        let newHeight = min(area.height - top, max(264, h + resize.height))
        return CGRect(
            x: fromLeft ? left + w - newWidth : left, y: top,
            width: newWidth, height: newHeight)
    }

    mutating func save(_ rect: CGRect, in area: CGSize, resizing: Bool) {
        if area.width > rect.width { x = rect.minX / (area.width - rect.width) }
        if area.height > rect.height { y = rect.minY / (area.height - rect.height) }
        if resizing {
            width = rect.width
            height = rect.height
        }
    }
}
/// Keep the initial placement and window-space pointer origin for the entire
/// drag, including when a moving grip leaves its original bounds.
private struct ScopeDragSurface: NSViewRepresentable {
    let resizing: Bool
    let change: (CGSize) -> Void

    final class Handle: NSView {
        var change: ((CGSize) -> Void)?
        var resizing = false
        private var initialChange: ((CGSize) -> Void)?
        private var start = NSPoint.zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: resizing ? .crosshair : .openHand)
        }
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            initialChange = change
        }
        override func mouseDragged(with event: NSEvent) {
            let p = event.locationInWindow
            initialChange?(CGSize(width: p.x - start.x, height: start.y - p.y))
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            initialChange = nil
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.resizing = resizing
        view.change = change
    }
}

/// Docked scopes share a split with the viewer. Width tracks each window,
/// retaining the user's preference while temporarily constrained.
struct ViewerSplit<Viewer: View>: View {
    @ObservedObject var engine: MediaEngine
    @SceneStorage("inspectionWidth") private var preferredWidth = 416.0
    @ViewBuilder var viewer: () -> Viewer

    var body: some View {
        GeometryReader { proxy in
            let width = min(max(308, preferredWidth), max(308, proxy.size.width * 0.53))
            HStack(spacing: 0) {
                viewer().frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                if engine.scopesOpen && engine.scopeLocation == .docked {
                    Capsule().fill(.white.opacity(0.35)).frame(width: 3, height: 38)
                        .frame(width: 12).frame(maxHeight: .infinity)
                        .overlay {
                            ScopeDragSurface(resizing: true) { delta in
                                preferredWidth = min(
                                    max(308, width - delta.width), max(308, proxy.size.width * 0.53))
                            }
                        }
                        .help("Drag to resize inspector")
                    ScopeDeck(engine: engine)
                        .frame(width: width)
                        .inspectionSurface()
                        .padding(.trailing, 10).padding(.vertical, 8)
                }
            }
        }
        .background { ScopeWindow(engine: engine).frame(width: 0, height: 0) }
    }
}

struct FloatingScopes: View {
    @ObservedObject var engine: MediaEngine
    @State private var placement = ScopePlacement(x: 1, width: 400, height: 560)

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            let origin = placement
            let rect = origin.frame(in: area)
            VStack(spacing: 0) {
                HStack {
                    Capsule().fill(.secondary).frame(width: 44, height: 4)
                        .frame(maxWidth: .infinity).frame(height: 22)
                        .overlay {
                            ScopeDragSurface(resizing: false) { delta in
                                placement.save(origin.frame(in: area, move: delta), in: area, resizing: false)
                            }
                        }
                        .help("Drag to move the inspector")
                    Button {
                        placement.y = origin.y < 0.5 ? 1 : 0
                    } label: {
                        Image(systemName: origin.y < 0.5 ? "arrow.down.to.line" : "arrow.up.to.line")
                    }.help("Move to opposite edge")
                    Button {
                        placement = ScopePlacement(x: 1, width: 400, height: 560)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }.help("Reset size and position")
                }.buttonStyle(.plain).padding(.horizontal, 12)
                ScopeDeck(engine: engine)
            }
            .frame(width: rect.width, height: rect.height)
            .inspectionSurface()
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.down.right").font(.caption.bold()).frame(width: 24, height: 24)
                    .background(.regularMaterial, in: Circle()).padding(3)
                    .overlay {
                        ScopeDragSurface(resizing: true) { delta in
                            placement.save(origin.frame(in: area, resize: delta), in: area, resizing: true)
                        }
                    }.help("Resize inspector")
            }
            .shadow(radius: 12)
            .position(x: rect.midX, y: rect.midY)
        }
    }
}

private struct ScopeWindow: NSViewRepresentable {
    @ObservedObject var engine: MediaEngine

    final class Coordinator: NSObject, NSWindowDelegate {
        weak var owner: NSWindow?
        weak var engine: MediaEngine?
        var panel: NSPanel?

        @MainActor func show(_ engine: MediaEngine, parent: NSWindow?) {
            guard panel == nil, let parent else { return }
            self.engine = engine
            owner = parent
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 720),
                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.title = "Framewise · Scopes"
            window.minSize = NSSize(width: 320, height: 350)
            let content = NSHostingView(rootView: ScopeDeck(engine: engine).background(Theme.bg))
            content.sizingOptions = []
            window.contentView = content
            window.center()
            window.delegate = self
            panel = window
            NotificationCenter.default.addObserver(
                self, selector: #selector(ownerClosing(_:)),
                name: NSWindow.willCloseNotification, object: parent)
            window.orderFront(nil)
        }
        @MainActor @objc func ownerClosing(_ notification: Notification) { hide() }
        @MainActor func hide() {
            NotificationCenter.default.removeObserver(self)
            panel?.delegate = nil
            panel?.close()
            panel = nil
        }
        @MainActor func windowWillClose(_ notification: Notification) {
            NotificationCenter.default.removeObserver(self)
            panel = nil
            engine?.scopeLocation = .docked
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        if engine.scopesOpen && engine.scopeLocation == .detached {
            context.coordinator.show(engine, parent: view.window)
        } else if context.coordinator.panel != nil {
            context.coordinator.hide()
        }
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.hide() }
}

struct ScopeDeck: View {
    @ObservedObject var engine: MediaEngine
    @State private var expanded: ScopeMode?
    @State private var tuning = false
    @State private var optionsHeight: CGFloat = 0

    private var chartModes: [ScopeMode] {
        if let expanded { return [expanded] }
        switch engine.scopeArrangement {
        case .single: return [engine.scopeMode]
        case .quad: return [.parade, .waveform, engine.scopeMode == .cie ? .cie : .vectorscope, .histogram]
        case .stacked: return [.waveform, .parade, .vectorscope, .histogram, .cie]
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("Scopes", systemImage: "waveform").font(.headline)
                Spacer(minLength: 2)
                Menu {
                    ForEach(ScopeLocation.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { engine.scopeLocation = mode }
                    }
                } label: {
                    Image(systemName: "rectangle.split.2x1").frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton).fixedSize().help("Dock, float or detach scopes")
                Button {
                    engine.scopesOpen = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).help("Close scopes (S)")
            }
            HStack {
                Picker("Layout", selection: $engine.scopeArrangement) {
                    ForEach(ScopeArrangement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if engine.hasMediaA && engine.hasMediaB {
                    Picker("Sources", selection: $engine.scopeSource) {
                        ForEach(ScopeSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 66)
                }
            }
            HStack(spacing: 6) {
                Picker("Signal", selection: $engine.scopeOutput) {
                    Text("Source").tag(false)
                    Text("Output").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                    .help(
                        "Output measures each side after tone mapping and channel isolation, before diagnostic overlays"
                    )
                Picker("Scale", selection: $engine.scopeHDR) {
                    Text("IRE").tag(false)
                    Text("Nits").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                Button {
                    tuning.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.plain).help("Trace, grid and guide settings")
            }
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 8) {
                        VStack(spacing: 8) {
                            if tuning { traceSettings }
                            if engine.hdrOpen && expanded == nil { HDRInspector(engine: engine) }
                        }
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            optionsHeight = $0
                        }
                        if expanded != nil {
                            Button("Restore layout") { expanded = nil }
                        } else if engine.scopeArrangement == .single {
                            Picker("Plot", selection: $engine.scopeMode) {
                                ForEach(ScopeMode.allCases) { Text($0.label).tag($0) }
                            }
                        } else if engine.scopeArrangement == .quad {
                            Toggle(
                                "CIE 1931",
                                isOn: Binding(
                                    get: { engine.scopeMode == .cie },
                                    set: { engine.scopeMode = $0 ? .cie : .vectorscope })
                            ).help("Replace the vectorscope with an xy chromaticity diagram")
                        }
                        if engine.hasMediaA && engine.hasMediaB && engine.scopeSource == .both {
                            HStack {
                                Text("● A").foregroundStyle(Theme.sideA)
                                Text("● B").foregroundStyle(Theme.sideB)
                                Spacer()
                                Text(expanded == nil ? "Double-click to focus" : "Double-click to restore")
                                    .foregroundStyle(.secondary)
                            }.font(.caption)
                        }
                        plots(proxy.size)
                        if !engine.hdrOpen && expanded == nil {
                            Button {
                                engine.hdrOpen = true
                            } label: {
                                Label("HDR Inspector", systemImage: "sun.max")
                            }.buttonStyle(GhostButtonStyle())
                        }
                    }.padding(.bottom, 12)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .controlSize(.small).tint(.white).padding(12)
        .onChange(of: engine.scopeArrangement) { expanded = nil }
        .onChange(of: engine.hdrOpen) { expanded = nil }
        .preferredColorScheme(.dark)
    }

    private func plots(_ size: CGSize) -> some View {
        let modes = chartModes
        let quad = modes.count == 4
        let free = size.height - optionsHeight - (engine.hdrOpen ? 84 : 117)
        let height =
            modes.count == 1
            ? max(185, free) : max(quad ? 130 : 185, min(size.width * 0.98, free / (quad ? 2 : 3)))
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: quad ? 2 : 1), spacing: 6
        ) {
            ForEach(modes) { mode in
                ScopePlot(engine: engine, mode: mode)
                    .frame(height: height)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { expanded = expanded == nil ? mode : nil }
                    .help("Double-click to focus or restore")
            }
        }
    }

    private var traceSettings: some View {
        VStack {
            HStack {
                Text("Gain")
                Slider(value: $engine.scopeGain, in: 0.25...3)
                Text("Grid")
                Slider(value: $engine.scopeGrid, in: 0...1)
            }
            HStack {
                Toggle("Color", isOn: $engine.scopeColor)
                Toggle("Skin line", isOn: $engine.skinLine)
                Spacer()
                Button("Reset") {
                    engine.scopeGain = 1
                    engine.scopeGrid = 0.4
                    engine.scopeColor = true
                    engine.skinLine = true
                }
            }
        }.font(.caption)
    }
}

private struct ScopePlot: View {
    @ObservedObject var engine: MediaEngine
    let mode: ScopeMode

    private var pair: Bool { engine.hasMediaA && engine.hasMediaB }
    private var both: Bool { pair && engine.scopeSource == .both }
    private var circular: Bool { mode == .vectorscope || mode == .cie }
    private var unit: String {
        if mode == .cie { return "xy" }
        if mode == .vectorscope { return "709" }
        return engine.scopeHDR ? "nit" : "IRE"
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                Text(mode.label).font(.system(size: 11, weight: .medium))
                Spacer(minLength: 0)
                Text(unit).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
            }
            Canvas { context, size in
                let side = min(size.width, size.height)
                let rect =
                    circular
                    ? CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
                    : CGRect(origin: .zero, size: size)
                if !pair || engine.scopeSource != .b, let data = engine.scopeDataA {
                    plot(data, on: &context, rect: rect, tint: both ? Theme.sideA : nil)
                }
                if !pair || engine.scopeSource != .a, let data = engine.scopeDataB {
                    plot(data, on: &context, rect: rect, tint: both ? Theme.sideB : nil)
                }
                guides(&context, rect)
            }
            if mode == .cie {
                HStack(spacing: 6) {
                    Text("709").foregroundStyle(.cyan)
                    Text("P3").foregroundStyle(.orange)
                    Text("2020").foregroundStyle(.green)
                }.font(.system(size: 9))
                    .help(
                        "Spectrum locus · CIE 2019, DOI 10.25039/CIE.DS.mifmy4x4 · sampled every 5 nm · CC BY-SA 4.0"
                    )
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(8).background(Color(white: 0.028), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.09)))
    }

    private func plot(_ data: ScopeData, on ctx: inout GraphicsContext, rect: CGRect, tint: Color?) {
        guard data.hdr == engine.scopeHDR, data.output == engine.scopeOutput else { return }
        var c = ctx
        c.blendMode = .screen
        let rgb: [Color] = [.red, .green, .blue]
        if mode == .histogram {
            let channels =
                tint == nil && engine.scopeColor
                ? [data.histR, data.histG, data.histB, data.histL] : [data.histL]
            for (j, bins) in channels.enumerated() {
                let col = tint ?? (channels.count == 1 || j == 3 ? Color.white : rgb[j])
                var path = Path()
                path.move(to: CGPoint(x: 0, y: rect.height))
                for i in bins.indices {
                    let h = min(1, sqrt(Double(bins[i])) * engine.scopeGain)
                    path.addLine(to: CGPoint(x: CGFloat(i) / 255 * rect.width, y: (1 - h) * rect.height))
                }
                path.addLine(to: CGPoint(x: rect.width, y: rect.height))
                c.fill(path, with: .color(col.opacity(j == 3 ? 0.08 : 0.38)))
                c.stroke(path, with: .color(col.opacity(0.85)), lineWidth: 0.9)
            }
            return
        }
        let image: CGImage
        switch mode {
        case .waveform: image = data.waveform
        case .parade: image = data.parade
        case .cie: image = data.cie
        default: image = data.vectorscope
        }
        let separate = mode == .parade && tint == nil && engine.scopeColor
        for i in 0..<(separate ? 3 : 1) {
            var layer = c
            if separate {
                layer.clip(
                    to: Path(
                        CGRect(x: rect.width * CGFloat(i) / 3, y: 0, width: rect.width / 3, height: rect.height)
                    ))
            }
            let col = tint ?? (separate ? rgb[i] : engine.scopeColor ? Color.mint : Color.white)
            var gain = ColorMatrix()
            gain.r1 = Float(engine.scopeGain)
            gain.g2 = gain.r1
            gain.b3 = gain.r1
            layer.addFilter(.colorMultiply(col))
            layer.addFilter(.colorMatrix(gain))
            layer.draw(Image(decorative: image, scale: 1), in: rect)
        }
    }

    private func guides(_ c: inout GraphicsContext, _ r: CGRect) {
        let grid = Color.white.opacity(engine.scopeGrid * 0.65)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
        }
        func line(_ p: CGPoint, _ q: CGPoint, _ color: Color) {
            var path = Path()
            path.move(to: p)
            path.addLine(to: q)
            c.stroke(path, with: .color(color), lineWidth: 0.7)
        }
        func text(_ label: String, _ p: CGPoint) {
            c.draw(
                Text(label).font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundColor(
                    .white.opacity(0.8)), at: p)
        }
        if mode == .cie {
            for i in 1...8 {
                let t = Double(i) / 9
                line(point(0, t), point(1, t), grid)
                if i < 8 { line(point(Double(i) / 8, 0), point(Double(i) / 8, 1), grid) }
            }
            func xy(_ x: Double, _ y: Double) -> CGPoint { point(x / 0.8, 1 - y / 0.9) }
            var locus = Path()
            for (index, p) in spectrumLocus.enumerated() {
                let v = xy(p.0, p.1)
                if index == 0 { locus.move(to: v) } else { locus.addLine(to: v) }
            }
            locus.closeSubpath()
            c.stroke(locus, with: .color(.white.opacity(0.7)), lineWidth: 1)
            func triangle(_ a: CGPoint, _ b: CGPoint, _ d: CGPoint, _ color: Color) {
                line(a, b, color)
                line(b, d, color)
                line(d, a, color)
            }
            triangle(xy(0.64, 0.33), xy(0.3, 0.6), xy(0.15, 0.06), .cyan)
            triangle(xy(0.68, 0.32), xy(0.265, 0.69), xy(0.15, 0.06), .orange)
            triangle(xy(0.708, 0.292), xy(0.17, 0.797), xy(0.131, 0.046), .green)
            let white = xy(0.3127, 0.329)
            c.stroke(
                Path(ellipseIn: CGRect(x: white.x - 3, y: white.y - 3, width: 6, height: 6)),
                with: .color(.white))
            text("y .9", point(0.12, 0.06))
            text("x .8", point(0.87, 0.94))
        } else if mode == .vectorscope {
            for f in [0.25, 0.5, 0.75, 1.0] {
                c.stroke(
                    Path(ellipseIn: r.insetBy(dx: r.width * (1 - f) / 2, dy: r.height * (1 - f) / 2)),
                    with: .color(grid), lineWidth: 0.7)
            }
            line(point(0, 0.5), point(1, 0.5), grid)
            line(point(0.5, 0), point(0.5, 1), grid)
            if engine.skinLine { line(point(0.5, 0.5), point(0.228, 0.081), .orange.opacity(0.8)) }
            let targets: [(Double, Double, Color)] = [
                (-0.115, 0.5, .red), (-0.385, -0.454, .green), (0.5, -0.046, .blue),
            ]
            for (x, y, color) in targets {
                for sign in [0.75, -0.75] {
                    let p = point(0.5 + x * sign, 0.5 - y * sign)
                    c.stroke(
                        Path(CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                        with: .color(sign > 0 ? color : .white.opacity(0.6)))
                }
            }
        } else {
            let levels = engine.scopeHDR ? [0, 10, 100, 1000, 10000] : [0, 25, 50, 75, 100]
            for v in levels {
                let f = engine.scopeHDR ? log10(1 + Double(v)) / log10(10001.0) : Double(v) / 100
                let label = v >= 1000 ? "\(v/1000)k" : "\(v)"
                if mode == .histogram {
                    line(point(f, 0), point(f, 1), grid)
                    text(label, CGPoint(x: min(r.width - 9, max(8, r.width * f)), y: r.height - 6))
                } else {
                    line(point(0, 1 - f), point(1, 1 - f), grid)
                    text(label, CGPoint(x: 9, y: min(r.height - 5, max(5, r.height * (1 - f)))))
                }
            }
            if mode == .parade {
                for t in [1.0 / 3, 2.0 / 3] { line(point(t, 0), point(t, 1), grid) }
                for (i, s) in ["R", "G", "B"].enumerated() { text(s, point((Double(i) + 0.5) / 3, 0.07)) }
            }
        }
    }
}

private struct HDRInspector: View {
    @ObservedObject var engine: MediaEngine
    @State private var advanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("HDR Inspector", systemImage: "sun.max.fill").font(.headline)
                Spacer()
                Button {
                    engine.hdrOpen = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain).help("Close HDR inspector")
            }
            if engine.displayMode == .error && engine.hasMediaA && engine.hasMediaB {
                Button("Return to Split to inspect the image") { engine.displayMode = .split }
            } else {
                HStack {
                    Picker("Overlay", selection: $engine.hdr.view) {
                        ForEach(HDRView.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden()
                    if engine.hdr.view != .original {
                        Toggle("50/50", isOn: $engine.hdr.split).toggleStyle(.button)
                            .help("Compare one source with its overlay. Drag the divider to adjust.")
                            .onChange(of: engine.hdr.split) { engine.hdr.divider = 0.5 }
                        if engine.diagnosticSplit && engine.hasMediaA && engine.hasMediaB {
                            Picker("Side", selection: $engine.diagnosticSide) {
                                Text("A").tag(MediaSide.a)
                                Text("B").tag(MediaSide.b)
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 64)
                        }
                    }
                }
                legend
            }
            HStack {
                Text(engine.scopeOutput ? "Output · estimated nits" : "Source · nits")
                Spacer()
                Text("Min / Avg / Peak")
            }.font(.caption).foregroundStyle(.white.opacity(0.7))
            if engine.hasMediaA { summary("A", engine.signalA, engine.scopeDataA, Theme.sideA) }
            if engine.hasMediaB { summary("B", engine.signalB, engine.scopeDataB, Theme.sideB) }
            if engine.hasMediaA && !engine.signalA.isPQ || engine.hasMediaB && !engine.signalB.isPQ {
                Text("~ Reference white · 1.0 = \(Int(engine.hdr.reference)) nits")
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup("Reference & tone mapping", isExpanded: $advanced) {
                VStack(spacing: 7) {
                    if engine.hasMediaA { metadata("A", engine.signalA) }
                    if engine.hasMediaB { metadata("B", engine.signalB) }
                    control("Reference", $engine.hdr.reference, 80...500)
                    control("Peak", $engine.hdr.peak, 100...10000)
                    control("Diffuse", $engine.hdr.white, 80...500)
                    control("Black floor", $engine.hdr.floor, 0...1, decimals: 3)
                    Toggle("Use HDR rolloff instead of Tone", isOn: $engine.hdr.mapOutput)
                    control("Rolloff", $engine.hdr.rolloff, 0...1, decimals: 2)
                        .disabled(!engine.hdr.mapOutput)
                    Button("Reset HDR settings") { engine.hdr = HDRSettings() }
                }.padding(.top, 6)
            }
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(10).background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
    }

    private func control(
        _ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, decimals: Int = 0
    ) -> some View {
        HStack {
            Text(name).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(name)
            TextField(name, value: value, format: .number.precision(.fractionLength(decimals)))
                .frame(width: 60)
                .onChange(of: value.wrappedValue) {
                    value.wrappedValue = min(range.upperBound, max(range.lowerBound, value.wrappedValue))
                }
        }
    }

    private func metadata(_ label: String, _ info: SignalInfo) -> some View {
        VStack(alignment: .leading) {
            Text(
                "\(label)  \(info.transfer) · \(info.primaries) · \(info.bits.map { "\($0)-bit" } ?? "depth unknown")"
            )
            if info.maxCLL != nil || info.maxFALL != nil || info.masterPeak != nil {
                Text(
                    "MaxCLL \(info.maxCLL.map(String.init) ?? "—") · FALL \(info.maxFALL.map(String.init) ?? "—") · Master \(info.masterPeak.map(String.init) ?? "—")"
                )
            }
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
    }

    private func summary(_ name: String, _ info: SignalInfo, _ data: ScopeData?, _ color: Color) -> some View {
        HStack {
            Text(name).bold().foregroundStyle(color)
            Text(info.transfer).lineLimit(1)
            Spacer(minLength: 2)
            if let data, data.output == engine.scopeOutput {
                let prefix = info.isPQ && !engine.scopeOutput ? "" : "~"
                Text(prefix + String(format: "%.2f / %.1f / %.1f", data.minimum, data.average, data.peak))
                    .font(.system(size: 11, weight: .medium, design: .monospaced)).minimumScaleFactor(0.75)
                    .lineLimit(1)
            } else {
                Text("—")
            }
        }
    }

    @ViewBuilder private var legend: some View {
        switch engine.hdr.view {
        case .nitMap:
            LinearGradient(
                colors: [
                    .black, Color(red: 0, green: 0, blue: 0.6), Color(red: 0, green: 0.6, blue: 1),
                    Color(red: 0, green: 1, blue: 0), Color(red: 1, green: 1, blue: 0),
                    Color(red: 1, green: 0, blue: 0), .white,
                ], startPoint: .leading, endPoint: .trailing
            )
            .frame(height: 6).clipShape(Capsule())
            HStack {
                Text("0")
                Spacer()
                Text("10")
                Spacer()
                Text("100")
                Spacer()
                Text("1k")
                Spacer()
                Text("10k")
            }
            .font(.caption2)
        case .gamut:
            Picker("Outside", selection: $engine.hdr.gamut) {
                ForEach(TargetGamut.allCases, id: \.self) { Text($0.title).tag($0) }
            }.foregroundStyle(.yellow)
        case .clipping:
            HStack {
                Text("≤ \(engine.hdr.floor,specifier:"%.3f")").foregroundStyle(.cyan)
                Spacer()
                Text("≥ \(Int(engine.hdr.peak)) nits").foregroundStyle(.pink)
            }
        case .falseColor:
            HStack {
                Text("Floor").foregroundStyle(.purple)
                Text("<2%").foregroundStyle(.blue)
                Text("18%").foregroundStyle(.green)
                Text("White").foregroundStyle(.yellow)
                Text("Peak").foregroundStyle(.red)
            }.font(.caption).help("Percentages are relative to diffuse white")
        case .original: EmptyView()
        }
    }
}

struct HDRProbe: View {
    @ObservedObject var engine: MediaEngine
    private func row(
        _ tag: String, _ color: Color, _ sample: MediaEngine.PixelSample, _ loupe: CGImage?, _ info: SignalInfo
    ) -> some View {
        let v = sample.rgba
        let nits = HDRMath.luminance(v) * info.scale(engine.hdr)
        let pq = HDRMath.pq(nits)
        return HStack(spacing: 8) {
            if let loupe {
                Image(decorative: loupe, scale: 1).resizable().interpolation(.none)
                    .frame(width: 55, height: 55).clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(Rectangle().stroke(.black, lineWidth: 3).frame(width: 6, height: 6))
                    .overlay(Rectangle().stroke(.white, lineWidth: 1).frame(width: 6, height: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(tag)  \(info.isPQ ? "" : "~")\(nits,specifier:"%.2f") nit · \(HDRMath.stops(nits,engine.hdr.white)) EV"
                ).bold().foregroundStyle(color)
                Text(String(format: "RGB %.3f %.3f %.3f", v.x, v.y, v.z))
                Text(
                    String(format: "PQ %.1f%% · %d/1023 · ", pq * 100, Int((pq * 1023).rounded()))
                        + HDRMath.gamut(v))
                Text("x \(Int(sample.pixel.x))  y \(Int(sample.pixel.y))").foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var rows: some View {
        if let a = engine.hoverSampleA { row("A", Theme.sideA, a, engine.loupeA, engine.signalA) }
        if let b = engine.hoverSampleB { row("B", Theme.sideB, b, engine.loupeB, engine.signalB) }
    }
    var body: some View {
        VStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { rows }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { rows }
            }
            if let a = engine.hoverSampleA, let b = engine.hoverSampleB {
                let x = HDRMath.luminance(a.rgba) * engine.signalA.scale(engine.hdr)
                let y = HDRMath.luminance(b.rgba) * engine.signalB.scale(engine.hdr)
                Text("A − B   \(x-y,specifier:"%+.2f") nit   \(HDRMath.stops(x,y)) EV")
            }
        }
        .font(.system(size: 10, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8)
        .padding(10).inspectionSurface(radius: 15)
    }
}
