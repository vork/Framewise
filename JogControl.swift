import SwiftUI

enum JogMath {
    static func wrapped(_ time: Double, start: Double, end: Double) -> Double {
        guard end > start else { return start }
        let offset = (time - start).truncatingRemainder(dividingBy: end - start)
        return offset < 0 ? end + offset : start + offset
    }

    static func arc(from a: Double, to b: Double) -> Double {
        atan2(sin(b - a), cos(b - a))
    }

    static func rate(_ angle: Double) -> Double {
        // Leave a detent at 12 o'clock and enough travel for sub-frame rates.
        let x = min(1, max(0, (abs(angle) - 0.07) / 2.58))
        return x == 0 ? 0 : (angle < 0 ? -1 : 1) * 0.1 * pow(500, x)
    }

    static func window(position: Double, zoom: Double) -> ClosedRange<Double> {
        let span = 1 / max(1, zoom)
        let start = min(1 - span, max(0, position - span * 0.5))
        return start...(start + span)
    }
}

struct JogButton: View {
    @ObservedObject var engine: MediaEngine

    var body: some View {
        Button {
            engine.jogOpen.toggle()
        } label: {
            Image(systemName: "dial.medium").frame(width: 20, height: 22)
        }
        .buttonStyle(GhostButtonStyle(active: engine.jogOpen || engine.shuttleRate != 0))
        .accessibilityLabel("Jog and shuttle")
        .help("Jog and shuttle (G) · J reverse · K stop · L forward")
    }
}

struct JogWheel: View {
    @ObservedObject var engine: MediaEngine
    @State private var outer = false
    @State private var lastAngle: Double?
    @State private var residual = 0.0
    @State private var needle = 0.0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Jog & shuttle").font(.headline)
                Spacer()
                Button {
                    engine.jogOpen = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).accessibilityLabel("Close jog wheel")
            }
            ZStack {
                Circle().fill(.black.opacity(0.35))
                Circle().strokeBorder(.white.opacity(0.12))
                Circle().fill(.white.opacity(0.055)).padding(33)
                Canvas { ctx, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    func point(_ angle: Double, _ r: Double) -> CGPoint {
                        CGPoint(x: center.x + sin(angle) * r, y: center.y - cos(angle) * r)
                    }
                    for i in -30...30 {
                        let angle = Double(i) * 2.65 / 30
                        var tick = Path()
                        tick.move(to: point(angle, 102))
                        tick.addLine(to: point(angle, i % 5 == 0 ? 89 : 96))
                        ctx.stroke(
                            tick, with: .color(i == 0 ? .white : (i < 0 ? Theme.sideA : Theme.sideB)),
                            lineWidth: i % 5 == 0 ? 2 : 0.8)
                    }
                    for i in 0..<48 {
                        let a = Double(i) * Double.pi / 24
                        let p = point(a, 69)
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2)),
                            with: .color(.white.opacity(0.44)))
                    }
                    let pointer = point(needle, outer ? 96 : 69)
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: pointer.x - 5, y: pointer.y - 5, width: 10, height: 10)),
                        with: .color(.white))
                }
                VStack(spacing: 5) {
                    Text(engine.shuttleRate == 0 ? "JOG" : "SHUTTLE").tracking(1.5).font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(
                        engine.shuttleRate == 0
                            ? "F \(engine.currentFrame)" : String(format: "%+.2f×", engine.shuttleRate)
                    )
                    .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                    Text(engine.currentTimeString).font(.system(size: 11, design: .monospaced))
                }.frame(width: 112)
            }
            .frame(width: 220, height: 220)
            .contentShape(Circle())
            .overlay {
                WheelInput { point, starting in
                    turn(point, starting: starting)
                } ended: {
                    if outer { engine.pause() }
                    outer = false
                    needle = 0
                    lastAngle = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Jog by frame")
            .accessibilityValue("Frame \(engine.currentFrame)")
            .accessibilityAdjustableAction {
                if $0 == .increment { engine.stepForward() } else { engine.stepBackward() }
            }
            HStack(spacing: 4) {
                ForEach([-4.0, -1, -0.25, 0, 0.25, 1, 4], id: \.self) { rate in
                    Button {
                        engine.shuttle(rate)
                    } label: {
                        if rate == 0 {
                            Image(systemName: "stop.fill")
                        } else {
                            Text(String(format: "%g", rate))
                        }
                    }.help(rate == 0 ? "Stop (K)" : String(format: "%g× playback", rate))
                }
            }.controlSize(.small)
            Text("Inner dial steps frames · Shift for fine control\nHold the outer ring to shuttle up to ±50×")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(width: 286).padding(14).inspectionSurface(radius: 22)
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .preferredColorScheme(.dark)
        .onKeyPress(.escape) {
            engine.jogOpen = false
            return .handled
        }
        .onDisappear { if lastAngle != nil && outer { engine.pause() } }
    }

    private func turn(_ point: CGPoint, starting: Bool) {
        let x = point.x - 110
        let y = 110 - point.y
        let angle = atan2(x, y)
        if starting {
            outer = hypot(x, y) > 78
            engine.pause()
            residual = 0
        }
        if outer {
            // Do not jump from full forward to full reverse across the gap.
            let unwrapped = starting ? angle : needle + JogMath.arc(from: lastAngle ?? angle, to: angle)
            needle = min(2.65, max(-2.65, unwrapped))
            engine.shuttle(JogMath.rate(needle))
        } else if hypot(x, y) > 15 {
            let fine = NSEvent.modifierFlags.contains(.shift)
            residual += JogMath.arc(from: lastAngle ?? angle, to: angle) * (fine ? 6 : 24) / .pi
            let frames = Int(residual.rounded())
            if frames != 0 {
                engine.seekToFrame(engine.currentFrame + frames)
                residual -= Double(frames)
            }
            needle = angle
        }
        lastAngle = angle
    }
}

/// A native drag keeps receiving events outside the dial and preserves
/// the starting angle across SwiftUI updates from the playhead.
private struct WheelInput: NSViewRepresentable {
    let move: (CGPoint, Bool) -> Void
    let ended: () -> Void
    final class Dial: NSView {
        var input: WheelInput?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            input?.move(convert(event.locationInWindow, from: nil), true)
        }
        override func mouseDragged(with event: NSEvent) {
            input?.move(convert(event.locationInWindow, from: nil), false)
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            input?.ended()
        }
    }
    func makeNSView(context: Context) -> Dial { Dial() }
    func updateNSView(_ view: Dial, context: Context) { view.input = self }
}
