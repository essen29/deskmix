import CoreGraphics
import Foundation
import IOKit

// MARK: - Private IOAVService API (Apple Silicon). Keep these declarations in this file only.

typealias IOAVService = CFTypeRef

@_silgen_name("IOAVServiceCreateWithService")
func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<IOAVService>?

@_silgen_name("IOAVServiceReadI2C")
func IOAVServiceReadI2C(_ service: IOAVService, _ chipAddress: UInt32, _ offset: UInt32,
                        _ outputBuffer: UnsafeMutableRawPointer, _ outputBufferSize: UInt32) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
func IOAVServiceWriteI2C(_ service: IOAVService, _ chipAddress: UInt32, _ dataAddress: UInt32,
                         _ inputBuffer: UnsafeMutableRawPointer, _ inputBufferSize: UInt32) -> IOReturn

// MARK: - VCP codes

enum VCP: UInt8 {
    case brightness = 0x10
    case contrast = 0x12
    case input = 0x60
    case volume = 0x62
    case mute = 0x8D
}

// MARK: - DDC service

final class DDCService {
    private let service: IOAVService
    private let lock = NSLock()
    private static let chipAddress: UInt32 = 0x37
    private static let dataAddress: UInt32 = 0x51

    init(service: IOAVService) {
        self.service = service
    }

    /// Set VCP feature. Blocking (~20-40 ms) - never call on the main thread.
    @discardableResult
    func write(_ vcp: UInt8, value: UInt16) -> Bool {
        var packet: [UInt8] = [0x84, 0x03, vcp, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        var chk: UInt8 = 0x6E ^ 0x51
        for b in packet[0..<5] { chk ^= b }
        packet[5] = chk

        lock.lock(); defer { lock.unlock() }
        var ok = false
        for _ in 0..<2 {
            usleep(10_000)
            if IOAVServiceWriteI2C(service, Self.chipAddress, Self.dataAddress, &packet, UInt32(packet.count)) == KERN_SUCCESS {
                ok = true
            }
        }
        return ok
    }

    /// Get VCP feature. Blocking (up to ~0.5 s) - never call on the main thread.
    func read(_ vcp: UInt8) -> (current: UInt16, max: UInt16)? {
        var packet: [UInt8] = [0x82, 0x01, vcp, 0]
        var chk: UInt8 = 0x6E
        for b in packet[0..<3] { chk ^= b }
        packet[3] = chk

        lock.lock(); defer { lock.unlock() }
        for _ in 0..<4 {
            for _ in 0..<2 {
                usleep(10_000)
                _ = IOAVServiceWriteI2C(service, Self.chipAddress, Self.dataAddress, &packet, UInt32(packet.count))
            }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            if IOAVServiceReadI2C(service, Self.chipAddress, Self.dataAddress, &reply, UInt32(reply.count)) == KERN_SUCCESS,
               reply[2] == 0x02, reply[3] == 0x00, reply[4] == vcp {
                let maxValue = UInt16(reply[6]) << 8 | UInt16(reply[7])
                let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
                return (current, maxValue)
            }
            usleep(20_000)
        }
        return nil
    }
}

// MARK: - Discovery in IORegistry

struct FramebufferInfo {
    var productName: String?
    var vendor: UInt32?
    var product: UInt32?
    var serial: UInt32?
    var edidUUID: String?
}

enum DDCDiscovery {
    struct Match {
        let info: FramebufferInfo
        let service: DDCService
    }

    static func discover() -> [Match] {
        var results: [Match] = []
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }

        var iterator = io_iterator_t()
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else {
            NSLog("[MAC] DDC: cannot iterate IORegistry")
            return []
        }
        defer { IOObjectRelease(iterator) }

        var current = FramebufferInfo()
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(entry) }

            let cls = className(entry)
            if cls == "AppleCLCD2" || cls == "IOMobileFramebufferShim" {
                current = framebufferInfo(entry)
            } else if cls == "DCPAVServiceProxy" {
                guard let location = property(entry, "Location") as? String, location == "External" else { continue }
                if let avService = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                    results.append(Match(info: current, service: DDCService(service: avService)))
                    NSLog("[MAC] DDC: found service for %@", current.productName ?? "?")
                }
            }
        }
        return results
    }

    private static func className(_ entry: io_object_t) -> String {
        guard let cf = IOObjectCopyClass(entry)?.takeRetainedValue() else { return "" }
        return cf as String
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func framebufferInfo(_ entry: io_registry_entry_t) -> FramebufferInfo {
        var info = FramebufferInfo()
        info.edidUUID = property(entry, "EDID UUID") as? String
        if let attrs = property(entry, "DisplayAttributes") as? [String: Any],
           let product = attrs["ProductAttributes"] as? [String: Any] {
            info.productName = product["ProductName"] as? String
            info.vendor = (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value
            info.product = (product["ProductID"] as? NSNumber)?.uint32Value
            info.serial = (product["SerialNumber"] as? NSNumber)?.uint32Value
        }
        return info
    }
}

// MARK: - Native brightness (DisplayServices, private)

/// Displays whose brightness macOS controls itself: built-in panels, Apple Studio Display,
/// Pro Display XDR, LG UltraFine. We change their real backlight through DisplayServices
/// (never gamma), and their brightness keys are left to macOS.
enum NativeBrightness {
    private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    /// Loaded at runtime, so a missing or renamed symbol only disables the feature.
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private static let canChange = symbol("DisplayServicesCanChangeBrightness", as: CanChange.self)
    private static let getBrightness = symbol("DisplayServicesGetBrightness", as: Get.self)
    private static let setBrightness = symbol("DisplayServicesSetBrightness", as: Set.self)

    static func isSupported(_ id: CGDirectDisplayID) -> Bool {
        if CGDisplayIsBuiltin(id) != 0 { return true }
        if let canChange { return canChange(id) }
        return CGDisplayVendorNumber(id) == 0x610  // Apple
    }

    /// 0...1, nil when it cannot be read.
    static func get(_ id: CGDirectDisplayID) -> Double? {
        guard let getBrightness else { return nil }
        var value: Float = 0
        guard getBrightness(id, &value) == 0 else { return nil }
        return Double(min(1, max(0, value)))
    }

    @discardableResult
    static func set(_ id: CGDirectDisplayID, _ value: Double) -> Bool {
        guard let setBrightness else { return false }
        return setBrightness(id, Float(min(1, max(0, value)))) == 0
    }
}
