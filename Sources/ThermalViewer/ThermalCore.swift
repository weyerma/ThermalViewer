import Foundation

// MARK: - Frame-Layout
//
// InfiRay Tiny1-B / Tiny1-C (and P2 Pro / TC001) deliver a double-height YUYV frame
// over UVC, e.g. 256x384:
//   rows 0..191   : ISP image (YUV422, 8-bit greyscale in the Y channel)
//   rows 192..383 : temperature data, 1 x UInt16 (little endian) per pixel
// Temperature:
//   Tiny1-B (CA09B):  T[°C] = raw / 16 - 273.15
//   Tiny1-C (CA09D):  T[°C] = raw / 64 - 273.15
// (determined by analysing the vendor's Windows software)

struct FrameLayout: Equatable {
    let width: Int          // pixels
    let height: Int         // pixels, incl. temperature half
    let sensorHeight: Int   // height of one half
    let hasTemp: Bool

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let h43 = width * 3 / 4
        if height >= 2 * h43 && h43 > 0 {
            sensorHeight = h43
            hasTemp = true
        } else if height >= width && height >= 2 {
            sensorHeight = height / 2
            hasTemp = true
        } else {
            sensorHeight = height
            hasTemp = false
        }
    }

    var rowBytes: Int { width * 2 }
}

// MARK: - Decode configuration

struct DecodeConfig: Hashable {
    var bigEndian: Bool
    var divisor: Float      // 16 (Tiny1-B) or 64 (Tiny1-C)
    var tempInTop: Bool

    var label: String {
        "\(bigEndian ? "BE" : "LE") ÷\(Int(divisor))" + (tempInTop ? tr(" (upper half)", " (obere Haelfte)") : "")
    }

    /// Order = priority. The first plausible candidate wins.
    static let autoCandidates: [DecodeConfig] = [
        DecodeConfig(bigEndian: false, divisor: 64, tempInTop: false),
        DecodeConfig(bigEndian: false, divisor: 16, tempInTop: false),
        DecodeConfig(bigEndian: true, divisor: 64, tempInTop: false),
        DecodeConfig(bigEndian: true, divisor: 16, tempInTop: false),
        DecodeConfig(bigEndian: false, divisor: 64, tempInTop: true),
        DecodeConfig(bigEndian: false, divisor: 16, tempInTop: true),
    ]
}

enum DecodeMode: String, CaseIterable, Identifiable {
    case auto, le64, le16, be64, be16
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return tr("Automatic", "Automatisch")
        case .le64: return "LE ÷64 (Tiny1-C / P2)"
        case .le16: return "LE ÷16 (Tiny1-B)"
        case .be64: return "BE ÷64"
        case .be16: return "BE ÷16"
        }
    }

    var fixed: DecodeConfig? {
        switch self {
        case .auto: return nil
        case .le64: return DecodeConfig(bigEndian: false, divisor: 64, tempInTop: false)
        case .le16: return DecodeConfig(bigEndian: false, divisor: 16, tempInTop: false)
        case .be64: return DecodeConfig(bigEndian: true, divisor: 64, tempInTop: false)
        case .be16: return DecodeConfig(bigEndian: true, divisor: 16, tempInTop: false)
        }
    }
}

// MARK: - Decoding

struct DecodedFrame {
    var width: Int
    var height: Int
    var temps: [Float]      // °C, empty if there is no temperature data
    var luma: [UInt8]       // ISP image (Y channel)
}

enum TempDecoder {

    @inline(__always)
    static func u16(_ p: UnsafePointer<UInt8>, _ i: Int, _ be: Bool) -> UInt16 {
        let a = UInt16(p[i]), b = UInt16(p[i + 1])
        return be ? (a << 8) | b : (b << 8) | a
    }

    /// Checks whether a configuration yields plausible temperatures.
    /// Returns a roughness score (smaller = smoother) or nil.
    static func evaluate(raw: [UInt8], layout: FrameLayout, cfg: DecodeConfig) -> Float? {
        let w = layout.width, h = layout.sensorHeight, rb = layout.rowBytes
        guard w >= 8, h >= 8 else { return nil }
        let start = cfg.tempInTop ? 0 : h * rb
        guard start + h * rb <= raw.count else { return nil }

        var samples: [Float] = []
        var diffs: [Float] = []
        samples.reserveCapacity((w / 4) * (h / 4) + 4)
        diffs.reserveCapacity((w / 4) * (h / 4) + 4)
        raw.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            let p = base + start
            var y = 1
            while y < h - 1 {
                var x = 1
                while x < w - 2 {
                    let i = y * rb + x * 2
                    let t0 = Float(u16(p, i, cfg.bigEndian)) / cfg.divisor - 273.15
                    let t1 = Float(u16(p, i + 2, cfg.bigEndian)) / cfg.divisor - 273.15
                    samples.append(t0)
                    diffs.append(abs(t1 - t0))
                    x += 4
                }
                y += 4
            }
        }
        guard samples.count > 16 else { return nil }
        samples.sort()
        diffs.sort()
        let c = samples.count
        let med = samples[c / 2]
        let p01 = samples[c / 100]
        let p99 = samples[min(c - 1, c * 99 / 100)]
        // robust roughness measure: edges/hotspots don't matter, a wrong byte order does
        let r = diffs[diffs.count / 2] + 0.25 * diffs[diffs.count * 3 / 4]
        guard med > -40, med < 150,
              p01 > -60, p99 < 650,
              (p99 - p01) < 400,
              r < 2 else { return nil }
        return r
    }

    static func decode(raw: [UInt8], layout: FrameLayout, cfg: DecodeConfig?, lumaOffset: Int) -> DecodedFrame {
        let w = layout.width, h = layout.sensorHeight, rb = layout.rowBytes
        var luma = [UInt8](repeating: 0, count: w * h)
        var temps: [Float] = []

        let imageStart = (cfg?.tempInTop ?? false) ? h * rb : 0
        raw.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            if imageStart + h * rb <= raw.count {
                let p = base + imageStart
                luma.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<h {
                        let row = y * rb + lumaOffset
                        let o = y * w
                        for x in 0..<w { dst[o + x] = p[row + x * 2] }
                    }
                }
            }
            if let cfg = cfg, layout.hasTemp {
                let ts = cfg.tempInTop ? 0 : h * rb
                if ts + h * rb <= raw.count {
                    temps = [Float](repeating: 0, count: w * h)
                    let p = base + ts
                    let inv = 1 / cfg.divisor
                    let be = cfg.bigEndian
                    temps.withUnsafeMutableBufferPointer { dst in
                        for y in 0..<h {
                            let row = y * rb
                            let o = y * w
                            for x in 0..<w {
                                dst[o + x] = Float(u16(p, row + x * 2, be)) * inv - 273.15
                            }
                        }
                    }
                }
            }
        }
        return DecodedFrame(width: w, height: h, temps: temps, luma: luma)
    }

    /// Emissivity/offset correction (grey-body approximation, T^4).
    /// Assumes the camera computes internally with epsCam and reflected temperature = reflC.
    static func applyCorrection(_ t: inout [Float], eps: Float, epsCam: Float, reflC: Float, offset: Float) {
        let needEps = abs(eps - epsCam) > 0.0005
        if !needEps && offset == 0 { return }
        let tr = Double(reflC) + 273.15
        let tr4 = tr * tr * tr * tr
        let e = Double(max(0.05, min(1, eps)))
        let ec = Double(max(0.05, min(1, epsCam)))
        let off = offset
        t.withUnsafeMutableBufferPointer { buf in
            for i in 0..<buf.count {
                var v = buf[i]
                if needEps {
                    let tk = Double(v) + 273.15
                    let s = ec * tk * tk * tk * tk + (1 - ec) * tr4
                    let w = max((s - (1 - e) * tr4) / e, 1)
                    v = Float(pow(w, 0.25) - 273.15)
                }
                buf[i] = v + off
            }
        }
    }
}

// MARK: - Auto-detection, voting over several frames

final class FrameDecoder {
    private(set) var mode: DecodeMode = .auto
    private(set) var locked: DecodeConfig?
    private var votes: [DecodeConfig: Int] = [:]
    private(set) var framesTried = 0

    func setMode(_ m: DecodeMode) {
        if m != mode { mode = m; reset() }
    }

    func reset() {
        locked = nil
        votes.removeAll()
        framesTried = 0
    }

    var statusText: String {
        if let f = mode.fixed { return tr("Manual: ", "Manuell: ") + f.label }
        if let l = locked { return tr("Detected: ", "Erkannt: ") + l.label }
        if votes.isEmpty { return framesTried > 30 ? tr("No plausible temperature data", "Keine plausiblen Temperaturdaten") : tr("Detecting format…", "Erkenne Format…") }
        return tr("Detecting format…", "Erkenne Format…") + " (\(votes.values.reduce(0, +)) Frames)"
    }

    func config(for raw: [UInt8], layout: FrameLayout) -> DecodeConfig? {
        if let f = mode.fixed { return f }
        if let l = locked { return l }
        framesTried += 1
        // Lower half first (normal case), then upper. Within a group the smoothest candidate wins.
        let groups = [Array(DecodeConfig.autoCandidates.prefix(4)), Array(DecodeConfig.autoCandidates.dropFirst(4))]
        for group in groups {
            var best: (score: Float, cfg: DecodeConfig)?
            for c in group {
                if let r = TempDecoder.evaluate(raw: raw, layout: layout, cfg: c) {
                    if best == nil || r < best!.score - 0.001 { best = (r, c) }
                }
            }
            if let b = best {
                votes[b.cfg, default: 0] += 1
                break
            }
        }
        guard let best = votes.max(by: { $0.value < $1.value }) else { return nil }
        if best.value >= 5 { locked = best.key }
        return best.key
    }
}

// MARK: - Geometry

enum FrameTransform {
    /// Rotates (clockwise) and flips a row-major array.
    static func apply<T>(_ src: [T], w: Int, h: Int, rotation: Int, flipH: Bool, flipV: Bool) -> (data: [T], w: Int, h: Int) {
        let rot = ((rotation % 360) + 360) % 360
        if rot == 0 && !flipH && !flipV { return (src, w, h) }
        guard src.count == w * h, w > 0, h > 0 else { return (src, w, h) }
        let swap = (rot == 90 || rot == 270)
        let nw = swap ? h : w
        let nh = swap ? w : h
        var dst = src
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for y in 0..<nh {
                    let fy = flipV ? nh - 1 - y : y
                    for x in 0..<nw {
                        let fx = flipH ? nw - 1 - x : x
                        let sx: Int, sy: Int
                        switch rot {
                        case 90:  sx = fy;         sy = h - 1 - fx
                        case 180: sx = w - 1 - fx; sy = h - 1 - fy
                        case 270: sx = w - 1 - fy; sy = fx
                        default:  sx = fx;         sy = fy
                        }
                        d[y * nw + x] = s[sy * w + sx]
                    }
                }
            }
        }
        return (dst, nw, nh)
    }
}

// MARK: - Statistics

struct FrameStats {
    var minT: Float
    var maxT: Float
    var minIdx: Int
    var maxIdx: Int
    var centerT: Float
    var meanT: Float

    static func compute(_ t: [Float], w: Int, h: Int) -> FrameStats? {
        guard !t.isEmpty, t.count == w * h else { return nil }
        var mn = Float.greatestFiniteMagnitude, mx = -Float.greatestFiniteMagnitude
        var mni = 0, mxi = 0
        var sum: Double = 0
        t.withUnsafeBufferPointer { b in
            for i in 0..<b.count {
                let v = b[i]
                if v < mn { mn = v; mni = i }
                if v > mx { mx = v; mxi = i }
                sum += Double(v)
            }
        }
        // centre: 3x3 mean
        let cx = w / 2, cy = h / 2
        var cs: Float = 0, cn: Float = 0
        for dy in -1...1 {
            for dx in -1...1 {
                let x = cx + dx, y = cy + dy
                if x >= 0, x < w, y >= 0, y < h { cs += t[y * w + x]; cn += 1 }
            }
        }
        return FrameStats(minT: mn, maxT: mx, minIdx: mni, maxIdx: mxi,
                          centerT: cn > 0 ? cs / cn : t[cy * w + cx],
                          meanT: Float(sum / Double(t.count)))
    }
}
