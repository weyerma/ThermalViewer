import Foundation
import AVFoundation
import AppKit
import SwiftUI

struct CameraInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let modelID: String
}

final class AppModel: ObservableObject {
    // Camera / status
    @Published var cameras: [CameraInfo] = []
    @Published var selectedCameraID: String? {
        didSet { if oldValue != selectedCameraID { startSelectedCamera() } }
    }
    @Published var status = tr("Starting…", "Starte…")
    @Published var formatInfo = ""
    @Published var frame: FrameOutput?
    @Published var info = PipelineInfo()
    @Published var lastMessage = ""

    // Settings (persisted)
    @Published var paletteIndex: Int { didSet { push(); save("paletteIndex", paletteIndex) } }
    @Published var source: DisplaySource { didSet { push(); save("source", source.rawValue) } }
    @Published var autoRange: Bool { didSet { push(); save("autoRange", autoRange) } }
    @Published var manualLo: Double { didSet { push(); save("manualLo", manualLo) } }
    @Published var manualHi: Double { didSet { push(); save("manualHi", manualHi) } }
    @Published var rotation: Int { didSet { push(); save("rotation", rotation) } }
    @Published var flipH: Bool { didSet { push(); save("flipH", flipH) } }
    @Published var flipV: Bool { didSet { push(); save("flipV", flipV) } }
    @Published var emissivity: Double { didSet { push(); save("emissivity", emissivity) } }
    @Published var cameraEmissivity: Double { didSet { push(); save("cameraEmissivity", cameraEmissivity) } }
    @Published var reflectedTemp: Double { didSet { push(); save("reflectedTemp", reflectedTemp) } }
    @Published var offset: Double { didSet { push(); save("offset", offset) } }
    @Published var decodeMode: DecodeMode { didSet { push(); save("decodeMode", decodeMode.rawValue) } }
    @Published var cameraProtocol: CameraProtocol { didSet { save("cameraProtocol", cameraProtocol.rawValue) } }
    @Published var smoothing: Bool { didSet { save("smoothing", smoothing) } }
    @Published var showMarkers: Bool { didSet { save("showMarkers", showMarkers) } }

    let pipeline = CameraPipeline()
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "thermalviewer.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private var currentInput: AVCaptureDeviceInput?
    private var observers: [NSObjectProtocol] = []

    init() {
        let d = UserDefaults.standard
        func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) == nil ? def : d.integer(forKey: k) }
        paletteIndex = int("paletteIndex", 0)
        source = DisplaySource(rawValue: d.string(forKey: "source") ?? "") ?? .temperature
        autoRange = bool("autoRange", true)
        manualLo = dbl("manualLo", 20)
        manualHi = dbl("manualHi", 40)
        rotation = int("rotation", 0)
        flipH = bool("flipH", false)
        flipV = bool("flipV", false)
        emissivity = dbl("emissivity", 0.95)
        cameraEmissivity = dbl("cameraEmissivity", 0.95)
        reflectedTemp = dbl("reflectedTemp", 25)
        offset = dbl("offset", 0)
        decodeMode = DecodeMode(rawValue: d.string(forKey: "decodeMode") ?? "") ?? .auto
        cameraProtocol = CameraProtocol(rawValue: d.string(forKey: "cameraProtocol") ?? "") ?? .auto
        smoothing = bool("smoothing", true)
        showMarkers = bool("showMarkers", true)

        push()
        pipeline.onFrame = { [weak self] out, info in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.frame = out
                self.info = info
                self.pipeline.uiConsumed()
            }
        }

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshCameras()
        })
        observers.append(nc.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshCameras()
        })
        requestAccessAndStart()
    }

    private func save(_ key: String, _ value: Any) {
        UserDefaults.standard.set(value, forKey: key)
    }

    private func push() {
        var s = ProcessingSettings()
        s.paletteIndex = paletteIndex
        s.source = source
        s.autoRange = autoRange
        s.manualLo = Float(manualLo)
        s.manualHi = Float(manualHi)
        s.rotation = rotation
        s.flipH = flipH
        s.flipV = flipV
        s.emissivity = Float(emissivity)
        s.cameraEmissivity = Float(cameraEmissivity)
        s.reflectedTemp = Float(reflectedTemp)
        s.offset = Float(offset)
        s.decodeMode = decodeMode
        pipeline.settings = s
    }

    // MARK: Camera

    private func requestAccessAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            refreshCameras()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    if ok { self.refreshCameras() } else { self.status = tr("Camera access not allowed", "Kein Kamerazugriff erlaubt") }
                }
            }
        default:
            status = tr("Camera access denied – System Settings › Privacy & Security › Camera", "Kamerazugriff verweigert – Systemeinstellungen › Datenschutz › Kamera")
        }
    }

    func refreshCameras() {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.external, .builtInWideAngleCamera]
        } else {
            types = [.externalUnknown, .builtInWideAngleCamera]
        }
        let ds = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        let devs = ds.devices
        cameras = devs.map { CameraInfo(id: $0.uniqueID, name: $0.localizedName, modelID: $0.modelID) }

        if let sel = selectedCameraID, cameras.contains(where: { $0.id == sel }) {
            return
        }
        // Prefer a device with a thermal format (height = 1.5 x width) or the Realtek/InfiRay VID 0x0BDA
        let best = devs.first(where: { Self.thermalFormat(of: $0) != nil })
            ?? devs.first(where: { $0.modelID.contains("VendorID_3034") })
            ?? devs.first
        if let b = best {
            selectedCameraID = b.uniqueID
        } else {
            status = tr("No camera found", "Keine Kamera gefunden")
            frame = nil
        }
    }

    /// Finds the format with image + temperature part (e.g. 256x384).
    /// Ranking: exact 2x(4:3) layout, uncompressed YUYV, then frame rate.
    static func thermalFormat(of dev: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func rank(_ f: AVCaptureDevice.Format) -> (Int, Int, Int, Double)? {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let w = Int(d.width), h = Int(d.height)
            guard w >= 64, h > w, FrameLayout(width: w, height: h).hasTemp else { return nil }
            let exact = (h * 2 == w * 3) ? 1 : 0
            let st = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            let pf = st == kCVPixelFormatType_422YpCbCr8_yuvs ? 2 : (st == kCVPixelFormatType_422YpCbCr8 ? 1 : 0)
            let fps = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            return (pf > 0 ? 1 : 0, exact, pf, fps)
        }
        var best: (AVCaptureDevice.Format, (Int, Int, Int, Double))?
        for f in dev.formats {
            guard let r = rank(f) else { continue }
            if let b = best {
                if r > b.1 { best = (f, r) }
            } else {
                best = (f, r)
            }
        }
        return best?.0
    }

    static func applyFormat(_ fmt: AVCaptureDevice.Format, to dev: AVCaptureDevice) -> String? {
        do {
            try dev.lockForConfiguration()
            dev.activeFormat = fmt
            if let r = fmt.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
                dev.activeVideoMinFrameDuration = r.minFrameDuration
            }
            dev.unlockForConfiguration()
            return nil
        } catch {
            return tr("Could not set format: ", "Format konnte nicht gesetzt werden: ") + error.localizedDescription
        }
    }

    static func describeFormats(_ dev: AVCaptureDevice) -> String {
        dev.formats.map { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let st = fourCCString(CMFormatDescriptionGetMediaSubType(f.formatDescription))
            let fps = f.videoSupportedFrameRateRanges.map { String(format: "%.0f", $0.maxFrameRate) }.joined(separator: "/")
            return "\(d.width)x\(d.height) \(st) \(fps)fps"
        }.joined(separator: "\n")
    }

    private func startSelectedCamera() {
        guard let id = selectedCameraID, let dev = AVCaptureDevice(uniqueID: id) else { return }
        status = tr("Connecting \(dev.localizedName)…", "Verbinde \(dev.localizedName)…")
        frame = nil
        pipeline.redetect()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            var msg = ""
            var fmtText = ""
            self.session.beginConfiguration()
            if let ci = self.currentInput {
                self.session.removeInput(ci)
                self.currentInput = nil
            }
            do {
                let input = try AVCaptureDeviceInput(device: dev)
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.currentInput = input
                } else {
                    msg = tr("Camera cannot be used", "Kamera kann nicht verwendet werden")
                }
            } catch {
                msg = tr("Error: ", "Fehler: ") + error.localizedDescription
            }

            if !self.session.outputs.contains(self.videoOutput) {
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.setSampleBufferDelegate(self.pipeline, queue: self.pipeline.queue)
                if self.session.canAddOutput(self.videoOutput) { self.session.addOutput(self.videoOutput) }
            }

            var wantedPF: OSType = kCVPixelFormatType_422YpCbCr8_yuvs
            var dims: CMVideoDimensions?
            let fmt = Self.thermalFormat(of: dev)
            if let fmt = fmt {
                if let e = Self.applyFormat(fmt, to: dev) { msg = e }
                let st = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
                if st == kCVPixelFormatType_422YpCbCr8_yuvs || st == kCVPixelFormatType_422YpCbCr8 {
                    wantedPF = st
                }
                let d = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
                dims = d
                fmtText = "\(d.width)x\(d.height) \(fourCCString(st))"
            } else {
                fmtText = tr("No thermal format (image+temperature) found", "Kein Thermal-Format (Bild+Temperatur) gefunden")
            }
            let avail = self.videoOutput.availableVideoPixelFormatTypes
            if !avail.isEmpty && !avail.contains(wantedPF) {
                if avail.contains(kCVPixelFormatType_422YpCbCr8_yuvs) { wantedPF = kCVPixelFormatType_422YpCbCr8_yuvs }
                else if avail.contains(kCVPixelFormatType_422YpCbCr8) { wantedPF = kCVPixelFormatType_422YpCbCr8 }
            }
            var vs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: wantedPF]
            if let d = dims {
                // force the native size – any scaling would destroy the temperature data
                vs[kCVPixelBufferWidthKey as String] = Int(d.width)
                vs[kCVPixelBufferHeightKey as String] = Int(d.height)
            }
            self.videoOutput.videoSettings = vs
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
            // The session preset may override the format on start -> set it again
            if let fmt = fmt, dev.activeFormat != fmt {
                if let e = Self.applyFormat(fmt, to: dev) { msg = e }
            }

            DispatchQueue.main.async {
                self.status = msg.isEmpty ? tr("Connected: ", "Verbunden: ") + dev.localizedName : msg
                self.formatInfo = fmtText + tr(" → output ", " → Ausgabe ") + fourCCString(wantedPF)
            }
        }
    }

    func reconnect() {
        let id = selectedCameraID
        selectedCameraID = nil
        selectedCameraID = id
    }

    func redetect() {
        pipeline.redetect()
    }

    // MARK: Actions

    private var selectedDevice: AVCaptureDevice? {
        selectedCameraID.flatMap { AVCaptureDevice(uniqueID: $0) }
    }

    var effectiveProtocol: CameraProtocol {
        if cameraProtocol != .auto { return cameraProtocol }
        if let d = info.divisor { return d == 16 ? .tiny1b : .tiny1c }
        return .tiny1b
    }

    func triggerShutter() {
        guard let dev = selectedDevice, let ids = UVCVendorControl.parseIDs(modelID: dev.modelID) else {
            lastMessage = tr("Shutter: VID/PID unknown", "Shutter: VID/PID unbekannt")
            return
        }
        let proto = effectiveProtocol
        lastMessage = "Shutter (\(proto.title))…"
        DispatchQueue.global(qos: .userInitiated).async {
            let ctl = UVCVendorControl(vendorID: ids.vid, productID: ids.pid)
            let text: String
            do {
                try ctl.shutter(protocol: proto)
                text = tr("Shutter triggered (", "Shutter ausgeloest (") + proto.title + ")"
            } catch {
                text = tr("Shutter failed: ", "Shutter fehlgeschlagen: ") + error.localizedDescription
            }
            DispatchQueue.main.async { self.lastMessage = text }
        }
    }

    func dumpRawFrames() {
        guard let dev = selectedDevice else { return }
        var meta = "[device]\nname=\(dev.localizedName)\nmodelID=\(dev.modelID)\nuniqueID=\(dev.uniqueID)\n"
        meta += "active_format=\(formatInfo)\n\n[formats]\n\(Self.describeFormats(dev))\n"
        meta += "\n[macos]\n\(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        lastMessage = tr("Writing 10 raw frames…", "Schreibe 10 Rohframes…")
        pipeline.startDump(frames: 10, meta: meta) { url in
            DispatchQueue.main.async {
                if let url = url {
                    self.lastMessage = "Dump: \(url.path)"
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    self.lastMessage = tr("Dump failed", "Dump fehlgeschlagen")
                }
            }
        }
    }

    @MainActor
    func snapshot() {
        guard let f = frame else { return }
        let dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ThermalViewer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let base = "thermal_\(df.string(from: Date()))"

        let view = SnapshotView(frame: f, palette: Palettes.palette(paletteIndex).rgb,
                                smoothing: smoothing, showMarkers: showMarkers)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        var saved: [URL] = []
        if let cg = renderer.cgImage {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let png = rep.representation(using: .png, properties: [:]) {
                let url = dir.appendingPathComponent(base + ".png")
                if (try? png.write(to: url)) != nil { saved.append(url) }
            }
        }
        if !f.temps.isEmpty {
            var csv = ""
            csv.reserveCapacity(f.temps.count * 7)
            for y in 0..<f.height {
                var row: [String] = []
                row.reserveCapacity(f.width)
                for x in 0..<f.width { row.append(String(format: "%.2f", f.temps[y * f.width + x])) }
                csv += row.joined(separator: ";") + "\n"
            }
            let url = dir.appendingPathComponent(base + ".csv")
            if (try? csv.write(to: url, atomically: true, encoding: .utf8)) != nil { saved.append(url) }
        }
        lastMessage = saved.isEmpty ? tr("Snapshot failed", "Snapshot fehlgeschlagen") : tr("Saved: ", "Gespeichert: ") + "\(dir.path)/\(base).*"
        if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
    }
}
