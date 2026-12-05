import AppKit
import CoreGraphics
import Combine

let nullDisplayID: CGDirectDisplayID = 0

// MARK: - Display mode

struct DisplayMode: Identifiable, Equatable {
    let mode: CGDisplayMode
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refresh: Double

    init(_ mode: CGDisplayMode) {
        self.mode = mode
        width = mode.width
        height = mode.height
        pixelWidth = mode.pixelWidth
        pixelHeight = mode.pixelHeight
        refresh = mode.refreshRate
    }

    var id: Int32 { mode.ioDisplayModeID }
    var isHiDPI: Bool { pixelWidth > width }
    var dedupeKey: String { "\(width)x\(height)-\(pixelWidth)-\(Int(refresh.rounded()))" }

    var label: String {
        var s = "\(width) × \(height)"
        if refresh > 0 { s += " @ \(Int(refresh.rounded())) Hz" }
        if isHiDPI { s += " (HiDPI)" }
        return s
    }

    static func == (a: DisplayMode, b: DisplayMode) -> Bool { a.id == b.id }
}

// MARK: - Input sources (DDC 0x60)

struct InputSource: Identifiable {
    let name: String
    let code: UInt16
    var id: UInt16 { code }

    static let all: [InputSource] = [
        InputSource(name: "DisplayPort 1", code: 0x0F),
        InputSource(name: "DisplayPort 2", code: 0x10),
        InputSource(name: "HDMI 1", code: 0x11),
        InputSource(name: "HDMI 2", code: 0x12),
        InputSource(name: "USB-C", code: 0x1B),
        InputSource(name: "DVI 1", code: 0x03),
        InputSource(name: "DVI 2", code: 0x04),
        InputSource(name: "VGA", code: 0x01),
    ]

    static func name(for code: UInt16?) -> String {
        guard let code else { return "unknown" }
        return all.first { $0.code == code }?.name ?? String(format: "0x%02X", code)
    }
}

enum DDCStatus {
    case unavailable, reading, ok, writeOnly

    var label: String {
        switch self {
        case .unavailable: return "DDC unavailable – software brightness"
        case .reading: return "Reading DDC…"
        case .ok: return "DDC active"
        case .writeOnly: return "DDC: write works, read does not (values remembered)"
        }
    }
}

// MARK: - Single display

final class DisplayItem: ObservableObject, Identifiable {
    let id: CGDirectDisplayID
    @Published var name: String
    @Published private(set) var ddc: DDCService?
    @Published private(set) var ddcStatus: DDCStatus = .unavailable

    @Published private(set) var brightness: Double = 1
    @Published private(set) var contrast: Double = 0.5
    @Published private(set) var volume: Double = 0.5
    @Published private(set) var muted = false
    @Published private(set) var inputSource: UInt16?

    @Published private(set) var modes: [DisplayMode] = []
    @Published private(set) var currentModeID: Int32 = 0

    private(set) var softwareBrightness: Double = 1
    private var maxValues: [UInt8: UInt16] = [:]

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: [UInt8: UInt16] = [:]

    /// macOS controls this display's brightness (built-in, Apple and UltraFine displays):
    /// the slider drives the real backlight, never gamma; its keys stay with macOS.
    let hasNativeBrightness: Bool

    init(id: CGDirectDisplayID, name: String) {
        self.id = id
        self.name = name
        self.hasNativeBrightness = NativeBrightness.isSupported(id)
        self.queue = DispatchQueue(label: "ddc.\(id)", qos: .userInitiated)
        restoreSaved()
    }

    var isBuiltin: Bool { CGDisplayIsBuiltin(id) != 0 }
    var isMain: Bool { CGDisplayIsMain(id) != 0 }
    var mirrorMaster: CGDirectDisplayID { CGDisplayMirrorsDisplay(id) }
    var persistentKey: String { "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))" }
    var currentMode: DisplayMode? { modes.first { $0.id == currentModeID } }

    // MARK: DDC attachment

    func attach(_ service: DDCService?) {
        let hadDDC = ddc != nil
        ddc = service
        if service == nil {
            ddcStatus = .unavailable
        } else if !hadDDC {
            readDDC()
        }
    }

    func readDDC() {
        guard let ddc else { return }
        ddcStatus = .reading
        queue.async { [weak self] in
            var results: [UInt8: (UInt16, UInt16)] = [:]
            for vcp in [VCP.brightness, .contrast, .volume, .input] {
                if let r = ddc.read(vcp.rawValue) { results[vcp.rawValue] = (r.current, r.max) }
            }
            DispatchQueue.main.async { self?.applyReads(results) }
        }
    }

    private func applyReads(_ results: [UInt8: (UInt16, UInt16)]) {
        func normalized(_ vcp: VCP) -> Double? {
            guard let v = results[vcp.rawValue], v.1 > 0 else { return nil }
            maxValues[vcp.rawValue] = v.1
            return min(1, Double(v.0) / Double(v.1))
        }
        if let b = normalized(.brightness) { brightness = b }
        if let c = normalized(.contrast) { contrast = c }
        if let v = normalized(.volume) { volume = v; muted = (v == 0) ? muted : false }
        if let i = results[VCP.input.rawValue] { inputSource = i.0 & 0xFF }
        ddcStatus = results.isEmpty ? .writeOnly : .ok
        NSLog("[MAC] DDC read for %@: %ld values", name, results.count)
        save()
    }

    // MARK: Setters (called from UI and media keys)

    func setBrightness(_ value: Double) {
        let v = clamp(value)
        if hasNativeBrightness {
            brightness = v
            NativeBrightness.set(id, v)
            return
        }
        brightness = v
        if ddc != nil {
            enqueue(.brightness, normalized: v)
            save()
        } else {
            applySoftwareBrightness(v)
        }
    }

    func setContrast(_ value: Double) {
        let v = clamp(value)
        contrast = v
        enqueue(.contrast, normalized: v)
        save()
    }

    func setVolume(_ value: Double) {
        let v = clamp(value)
        volume = v
        if muted && v > 0 {
            muted = false
            enqueueRaw(.mute, 2)
        }
        enqueue(.volume, normalized: muted ? 0 : v)
        save()
    }

    func setMuted(_ mute: Bool) {
        muted = mute
        enqueueRaw(.mute, mute ? 1 : 2)
        enqueue(.volume, normalized: mute ? 0 : volume)
    }

    func setInput(_ code: UInt16) {
        inputSource = code
        enqueueRaw(.input, code)
    }

    // MARK: Software brightness (gamma)

    func applySoftwareBrightness(_ value: Double) {
        softwareBrightness = value
        let b = Float(max(value, 0.1))
        CGSetDisplayTransferByFormula(id, 0, b, 1, 0, b, 1, 0, b, 1)
    }

    /// Native displays: picks up changes made by macOS (keys, Control Center, auto-brightness).
    func readNativeBrightness() {
        guard hasNativeBrightness, let value = NativeBrightness.get(id),
              abs(value - brightness) > 0.001 else { return }
        brightness = value
    }

    func reapplySoftwareBrightness() {
        if ddc == nil && !hasNativeBrightness && softwareBrightness < 0.999 {
            applySoftwareBrightness(softwareBrightness)
        }
    }

    // MARK: Modes

    func reloadModes() {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        var all = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
        let current = CGDisplayCopyDisplayMode(id)
        if let current { all.insert(current, at: 0) }

        var seen = Set<String>()
        var list: [DisplayMode] = []
        for m in all where m.isUsableForDesktopGUI() {
            let dm = DisplayMode(m)
            if seen.insert(dm.dedupeKey).inserted { list.append(dm) }
        }
        list.sort {
            ($0.width, $0.height, $0.isHiDPI ? 1 : 0, $0.refresh) > ($1.width, $1.height, $1.isHiDPI ? 1 : 0, $1.refresh)
        }
        modes = list
        currentModeID = current?.ioDisplayModeID ?? 0
    }

    // MARK: Coalesced DDC writes

    private func enqueue(_ vcp: VCP, normalized: Double) {
        let maxValue = Double(maxValues[vcp.rawValue] ?? 100)
        enqueueRaw(vcp, UInt16((clamp(normalized) * maxValue).rounded()))
    }

    private func enqueueRaw(_ vcp: VCP, _ raw: UInt16) {
        guard ddc != nil else { return }
        lock.lock()
        let needsDrain = pending.isEmpty
        pending[vcp.rawValue] = raw
        lock.unlock()
        if needsDrain {
            queue.async { [weak self] in self?.drain() }
        }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let next = pending.first else { lock.unlock(); return }
            pending.removeValue(forKey: next.key)
            lock.unlock()
            ddc?.write(next.key, value: next.value)
        }
    }

    // MARK: Persistence

    private func save() {
        let d = UserDefaults.standard
        d.set(["brightness": brightness, "contrast": contrast, "volume": volume], forKey: "display.\(persistentKey)")
    }

    private func restoreSaved() {
        guard let saved = UserDefaults.standard.dictionary(forKey: "display.\(persistentKey)") else { return }
        if let b = saved["brightness"] as? Double { brightness = b }
        if let c = saved["contrast"] as? Double { contrast = c }
        if let v = saved["volume"] as? Double { volume = v }
    }

    private func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
}

// MARK: - Manager

final class DisplayManager: ObservableObject {
    @Published private(set) var items: [DisplayItem] = []

    func refresh() {
        let ids = onlineDisplays()
        let names = screenNames()
        let services = DDCDiscovery.discover()
        let assignment = match(services: services, displays: ids, names: names)

        var newItems: [DisplayItem] = []
        for id in ids {
            let item = items.first { $0.id == id } ?? DisplayItem(id: id, name: names[id] ?? "Monitor")
            if let n = names[id] {
                item.name = n
            } else if let n = assignment[id]?.info.productName {
                item.name = n
            }
            item.attach(CGDisplayIsBuiltin(id) != 0 ? nil : assignment[id]?.service)
            item.reloadModes()
            item.readNativeBrightness()
            item.reapplySoftwareBrightness()
            newItems.append(item)
        }
        newItems.sort { CGDisplayBounds($0.id).origin.x < CGDisplayBounds($1.id).origin.x }
        items = newItems
        NSLog("[MAC] displays: %ld, DDC services: %ld, matched: %ld", ids.count, services.count, assignment.count)
    }

    func itemUnderMouse() -> DisplayItem? {
        let p = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }),
           let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           let item = items.first(where: { $0.id == number.uint32Value }) {
            return item
        }
        return items.first
    }

    // MARK: Configuration

    func setMode(_ item: DisplayItem, _ mode: DisplayMode) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayWithDisplayMode(config, item.id, mode.mode, nil)
        CGCompleteDisplayConfiguration(config, .permanently)
        item.reloadModes()
    }

    func makeMain(_ item: DisplayItem) {
        let target = CGDisplayBounds(item.id).origin
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        for id in onlineDisplays() where CGDisplayMirrorsDisplay(id) == nullDisplayID {
            let origin = CGDisplayBounds(id).origin
            CGConfigureDisplayOrigin(config, id, Int32(origin.x - target.x), Int32(origin.y - target.y))
        }
        CGCompleteDisplayConfiguration(config, .permanently)
    }

    func mirror(_ item: DisplayItem, of master: DisplayItem?) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayMirrorOfDisplay(config, item.id, master?.id ?? nullDisplayID)
        CGCompleteDisplayConfiguration(config, .permanently)
    }

    // MARK: Helpers

    private func onlineDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private func screenNames() -> [CGDirectDisplayID: String] {
        var result: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                result[number.uint32Value] = screen.localizedName
            }
        }
        return result
    }

    private func score(_ info: FramebufferInfo, _ id: CGDirectDisplayID, _ name: String) -> Int {
        var s = 0
        if let v = info.vendor, v == CGDisplayVendorNumber(id) { s += 1 }
        if let p = info.product, p == CGDisplayModelNumber(id) { s += 2 }
        if let sn = info.serial, sn != 0, sn == CGDisplaySerialNumber(id) { s += 3 }
        if let n = info.productName, !name.isEmpty, n.caseInsensitiveCompare(name) == .orderedSame { s += 1 }
        return s
    }

    private func match(services: [DDCDiscovery.Match], displays: [CGDirectDisplayID],
                       names: [CGDirectDisplayID: String]) -> [CGDirectDisplayID: DDCDiscovery.Match] {
        let externals = displays.filter { CGDisplayIsBuiltin($0) == 0 }
        var pairs: [(score: Int, service: Int, display: CGDirectDisplayID)] = []
        for (index, service) in services.enumerated() {
            for id in externals {
                pairs.append((score(service.info, id, names[id] ?? ""), index, id))
            }
        }
        pairs.sort { $0.score > $1.score }

        var usedServices = Set<Int>()
        var usedDisplays = Set<CGDirectDisplayID>()
        var result: [CGDirectDisplayID: DDCDiscovery.Match] = [:]
        for p in pairs where p.score > 0 && !usedServices.contains(p.service) && !usedDisplays.contains(p.display) {
            result[p.display] = services[p.service]
            usedServices.insert(p.service)
            usedDisplays.insert(p.display)
        }
        let leftServices = services.indices.filter { !usedServices.contains($0) }
        let leftDisplays = externals.filter { !usedDisplays.contains($0) }
        if leftServices.count == 1 && leftDisplays.count == 1 {
            result[leftDisplays[0]] = services[leftServices[0]]
        }
        return result
    }
}
