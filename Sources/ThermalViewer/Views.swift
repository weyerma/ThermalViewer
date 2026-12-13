import SwiftUI
import AppKit

func fmtT(_ t: Float?) -> String {
    guard let t = t, t.isFinite else { return "–" }
    return String(format: "%.1f °C", t)
}

// MARK: - Main window

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color.black
                if let f = model.frame {
                    HStack(spacing: 12) {
                        ThermalDisplay(frame: f, smoothing: model.smoothing, showMarkers: model.showMarkers)
                        ColorBarView(palette: Palettes.palette(model.paletteIndex).rgb, lo: f.lo, hi: f.hi,
                                     hasTemp: !f.temps.isEmpty)
                            .frame(width: 70)
                    }
                    .padding(12)
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text(model.status).foregroundColor(.gray)
                    }
                }
            }
            .frame(minWidth: 560, minHeight: 420)

            Divider()
            SidebarView(model: model)
                .frame(width: 300)
        }
    }
}

// MARK: - Thermal image with overlays

struct ThermalDisplay: View {
    let frame: FrameOutput
    let smoothing: Bool
    let showMarkers: Bool
    let interactive: Bool

    @State private var hover: CGPoint?

    init(frame: FrameOutput, smoothing: Bool, showMarkers: Bool, interactive: Bool = true) {
        self.frame = frame
        self.smoothing = smoothing
        self.showMarkers = showMarkers
        self.interactive = interactive
    }

    var body: some View {
        GeometryReader { geo in
            let size = fitted(geo.size)
            ZStack(alignment: .topLeading) {
                Image(decorative: frame.image, scale: 1)
                    .resizable()
                    .interpolation(smoothing ? .high : .none)
                    .frame(width: size.width, height: size.height)
                Canvas { ctx, sz in
                    drawOverlays(ctx: ctx, size: sz)
                }
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard interactive else { return }
                switch phase {
                case .active(let p): hover = p
                case .ended: hover = nil
                }
            }
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private func fitted(_ s: CGSize) -> CGSize {
        let aw = CGFloat(frame.width), ah = CGFloat(frame.height)
        guard aw > 0, ah > 0, s.width > 0, s.height > 0 else { return .zero }
        let k = min(s.width / aw, s.height / ah)
        return CGSize(width: aw * k, height: ah * k)
    }

    private func viewPoint(_ idx: Int, _ sz: CGSize) -> CGPoint {
        let x = idx % frame.width, y = idx / frame.width
        return CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(frame.width) * sz.width,
                       y: (CGFloat(y) + 0.5) / CGFloat(frame.height) * sz.height)
    }

    private func tempAt(_ p: CGPoint, _ sz: CGSize) -> Float? {
        guard !frame.temps.isEmpty, sz.width > 0, sz.height > 0 else { return nil }
        let x = Int(p.x / sz.width * CGFloat(frame.width))
        let y = Int(p.y / sz.height * CGFloat(frame.height))
        guard x >= 0, y >= 0, x < frame.width, y < frame.height else { return nil }
        return frame.temps[y * frame.width + x]
    }

    private func label(_ ctx: GraphicsContext, _ text: String, at p: CGPoint, sz: CGSize, color: Color) {
        let t = Text(text).font(.system(size: 12, weight: .bold, design: .monospaced))
        // Align the label inwards so it isn't clipped at the edge
        let right = p.x > sz.width - 90
        let below = p.y < 22
        let anchor: UnitPoint = right ? (below ? .topTrailing : .bottomTrailing) : (below ? .topLeading : .bottomLeading)
        let off = CGPoint(x: p.x + (right ? -8 : 8), y: p.y + (below ? 8 : -8))
        ctx.draw(t.foregroundColor(.black), at: CGPoint(x: off.x + 1, y: off.y + 1), anchor: anchor)
        ctx.draw(t.foregroundColor(color), at: off, anchor: anchor)
    }

    private func cross(_ ctx: GraphicsContext, at p: CGPoint, r: CGFloat, color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: p.x - r, y: p.y)); path.addLine(to: CGPoint(x: p.x + r, y: p.y))
        path.move(to: CGPoint(x: p.x, y: p.y - r)); path.addLine(to: CGPoint(x: p.x, y: p.y + r))
        ctx.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 3)
        ctx.stroke(path, with: .color(color), lineWidth: 1.5)
    }

    private func drawOverlays(ctx: GraphicsContext, size sz: CGSize) {
        guard let st = frame.stats else { return }
        if showMarkers {
            let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
            cross(ctx, at: c, r: 10, color: .white)
            label(ctx, fmtT(st.centerT), at: c, sz: sz, color: .white)

            let pmax = viewPoint(st.maxIdx, sz)
            cross(ctx, at: pmax, r: 7, color: .red)
            label(ctx, "▲ " + fmtT(st.maxT), at: pmax, sz: sz, color: .red)

            let pmin = viewPoint(st.minIdx, sz)
            cross(ctx, at: pmin, r: 7, color: Color(red: 0.3, green: 0.6, blue: 1))
            label(ctx, "▼ " + fmtT(st.minT), at: pmin, sz: sz, color: Color(red: 0.4, green: 0.7, blue: 1))
        }
        if let h = hover, let t = tempAt(h, sz) {
            cross(ctx, at: h, r: 6, color: .green)
            label(ctx, fmtT(t), at: h, sz: sz, color: .green)
        }
    }
}

// MARK: - Colour bar

struct ColorBarView: View {
    let palette: [UInt8]
    let lo: Float
    let hi: Float
    let hasTemp: Bool

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 4) {
                if let img = ColorMapper.colorBar(palette: palette) {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: geo.size.height)
                        .overlay(Rectangle().stroke(Color.gray.opacity(0.6), lineWidth: 1))
                }
                if hasTemp {
                    ZStack(alignment: .topLeading) {
                        ForEach(0..<5, id: \.self) { i in
                            let f = CGFloat(i) / 4
                            let t = hi - (hi - lo) * Float(f)
                            Text(String(format: "%.1f", t))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.white)
                                .position(x: 24, y: min(max(f * geo.size.height, 8), geo.size.height - 8))
                        }
                    }
                    .frame(width: 50, height: geo.size.height)
                }
            }
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section(tr("Camera", "Kamera")) {
                Picker(tr("Device", "Geraet"), selection: $model.selectedCameraID) {
                    ForEach(model.cameras) { c in
                        Text(c.name).tag(Optional(c.id))
                    }
                }
                HStack {
                    Button(tr("Reconnect", "Neu verbinden")) { model.reconnect() }
                    Button(tr("Refresh List", "Liste aktualisieren")) { model.refreshCameras() }
                }
                Text(model.status).font(.caption).foregroundColor(.secondary)
                if !model.formatInfo.isEmpty {
                    Text(model.formatInfo).font(.caption).foregroundColor(.secondary)
                }
                Text("\(model.info.rawWidth)x\(model.info.rawHeight) \(model.info.pixelFormat) · \(String(format: "%.1f", model.info.fps)) fps")
                    .font(.caption).foregroundColor(.secondary)
                Text(model.info.decodeStatus).font(.caption).foregroundColor(.secondary)
            }

            Section(tr("Readings", "Messwerte")) {
                let st = model.frame?.stats
                LabeledContent(tr("Maximum", "Maximum"), value: fmtT(st?.maxT))
                LabeledContent(tr("Minimum", "Minimum"), value: fmtT(st?.minT))
                LabeledContent(tr("Center", "Zentrum"), value: fmtT(st?.centerT))
                LabeledContent(tr("Average", "Mittelwert"), value: fmtT(st?.meanT))
            }

            Section(tr("Display", "Darstellung")) {
                Picker(tr("Palette", "Palette"), selection: $model.paletteIndex) {
                    ForEach(Palettes.all) { p in Text(p.name).tag(p.id) }
                }
                Picker(tr("Source", "Quelle"), selection: $model.source) {
                    ForEach(DisplaySource.allCases) { s in Text(s.title).tag(s) }
                }
                Toggle(tr("Interpolation", "Interpolation"), isOn: $model.smoothing)
                Toggle(tr("Markers (Max/Min/Center)", "Marker (Max/Min/Zentrum)"), isOn: $model.showMarkers)
                Picker(tr("Rotation", "Drehung"), selection: $model.rotation) {
                    Text("0°").tag(0); Text("90°").tag(90); Text("180°").tag(180); Text("270°").tag(270)
                }
                Toggle(tr("Flip horizontally", "Horizontal spiegeln"), isOn: $model.flipH)
                Toggle(tr("Flip vertically", "Vertikal spiegeln"), isOn: $model.flipV)
            }

            Section(tr("Temperature Range", "Temperaturbereich")) {
                Toggle(tr("Automatic", "Automatisch"), isOn: $model.autoRange)
                if !model.autoRange {
                    LabeledContent(tr("Min °C", "Min °C")) {
                        TextField("", value: $model.manualLo, format: .number.precision(.fractionLength(1)))
                            .frame(width: 70)
                    }
                    LabeledContent(tr("Max °C", "Max °C")) {
                        TextField("", value: $model.manualHi, format: .number.precision(.fractionLength(1)))
                            .frame(width: 70)
                    }
                    Button(tr("Use Current Range", "Aktuellen Bereich uebernehmen")) {
                        if let f = model.frame { model.manualLo = Double(f.lo); model.manualHi = Double(f.hi) }
                    }
                }
            }

            Section(tr("Correction", "Korrektur")) {
                VStack(alignment: .leading) {
                    Text(tr("Emissivity ε: ", "Emissivitaet ε: ") + String(format: "%.2f", model.emissivity))
                    Slider(value: $model.emissivity, in: 0.10...1.0, step: 0.01)
                }
                LabeledContent(tr("Reflected temp. °C", "Reflektierte Temp. °C")) {
                    TextField("", value: $model.reflectedTemp, format: .number.precision(.fractionLength(1)))
                        .frame(width: 70)
                }
                LabeledContent(tr("Offset °C", "Offset °C")) {
                    TextField("", value: $model.offset, format: .number.precision(.fractionLength(1)))
                        .frame(width: 70)
                }
            }

            Section(tr("Actions", "Aktionen")) {
                Button(tr("Snapshot (PNG + CSV)  ⌘S", "Snapshot (PNG + CSV)  ⌘S")) { model.snapshot() }
                Button(tr("Shutter / Calibration (FFC)  ⌘K", "Shutter / Kalibrierung (FFC)  ⌘K")) { model.triggerShutter() }
                Button(tr("Raw Data Dump (10 frames → /tmp)", "Rohdaten-Dump (10 Frames → /tmp)")) { model.dumpRawFrames() }
                if !model.lastMessage.isEmpty {
                    Text(model.lastMessage).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                }
            }

            Section(tr("Advanced", "Erweitert")) {
                Picker(tr("Decoding", "Dekodierung"), selection: $model.decodeMode) {
                    ForEach(DecodeMode.allCases) { m in Text(m.title).tag(m) }
                }
                Button(tr("Re-detect Format", "Format neu erkennen")) { model.redetect() }
                Picker(tr("Shutter protocol", "Shutter-Protokoll"), selection: $model.cameraProtocol) {
                    ForEach(CameraProtocol.allCases) { p in Text(p.title).tag(p) }
                }
                VStack(alignment: .leading) {
                    Text(tr("Camera ε (reference): ", "Kamera-ε (Referenz): ") + String(format: "%.2f", model.cameraEmissivity))
                    Slider(value: $model.cameraEmissivity, in: 0.10...1.0, step: 0.01)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Snapshot view (for ImageRenderer)

struct SnapshotView: View {
    let frame: FrameOutput
    let palette: [UInt8]
    let smoothing: Bool
    let showMarkers: Bool

    var body: some View {
        let scale: CGFloat = 3
        let w = CGFloat(frame.width) * scale, h = CGFloat(frame.height) * scale
        HStack(spacing: 10) {
            ThermalDisplay(frame: frame, smoothing: smoothing, showMarkers: showMarkers, interactive: false)
                .frame(width: w, height: h)
            ColorBarView(palette: palette, lo: frame.lo, hi: frame.hi, hasTemp: !frame.temps.isEmpty)
                .frame(width: 70, height: h)
        }
        .padding(10)
        .background(Color.black)
    }
}
