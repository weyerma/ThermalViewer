import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // When started without an .app bundle (swift run): still behave like a regular windowed app
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ThermalViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Thermal Viewer") {
            ContentView(model: model)
        }
        .defaultSize(width: 1100, height: 680)
        .commands {
            ThermalCommands(model: model)
        }
    }
}

/// Separate Commands type: only this way does SwiftUI observe the model and update checkmarks/selection in the menus.
struct ThermalCommands: Commands {
    @ObservedObject var model: AppModel

    private func choice(_ title: String, _ selected: Bool, _ action: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { selected }, set: { if $0 { action() } }))
    }

    private func stepPalette(_ d: Int) {
        let n = Palettes.all.count
        guard n > 0 else { return }
        model.paletteIndex = ((model.paletteIndex + d) % n + n) % n
    }

    private func toggleFullScreen() {
        (NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }))?.toggleFullScreen(nil)
    }

    var body: some Commands {
        // Replace the default toolbar/sidebar items (no function here) with our own
        CommandGroup(replacing: .toolbar) {
            Menu(tr("Palette", "Palette")) {
                ForEach(Palettes.all) { p in
                    choice(p.name, model.paletteIndex == p.id) { model.paletteIndex = p.id }
                }
            }
            Button(tr("Next Palette", "Naechste Palette")) { stepPalette(+1) }
                .keyboardShortcut("]", modifiers: [.command])
            Button(tr("Previous Palette", "Vorherige Palette")) { stepPalette(-1) }
                .keyboardShortcut("[", modifiers: [.command])
            Divider()
            Menu(tr("Source", "Quelle")) {
                ForEach(DisplaySource.allCases) { s in
                    choice(s.title, model.source == s) { model.source = s }
                }
            }
            Toggle(tr("Interpolation", "Interpolation"), isOn: $model.smoothing)
                .keyboardShortcut("i", modifiers: [.command])
            Toggle(tr("Markers (Max/Min/Center)", "Marker (Max/Min/Zentrum)"), isOn: $model.showMarkers)
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Toggle(tr("Automatic Temperature Range", "Temperaturbereich automatisch"), isOn: $model.autoRange)
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
            Button(tr("Rotate 90°", "Um 90° drehen")) { model.rotation = (model.rotation + 90) % 360 }
                .keyboardShortcut("r", modifiers: [.command])
            Toggle(tr("Flip Horizontally", "Horizontal spiegeln"), isOn: $model.flipH)
            Toggle(tr("Flip Vertically", "Vertikal spiegeln"), isOn: $model.flipV)
            Divider()
            Button(tr("Toggle Full Screen", "Vollbild ein/aus")) { toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.command])
        }
        CommandGroup(replacing: .sidebar) { }

        CommandMenu(tr("Camera", "Kamera")) {
            Button(tr("Snapshot (PNG + CSV)", "Snapshot (PNG + CSV)")) { model.snapshot() }
                .keyboardShortcut("s", modifiers: [.command])
            Button(tr("Shutter / Calibration (FFC)", "Shutter / Kalibrierung (FFC)")) { model.triggerShutter() }
                .keyboardShortcut("k", modifiers: [.command])
            Divider()
            Button(tr("Reconnect", "Neu verbinden")) { model.reconnect() }
            Button(tr("Re-detect Format", "Format neu erkennen")) { model.redetect() }
            Button(tr("Raw Data Dump (10 Frames)", "Rohdaten-Dump (10 Frames)")) { model.dumpRawFrames() }
        }
    }
}
