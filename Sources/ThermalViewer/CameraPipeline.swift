import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics

struct ProcessingSettings {
    var paletteIndex = 0
    var source: DisplaySource = .temperature
    var autoRange = true
    var manualLo: Float = 20
    var manualHi: Float = 40
    var rotation = 0
    var flipH = false
    var flipV = false
    var emissivity: Float = 0.95
    var cameraEmissivity: Float = 0.95
    var reflectedTemp: Float = 25
    var offset: Float = 0
    var decodeMode: DecodeMode = .auto
}

struct FrameOutput {
    let image: CGImage
    let width: Int
    let height: Int
    let temps: [Float]          // same geometry as image, empty if there is no temperature data
    let stats: FrameStats?
    let lo: Float
    let hi: Float
}

struct PipelineInfo {
    var rawWidth = 0
    var rawHeight = 0
    var pixelFormat = ""
    var bytesPerRow = 0
    var decodeStatus = ""
    var divisor: Float?         // 16 -> Tiny1-B, 64 -> Tiny1-C
    var fps: Double = 0
}

func fourCCString(_ c: FourCharCode) -> String {
    let chars = [UInt8((c >> 24) & 0xff), UInt8((c >> 16) & 0xff), UInt8((c >> 8) & 0xff), UInt8(c & 0xff)]
    let s = String(bytes: chars, encoding: .ascii) ?? "?"
    return s.trimmingCharacters(in: .controlCharacters).isEmpty ? String(format: "0x%08x", c) : s
}

/// Receives frames from AVFoundation, decodes and renders them (on its own queue).
final class CameraPipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "thermalviewer.capture", qos: .userInteractive)

    private let lock = NSLock()
    private var _settings = ProcessingSettings()
    private var _redetect = false
    private var _uiBusy = false

    // Raw dump
    private var dumpRemaining = 0
    private var dumpIndex = 0
    private var dumpDir: URL?
    private var dumpMeta = ""
    private var dumpCompletion: ((URL?) -> Void)?

    // only used on `queue`
    private let decoder = FrameDecoder()
    private let mapper = ColorMapper()
    private var frameTimes: [TimeInterval] = []

    var onFrame: ((FrameOutput, PipelineInfo) -> Void)?

    var settings: ProcessingSettings {
        get { lock.lock(); defer { lock.unlock() }; return _settings }
        set { lock.lock(); _settings = newValue; lock.unlock() }
    }

    func redetect() {
        lock.lock(); _redetect = true; lock.unlock()
    }

    /// Called from the main thread once a frame has been displayed.
    func uiConsumed() {
        lock.lock(); _uiBusy = false; lock.unlock()
    }

    func startDump(frames: Int, meta: String, completion: @escaping (URL?) -> Void) {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let dir = URL(fileURLWithPath: "/tmp/thermalviewer_dump_\(df.string(from: Date()))")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            completion(nil)
            return
        }
        queue.async {
            self.dumpDir = dir
            self.dumpMeta = meta
            self.dumpRemaining = frames
            self.dumpIndex = 0
            self.dumpCompletion = completion
        }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        let pf = CVPixelBufferGetPixelFormatType(pb)
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)

        var info = PipelineInfo()
        info.rawWidth = w
        info.rawHeight = h
        info.pixelFormat = fourCCString(pf)
        info.fps = updateFPS()

        if CVPixelBufferIsPlanar(pb) {
            // Not a raw format (e.g. 420v): show luma only, no temperatures possible.
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
            let bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            let pw = CVPixelBufferGetWidthOfPlane(pb, 0), ph = CVPixelBufferGetHeightOfPlane(pb, 0)
            var luma = [UInt8](repeating: 0, count: pw * ph)
            luma.withUnsafeMutableBytes { dst in
                for y in 0..<ph { memcpy(dst.baseAddress! + y * pw, base + y * bpr, pw) }
            }
            info.bytesPerRow = bpr
            info.decodeStatus = tr("Planar format \(info.pixelFormat) – no temperature data", "Planares Format \(info.pixelFormat) – keine Temperaturdaten")
            if dumpRemaining > 0 { writeDump(raw: luma, info: info) }
            render(decoded: DecodedFrame(width: pw, height: ph, temps: [], luma: luma), info: info)
            return
        }

        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        info.bytesPerRow = bpr
        let rowBytes = w * 2
        var raw = [UInt8](repeating: 0, count: rowBytes * h)
        raw.withUnsafeMutableBytes { dst in
            let n = min(rowBytes, bpr)
            for y in 0..<h { memcpy(dst.baseAddress! + y * rowBytes, base + y * bpr, n) }
        }
        if dumpRemaining > 0 { writeDump(raw: raw, info: info) }

        let s = settings
        decoder.setMode(s.decodeMode)
        lock.lock()
        let rd = _redetect
        _redetect = false
        lock.unlock()
        if rd { decoder.reset(); mapper.resetAGC() }

        // '2vuy' = UYVY (Y on odd bytes), 'yuvs' = YUYV (Y on even bytes)
        let lumaOffset = (pf == kCVPixelFormatType_422YpCbCr8) ? 1 : 0
        let layout = FrameLayout(width: w, height: h)
        let cfg = layout.hasTemp ? decoder.config(for: raw, layout: layout) : nil
        info.decodeStatus = layout.hasTemp ? decoder.statusText : tr("No temperature part in frame (\(w)x\(h))", "Kein Temperaturteil im Frame (\(w)x\(h))")
        info.divisor = cfg?.divisor

        var dec = TempDecoder.decode(raw: raw, layout: layout, cfg: cfg, lumaOffset: lumaOffset)
        if !dec.temps.isEmpty {
            TempDecoder.applyCorrection(&dec.temps, eps: s.emissivity, epsCam: s.cameraEmissivity,
                                        reflC: s.reflectedTemp, offset: s.offset)
        }
        render(decoded: dec, info: info)
    }

    private func render(decoded: DecodedFrame, info: PipelineInfo) {
        let s = settings
        let lt = FrameTransform.apply(decoded.luma, w: decoded.width, h: decoded.height,
                                      rotation: s.rotation, flipH: s.flipH, flipV: s.flipV)
        var temps: [Float] = []
        var stats: FrameStats?
        if !decoded.temps.isEmpty {
            let tt = FrameTransform.apply(decoded.temps, w: decoded.width, h: decoded.height,
                                          rotation: s.rotation, flipH: s.flipH, flipV: s.flipV)
            temps = tt.data
            stats = FrameStats.compute(temps, w: tt.w, h: tt.h)
        }
        let pal = Palettes.palette(s.paletteIndex).rgb
        let (lo, hi) = mapper.range(stats: stats, auto: s.autoRange, manualLo: s.manualLo, manualHi: s.manualHi)
        let rgba = (s.source == .temperature && !temps.isEmpty)
            ? mapper.rgba(temps: temps, lo: lo, hi: hi, palette: pal)
            : mapper.rgba(luma: lt.data, palette: pal)
        guard let img = ColorMapper.makeImage(rgba: rgba, w: lt.w, h: lt.h) else { return }

        lock.lock()
        if _uiBusy { lock.unlock(); return }   // UI can't keep up -> drop the frame
        _uiBusy = true
        lock.unlock()
        onFrame?(FrameOutput(image: img, width: lt.w, height: lt.h, temps: temps, stats: stats, lo: lo, hi: hi), info)
    }

    private func updateFPS() -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        frameTimes.append(now)
        while let f = frameTimes.first, now - f > 2 { frameTimes.removeFirst() }
        guard frameTimes.count > 1, let first = frameTimes.first else { return 0 }
        return Double(frameTimes.count - 1) / max(now - first, 0.001)
    }

    private func writeDump(raw: [UInt8], info: PipelineInfo) {
        guard let dir = dumpDir else { dumpRemaining = 0; return }
        let url = dir.appendingPathComponent(String(format: "frame_%02d.bin", dumpIndex))
        dumpIndex += 1
        try? Data(raw).write(to: url)
        dumpRemaining -= 1
        if dumpRemaining == 0 {
            var meta = dumpMeta
            meta += "\n[frame]\nwidth=\(info.rawWidth)\nheight=\(info.rawHeight)\n"
            meta += "pixel_format=\(info.pixelFormat)\nbytes_per_row_original=\(info.bytesPerRow)\n"
            meta += "stored_row_bytes=\(info.rawWidth * 2) (padding removed)\n"
            meta += "decode_status=\(decoder.statusText)\n"
            try? meta.write(to: dir.appendingPathComponent("meta.txt"), atomically: true, encoding: .utf8)
            let completion = dumpCompletion
            dumpCompletion = nil
            dumpDir = nil
            DispatchQueue.global().async {
                let tgz = URL(fileURLWithPath: dir.path + ".tar.gz")
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                p.arguments = ["-czf", tgz.path, "-C", dir.deletingLastPathComponent().path, dir.lastPathComponent]
                do {
                    try p.run()
                    p.waitUntilExit()
                    completion?(p.terminationStatus == 0 ? tgz : dir)
                } catch {
                    completion?(dir)
                }
            }
        }
    }
}
