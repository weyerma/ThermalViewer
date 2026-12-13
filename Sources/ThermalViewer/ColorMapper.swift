import Foundation
import CoreGraphics

enum DisplaySource: String, CaseIterable, Identifiable {
    case temperature, isp
    var id: String { rawValue }
    var title: String { self == .temperature ? tr("Temperature (AGC)", "Temperatur (AGC)") : tr("Camera ISP image", "ISP-Bild der Kamera") }
}

/// Maps temperatures or ISP luma through a palette to an RGBA image.
final class ColorMapper {
    private var emaLo: Float?
    private var emaHi: Float?

    func resetAGC() { emaLo = nil; emaHi = nil }

    /// Determines the display range. Auto: smoothed min/max so the image does not flicker.
    func range(stats: FrameStats?, auto: Bool, manualLo: Float, manualHi: Float) -> (Float, Float) {
        if !auto {
            let lo = min(manualLo, manualHi), hi = max(manualLo, manualHi)
            return (lo, max(hi, lo + 0.1))
        }
        guard let s = stats else { return (0, 1) }
        let a: Float = 0.25
        let lo = emaLo.map { $0 + (s.minT - $0) * a } ?? s.minT
        let hi = emaHi.map { $0 + (s.maxT - $0) * a } ?? s.maxT
        emaLo = lo; emaHi = hi
        var l = lo, h = hi
        if h - l < 1 { let m = (h + l) / 2; l = m - 0.5; h = m + 0.5 }
        return (l, h)
    }

    func rgba(temps: [Float], lo: Float, hi: Float, palette: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: temps.count * 4)
        let scale = 255 / max(hi - lo, 0.001)
        temps.withUnsafeBufferPointer { t in
            palette.withUnsafeBufferPointer { p in
                out.withUnsafeMutableBufferPointer { o in
                    for i in 0..<t.count {
                        var v = (t[i] - lo) * scale
                        if !(v >= 0) { v = 0 }      // also catches NaN
                        if v > 255 { v = 255 }
                        let k = Int(v) * 3
                        o[i * 4] = p[k]; o[i * 4 + 1] = p[k + 1]; o[i * 4 + 2] = p[k + 2]
                    }
                }
            }
        }
        return out
    }

    func rgba(luma: [UInt8], palette: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: luma.count * 4)
        luma.withUnsafeBufferPointer { l in
            palette.withUnsafeBufferPointer { p in
                out.withUnsafeMutableBufferPointer { o in
                    for i in 0..<l.count {
                        let k = Int(l[i]) * 3
                        o[i * 4] = p[k]; o[i * 4 + 1] = p[k + 1]; o[i * 4 + 2] = p[k + 2]
                    }
                }
            }
        }
        return out
    }

    static func makeImage(rgba: [UInt8], w: Int, h: Int) -> CGImage? {
        guard w > 0, h > 0, rgba.count == w * h * 4 else { return nil }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Vertical colour bar (hot at the top).
    static func colorBar(palette: [UInt8]) -> CGImage? {
        var px = [UInt8](repeating: 255, count: 256 * 4)
        for y in 0..<256 {
            let k = (255 - y) * 3
            px[y * 4] = palette[k]; px[y * 4 + 1] = palette[k + 1]; px[y * 4 + 2] = palette[k + 2]
        }
        return makeImage(rgba: px, w: 1, h: 256)
    }
}
