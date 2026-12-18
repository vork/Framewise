import AVFoundation
import CoreImage
import ImageIO
import Metal

enum HDRView: Int, CaseIterable {
    case original, nitMap, clipping, gamut, falseColor
    var title: String { ["Original", "Nit map", "Clipping", "Gamut", "False color"][rawValue] }
}

enum TargetGamut: Int, CaseIterable {
    case rec709, p3, rec2020
    var title: String { ["Rec.709", "Display P3", "Rec.2020"][rawValue] }
}

struct HDRSettings: Equatable {
    var view: HDRView = .original
    var split = false
    var divider = 0.5
    var gamut: TargetGamut = .p3
    var peak = 1000.0
    var white = 203.0
    var floor = 0.005
    var rolloff = 0.5
    var mapOutput = false
    var reference = 203.0
}

struct SignalInfo: Equatable {
    var transfer = "Relative"
    var primaries = "Unspecified"
    var bits: Int?
    var maxCLL: Int?
    var maxFALL: Int?
    var masterPeak: Int?
    var isPQ: Bool { transfer == "PQ" }

    init() {}
    init(_ format: CMFormatDescription) {
        let data = CMFormatDescriptionGetExtensions(format) as NSDictionary? ?? [:]
        let function = data[kCMFormatDescriptionExtension_TransferFunction] as? String ?? ""
        let primary = data[kCMFormatDescriptionExtension_ColorPrimaries] as? String ?? ""
        if function.contains("2084") {
            transfer = "PQ"
        } else if function.contains("HLG") {
            transfer = "HLG"
        } else if !function.isEmpty {
            transfer = function.contains("709") ? "BT.709" : function
        }
        primaries = Self.space(primary)
        bits = data["BitsPerComponent"] as? Int
        if let atoms = data[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? NSDictionary,
            let hevc = atoms["hvcC"] as? Data, hevc.count > 18, hevc[0] == 1
        {
            bits = 8 + Int(hevc[17] & 7)
        }
        // ISO/IEC 23008-2 content light and mastering display SEI, big endian.
        if let light = data[kCMFormatDescriptionExtension_ContentLightLevelInfo] as? Data, light.count >= 4 {
            let peak = Int(light[0]) * 256 + Int(light[1])
            let avg = Int(light[2]) * 256 + Int(light[3])
            if peak > 0 { maxCLL = peak }
            if avg > 0 { maxFALL = avg }
        }
        if let display = data[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] as? Data,
            display.count >= 24
        {
            let peak = display[16..<20].reduce(0) { $0 * 256 + Int($1) } / 10000
            if peak > 0 { masterPeak = peak }
        }
    }

    init(image: CIImage, url: URL) {
        let name = (image.colorSpace?.name as String?) ?? ""
        primaries = Self.space(name)
        if name.contains("PQ") {
            transfer = "PQ"
        } else if name.contains("HLG") {
            transfer = "HLG"
        } else if name.contains("Linear") {
            transfer = "Linear"
        } else if name.contains("sRGB") {
            transfer = "sRGB"
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        {
            bits = props[kCGImagePropertyDepth as String] as? Int
        }
    }

    private static func space(_ name: String) -> String {
        if name.contains("2020") || name.contains("2100") { return "Rec.2020" }
        if name.contains("P3") { return "P3" }
        if name.contains("709") || name.contains("sRGB") { return "Rec.709" }
        return name.isEmpty ? "Unknown gamut" : name.replacingOccurrences(of: "kCGColorSpace", with: "")
    }

    func scale(_ settings: HDRSettings) -> Double { isPQ ? HDRMath.pqScale : settings.reference }
}

enum HDRMath {
    static func luminance(_ rgba: SIMD4<Float>) -> Double {
        max(0, Double(rgba.x * 0.2126 + rgba.y * 0.7152 + rgba.z * 0.0722))
    }

    static func pq(_ nits: Double) -> Double {
        let p = pow(min(1, max(0, nits / 10000)), 2610.0 / 16384)
        return pow((3424.0 / 4096 + 2413.0 / 128 * p) / (1 + 2392.0 / 128 * p), 2523.0 / 32)
    }

    // Calibrate Core Image's extended-linear unit against an absolute PQ patch.
    static let pqScale: Double = {
        guard let space = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else { return 203 }
        let v = Float(pq(203))
        var pixel = SIMD4<Float>(v, v, v, 1)
        let patch = CIImage(
            bitmapData: Data(bytes: &pixel, count: 16), bytesPerRow: 16,
            size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: space)
        ScopeSampler.context.render(
            patch, toBitmap: &pixel, rowBytes: 16, bounds: patch.extent,
            format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        return pixel.x.isFinite && pixel.x > 0 ? 203 / Double(pixel.x) : 203
    }()

    static func stops(_ a: Double, _ b: Double) -> String {
        guard a > 0, b > 0, a.isFinite, b.isFinite else { return "—" }
        return String(format: "%+.2f", log2(a / b))
    }

    static func gamut(_ p: SIMD4<Float>) -> String {
        let r = p.x
        let g = p.y
        let b = p.z
        if min(r, g, b) >= -0.0001 { return "709" }
        let p3 = SIMD3<Float>(
            0.82259 * r + 0.17753 * g, 0.0332 * r + 0.96678 * g,
            0.01709 * r + 0.0724 * g + 0.9103 * b)
        if p3.min() >= -0.0001 { return "P3" }
        let wide = SIMD3<Float>(
            0.6274 * r + 0.32928 * g + 0.04332 * b, 0.0691 * r + 0.91954 * g + 0.01136 * b,
            0.01639 * r + 0.08801 * g + 0.8956 * b)
        return wide.min() >= -0.0001 ? "2020" : "Wide+"
    }
}

struct ScopeData: Sendable {
    let histR, histG, histB, histL: [Float]
    let waveform, parade, vectorscope, cie: CGImage
    let peak, average, minimum: Double
    let hdr: Bool
    let output: Bool
}

enum ScopeSampler {
    // Shared by temporal analysis and HDR calibration.
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
        .cacheIntermediates: false,
    ])
}

/// One pass over the viewer's linear textures. Collect all-pixel luminance
/// statistics and a bounded sample for the density plots. Buffers belong
/// to their command buffer until the completion handler has read them.
final class ScopeReadback: @unchecked Sendable {
    static let n = 256
    static let count = 4 * n + 4 * n * n
    let bins: MTLBuffer
    let stats: MTLBuffer
    let tiles: MTLSize
    let pixels: Int
    let hdr, output: Bool

    init?(texture: MTLTexture, hdr: Bool, output: Bool) {
        let w = texture.width
        let h = texture.height
        let size = MTLSize(width: (w + 7) / 8, height: (h + 7) / 8, depth: 1)
        guard let bins = texture.device.makeBuffer(length: Self.count * 4, options: .storageModeShared),
            let stats = texture.device.makeBuffer(
                length: size.width * size.height * 16, options: .storageModeShared)
        else { return nil }
        memset(bins.contents(), 0, bins.length)
        self.bins = bins
        self.stats = stats
        tiles = size
        pixels = w * h
        self.hdr = hdr
        self.output = output
    }

    func encode(_ encoder: MTLComputeCommandEncoder, texture: MTLTexture, uniforms: Uniforms, sideB: Bool) {
        var u = uniforms
        u.analysisSide = sideB ? 1 : 0
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBuffer(bins, offset: 0, index: 1)
        encoder.setBuffer(stats, offset: 0, index: 2)
        encoder.dispatchThreadgroups(tiles, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    }

    func finish() -> ScopeData {
        let table = bins.contents().assumingMemoryBound(to: UInt32.self)
        let partial = stats.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        var low = Float.greatestFiniteMagnitude
        var high: Float = 0
        var total = 0.0
        for i in 0..<(tiles.width * tiles.height) {
            low = min(low, partial[i].x)
            high = max(high, partial[i].y)
            total += Double(partial[i].z)
        }
        let n = Self.n
        let maxH = Float(max(1, UnsafeBufferPointer(start: table, count: 4 * n).max() ?? 1))
        func hist(_ i: Int) -> [Float] {
            (0..<n).map { Float(table[n * i + $0]) / maxH }
        }
        func trace(_ index: Int) -> CGImage {
            let cells = UnsafeBufferPointer(start: table + 4 * n + index * n * n, count: n * n)
            let scale = 200 / log1pf(Float(max(1, cells.max() ?? 1)))
            var bytes = Data(count: n * n)
            bytes.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: UInt8.self)
                for i in cells.indices where cells[i] != 0 {
                    out[i] = UInt8(min(255, 55 + log1pf(Float(cells[i])) * scale))
                }
            }
            return CGImage(
                width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent)!
        }
        return ScopeData(
            histR: hist(0), histG: hist(1), histB: hist(2), histL: hist(3),
            waveform: trace(0), parade: trace(1), vectorscope: trace(2), cie: trace(3),
            peak: Double(high), average: total / Double(pixels), minimum: Double(low),
            hdr: hdr, output: output)
    }
}
