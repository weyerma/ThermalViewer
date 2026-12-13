import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib

/// Vendor-specific USB control requests to the camera (shutter/FFC).
/// Wire format as used by the vendor's Windows software:
///   Tiny1-B: OUT 0x41, bRequest 0x20, wValue 0x0000, wIndex 0x0345, 1 byte 0x00
///   Tiny1-C: OUT 0x41, bRequest 0x45, wValue 0x0078, wIndex 0x1d00, 8-byte command
///            shutter_sta_set(1) = 0c 41 01 00 00 00 00 00
///            ooc_b_update(0)    = 0d c1 00 00 00 00 00 00
enum UVCControlError: LocalizedError {
    case notFound
    case failed(Int32)

    var errorDescription: String? {
        switch self {
        case .notFound: return tr("USB device not found", "USB-Geraet nicht gefunden")
        case .failed(let kr): return String(format: tr("USB request failed (0x%08x)", "USB-Request fehlgeschlagen (0x%08x)"), UInt32(bitPattern: kr))
        }
    }
}

enum CameraProtocol: String, CaseIterable, Identifiable {
    case auto, tiny1b, tiny1c
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return tr("Automatic", "Automatisch")
        case .tiny1b: return "Tiny1-B (CA09B)"
        case .tiny1c: return "Tiny1-C / P2 (CA09D)"
        }
    }
}

final class UVCVendorControl {
    let vendorID: Int
    let productID: Int

    init(vendorID: Int, productID: Int) {
        self.vendorID = vendorID
        self.productID = productID
    }

    /// AVCaptureDevice.modelID of a UVC camera looks like this: "UVC Camera VendorID_3034 ProductID_14593"
    static func parseIDs(modelID: String) -> (vid: Int, pid: Int)? {
        func num(after key: String) -> Int? {
            guard let r = modelID.range(of: key) else { return nil }
            let digits = modelID[r.upperBound...].prefix { $0.isNumber }
            return Int(digits)
        }
        guard let v = num(after: "VendorID_"), let p = num(after: "ProductID_") else { return nil }
        return (v, p)
    }

    // MARK: Commands

    func shutter(protocol proto: CameraProtocol) throws {
        switch proto {
        case .tiny1b, .auto:
            try controlOut(requestType: 0x41, request: 0x20, value: 0x0000, index: 0x0345, data: [0x00])
        case .tiny1c:
            try controlOut(requestType: 0x41, request: 0x45, value: 0x0078, index: 0x1d00,
                           data: [0x0c, 0x41, 0x01, 0, 0, 0, 0, 0])
            usleep(150_000)
            try controlOut(requestType: 0x41, request: 0x45, value: 0x0078, index: 0x1d00,
                           data: [0x0d, 0xc1, 0x00, 0, 0, 0, 0, 0])
        }
    }

    // MARK: IOKit

    private static func uuid(_ b: [UInt8]) -> CFUUID {
        CFUUIDGetConstantUUIDWithBytes(nil, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                                       b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])
    }

    private static let cfPlugInInterfaceID = uuid([0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
                                                   0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F])
    private static let interfaceUserClientTypeID = uuid([0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xD4,
                                                         0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61])
    private static let interfaceInterfaceID = uuid([0x73, 0xc9, 0x7a, 0xe8, 0x9e, 0xf3, 0x11, 0xD4,
                                                    0xb1, 0xd0, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61])
    private static let deviceUserClientTypeID = uuid([0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xD4,
                                                      0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61])
    private static let deviceInterfaceID = uuid([0x5c, 0x81, 0x87, 0xd0, 0x9e, 0xf3, 0x11, 0xD4,
                                                 0x8b, 0x45, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61])

    private func intProp(_ s: io_service_t, _ key: String) -> Int? {
        guard let cf = IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        else { return nil }
        return (cf as? NSNumber)?.intValue
    }

    private func services(className: String, filter: (io_service_t) -> Bool) -> [io_service_t] {
        var out: [io_service_t] = []
        var iter: io_iterator_t = 0
        guard let matching = IOServiceMatching(className) else { return [] }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var s = IOIteratorNext(iter)
        while s != 0 {
            if filter(s) { out.append(s) } else { IOObjectRelease(s) }
            s = IOIteratorNext(iter)
        }
        return out
    }

    func controlOut(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, data: [UInt8]) throws {
        var lastErr: Int32 = 0
        var found = false

        // 1) Via the VideoControl interface (class 14 / subclass 1) – needs no exclusive open
        let intfs = services(className: "IOUSBHostInterface") { s in
            intProp(s, "idVendor") == vendorID && intProp(s, "idProduct") == productID &&
            intProp(s, "bInterfaceClass") == 14 && intProp(s, "bInterfaceSubClass") == 1
        }
        defer { intfs.forEach { IOObjectRelease($0) } }
        for svc in intfs {
            found = true
            let kr = interfaceRequest(svc, requestType, request, value, index, data)
            if kr == KERN_SUCCESS { return }
            lastErr = kr
        }

        // 2) Fallback: via the device (default control pipe)
        let devs = services(className: "IOUSBHostDevice") { s in
            intProp(s, "idVendor") == vendorID && intProp(s, "idProduct") == productID
        }
        defer { devs.forEach { IOObjectRelease($0) } }
        for svc in devs {
            found = true
            let kr = deviceRequest(svc, requestType, request, value, index, data)
            if kr == KERN_SUCCESS { return }
            lastErr = kr
        }
        throw found ? UVCControlError.failed(lastErr) : UVCControlError.notFound
    }

    private func makeRequest(_ t: UInt8, _ r: UInt8, _ v: UInt16, _ i: UInt16) -> IOUSBDevRequest {
        var req = IOUSBDevRequest()
        req.bmRequestType = t
        req.bRequest = r
        req.wValue = v
        req.wIndex = i
        return req
    }

    private func interfaceRequest(_ svc: io_service_t, _ t: UInt8, _ r: UInt8, _ v: UInt16, _ i: UInt16, _ data: [UInt8]) -> Int32 {
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let kr = IOCreatePlugInInterfaceForService(svc, Self.interfaceUserClientTypeID, Self.cfPlugInInterfaceID, &plugIn, &score)
        guard kr == KERN_SUCCESS, let plugIn = plugIn, let pi = plugIn.pointee?.pointee else { return kr == KERN_SUCCESS ? -1 : kr }
        defer { _ = pi.Release(plugIn) }

        var raw: UnsafeMutableRawPointer?
        let hr = pi.QueryInterface(plugIn, CFUUIDGetUUIDBytes(Self.interfaceInterfaceID), &raw)
        guard hr == 0, let raw = raw else { return hr == 0 ? -1 : hr }
        let intf = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBInterfaceInterface>?.self)
        guard let vt = intf.pointee?.pointee else { return -1 }
        defer { _ = vt.Release(intf) }

        var req = makeRequest(t, r, v, i)
        var buf = data
        return buf.withUnsafeMutableBytes { bp -> Int32 in
            req.pData = bp.baseAddress
            req.wLength = UInt16(bp.count)
            return vt.ControlRequest(intf, 0, &req)
        }
    }

    private func deviceRequest(_ svc: io_service_t, _ t: UInt8, _ r: UInt8, _ v: UInt16, _ i: UInt16, _ data: [UInt8]) -> Int32 {
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let kr = IOCreatePlugInInterfaceForService(svc, Self.deviceUserClientTypeID, Self.cfPlugInInterfaceID, &plugIn, &score)
        guard kr == KERN_SUCCESS, let plugIn = plugIn, let pi = plugIn.pointee?.pointee else { return kr == KERN_SUCCESS ? -1 : kr }
        defer { _ = pi.Release(plugIn) }

        var raw: UnsafeMutableRawPointer?
        let hr = pi.QueryInterface(plugIn, CFUUIDGetUUIDBytes(Self.deviceInterfaceID), &raw)
        guard hr == 0, let raw = raw else { return hr == 0 ? -1 : hr }
        let dev = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface>?.self)
        guard let vt = dev.pointee?.pointee else { return -1 }
        defer { _ = vt.Release(dev) }

        var buf = data
        func send() -> Int32 {
            var req = makeRequest(t, r, v, i)
            return buf.withUnsafeMutableBytes { bp -> Int32 in
                req.pData = bp.baseAddress
                req.wLength = UInt16(bp.count)
                return vt.DeviceRequest(dev, &req)
            }
        }
        var res = send()
        if res != KERN_SUCCESS {
            // Some systems require an opened device
            if vt.USBDeviceOpen(dev) == KERN_SUCCESS {
                res = send()
                _ = vt.USBDeviceClose(dev)
            }
        }
        return res
    }
}
