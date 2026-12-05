import Combine
import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var isDisplayAudio: Bool { transport == Transport.hdmi || transport == Transport.displayPort }
    /// Headphones and speakers you plug in or pair (worth switching to automatically).
    var isPersonal: Bool {
        transport == Transport.bluetooth || transport == Transport.bluetoothLE || transport == Transport.usb
    }

    var symbol: String {
        switch transport {
        case Transport.builtIn: return "speaker.wave.2"
        case Transport.hdmi, Transport.displayPort: return "display"
        case Transport.bluetooth, Transport.bluetoothLE:
            return name.lowercased().contains("airpods") ? "airpods" : "headphones"
        case Transport.usb: return "cable.connector"
        case Transport.airPlay: return "airplayaudio"
        case Transport.virtual, Transport.aggregate: return "waveform"
        default: return "hifispeaker"
        }
    }
}

enum VolumeControl {
    case hardware(elements: [AudioObjectPropertyElement])
    case software
    case ddc(DisplayItem)
    case none

    var label: String {
        switch self {
        case .hardware: return "hardware"
        case .software: return "software"
        case .ddc(let item): return "via monitor \(item.name) (DDC)"
        case .none: return "none"
        }
    }
}

final class AudioManager: ObservableObject {
    @Published private(set) var devices: [AudioDevice] = []
    @Published private(set) var currentID: AudioObjectID = 0
    @Published private(set) var control: VolumeControl = .none
    @Published private(set) var hwVolume: Double = 0
    @Published private(set) var hwMuted = false
    @Published private(set) var softVolume: Double = 1
    @Published private(set) var softMuted = false
    /// Software-volume start failed for the current output (e.g. tap could not be created).
    @Published private(set) var softwareFailed = false
    /// Prefer software volume over the monitor's DDC volume (no monitor OSD).
    @Published var preferSoftware: Bool {
        didSet {
            UserDefaults.standard.set(preferSoftware, forKey: Self.preferSoftwareKey)
            softwareFailedUID = nil
            updateControl()
        }
    }

    /// Switch to headphones/speakers as soon as they connect (Bluetooth, USB) and back
    /// to the previous output when they disconnect.
    @Published var autoSwitch: Bool {
        didSet {
            UserDefaults.standard.set(autoSwitch, forKey: Self.autoSwitchKey)
            if !autoSwitch { returnToUID = nil; autoSelectedUID = nil }
        }
    }

    /// After auto-switching, return to the previous output when the device disconnects.
    @Published var autoSwitchBack: Bool {
        didSet {
            UserDefaults.standard.set(autoSwitchBack, forKey: Self.autoSwitchBackKey)
            if !autoSwitchBack { returnToUID = nil }
        }
    }

    static var softwareAvailable: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    private let displays: DisplayManager
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var cancellables = Set<AnyCancellable>()
    private var deviceListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    /// Owns every software-volume engine: the master one (HDMI/DP) and per-app ones.
    let mixer = AppMixer()
    /// Output for which the software master engine failed; not retried until it changes.
    private var softwareFailedUID: String?
    private var softVolumeUID: String?
    private static let mapKey = "audioDisplayMap"
    private static let preferSoftwareKey = "preferSoftwareVolume"
    private static let autoSwitchKey = "autoSwitchNewOutputs"
    private static let autoSwitchBackKey = "autoSwitchBack"
    /// UIDs seen in the previous device list; nil until the first load (no switching at launch).
    private var knownUIDs: Set<String>?
    /// Output to go back to when the auto-selected device disconnects.
    private var returnToUID: String?
    /// The device we switched to automatically.
    private var autoSelectedUID: String?
    private static let softVolumesKey = "softwareVolumes"

    init(displays: DisplayManager) {
        self.displays = displays
        preferSoftware = UserDefaults.standard.object(forKey: Self.preferSoftwareKey) as? Bool ?? true
        autoSwitch = UserDefaults.standard.object(forKey: Self.autoSwitchKey) as? Bool ?? true
        autoSwitchBack = UserDefaults.standard.object(forKey: Self.autoSwitchBackKey) as? Bool ?? true
        displays.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateControl() }
            .store(in: &cancellables)
        installSystemListeners()
        reload()
    }

    // MARK: Public state

    var currentDevice: AudioDevice? { devices.first { $0.id == currentID } }

    var isHardware: Bool {
        if case .hardware = control { return true }
        return false
    }

    var volume: Double {
        switch control {
        case .hardware: return hwVolume
        case .software: return softVolume
        case .ddc(let item): return item.volume
        case .none: return 0
        }
    }

    var isMuted: Bool {
        switch control {
        case .hardware: return hwMuted
        case .software: return softMuted
        case .ddc(let item): return item.muted
        case .none: return false
        }
    }

    // MARK: Actions

    func reload() {
        let previousUID = currentDevice?.uid
        let fetched = fetchOutputDevices()
        devices = fetched
        currentID = caGet(system, globalAddress(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0

        let known = knownUIDs
        knownUIDs = Set(fetched.map(\.uid))
        if autoSwitch, let known, autoSwitchIfNeeded(known: known, previousUID: previousUID, fetched: fetched) {
            return
        }
        updateControl()
    }

    /// Called from the UI: a manual choice cancels any pending "switch back".
    func select(_ device: AudioDevice) {
        returnToUID = nil
        autoSelectedUID = nil
        setDefaultOutput(device)
    }

    private func setDefaultOutput(_ device: AudioDevice) {
        caSet(system, globalAddress(kAudioHardwarePropertyDefaultOutputDevice), device.id)
        caSet(system, globalAddress(kAudioHardwarePropertyDefaultSystemOutputDevice), device.id)
        currentID = device.id
        updateControl()
    }

    /// Returns true when it changed the output (and already updated the control).
    private func autoSwitchIfNeeded(known: Set<String>, previousUID: String?, fetched: [AudioDevice]) -> Bool {
        // A personal output (headphones, BT/USB speakers) just appeared: use it.
        if let added = fetched.last(where: { $0.isPersonal && !known.contains($0.uid) }) {
            if autoSwitchBack, let previousUID, previousUID != added.uid, previousUID != autoSelectedUID {
                returnToUID = previousUID
            }
            autoSelectedUID = added.uid
            // macOS sometimes switches by itself; then only remember where to return.
            guard added.id != currentID else { return false }
            NSLog("[MAC] auto-switch to new output %@", added.name)
            setDefaultOutput(added)
            return true
        }
        // The auto-selected device went away (macOS may already have picked another
        // default before the device list changed): go back to where we were.
        if let gone = autoSelectedUID, !fetched.contains(where: { $0.uid == gone }) {
            autoSelectedUID = nil
            guard let backUID = returnToUID, let back = fetched.first(where: { $0.uid == backUID }) else {
                returnToUID = nil
                return false
            }
            returnToUID = nil
            guard back.id != currentID else { return false }
            NSLog("[MAC] auto-switch back to %@", back.name)
            setDefaultOutput(back)
            return true
        }
        return false
    }

    func setVolume(_ value: Double) {
        let v = min(1, max(0, value))
        switch control {
        case .hardware(let elements):
            for e in elements {
                caSet(currentID, outputAddress(kAudioDevicePropertyVolumeScalar, element: e), Float32(v))
            }
            hwVolume = v
            if hwMuted && v > 0 { setMuted(false) }
        case .software:
            softVolume = v
            if v > 0 { softMuted = false }
            applySoftwareGain()
            saveSoftVolume()
        case .ddc(let item):
            item.setVolume(v)
            objectWillChange.send()
        case .none:
            break
        }
    }

    func setMuted(_ mute: Bool) {
        switch control {
        case .hardware:
            let muteAddress = outputAddress(kAudioDevicePropertyMute)
            if caSettable(currentID, muteAddress) {
                caSet(currentID, muteAddress, UInt32(mute ? 1 : 0))
                hwMuted = mute
            } else if mute {
                setVolume(0)
            }
        case .software:
            softMuted = mute
            applySoftwareGain()
        case .ddc(let item):
            item.setMuted(mute)
            objectWillChange.send()
        case .none:
            break
        }
    }

    // MARK: Display mapping (which monitor carries this output's volume)

    func mappedDisplayKey(for device: AudioDevice) -> String? {
        (UserDefaults.standard.dictionary(forKey: Self.mapKey) as? [String: String])?[device.uid]
    }

    func setMapping(for device: AudioDevice, displayKey: String?) {
        var map = (UserDefaults.standard.dictionary(forKey: Self.mapKey) as? [String: String]) ?? [:]
        map[device.uid] = displayKey
        UserDefaults.standard.set(map, forKey: Self.mapKey)
        updateControl()
    }

    // MARK: Control resolution

    func updateControl() {
        removeDeviceListeners()
        guard let device = currentDevice else {
            mixer.configure(deviceID: nil, deviceUID: nil, masterGain: nil, outputs: devices)
            control = .none
            return
        }
        let elements = settableVolumeElements(device.id)
        if !elements.isEmpty {
            mixer.configure(deviceID: device.id, deviceUID: device.uid, masterGain: nil, outputs: devices)
            control = .hardware(elements: elements)
            readHardware()
            addDeviceListeners(device.id, elements: elements)
        } else if preferSoftware, startSoftware(for: device) {
            control = .software
        } else {
            mixer.configure(deviceID: device.id, deviceUID: device.uid, masterGain: nil, outputs: devices)
            if let item = ddcTarget(for: device) {
                control = .ddc(item)
            } else {
                control = .none
            }
        }
    }

    /// Tears down all taps so apps play directly again (call on quit).
    func shutdown() {
        mixer.shutdown()
    }

    // MARK: Software volume

    private func startSoftware(for device: AudioDevice) -> Bool {
        guard Self.softwareAvailable, softwareFailedUID != device.uid else {
            softwareFailed = Self.softwareAvailable
            return false
        }
        if softVolumeUID != device.uid {
            softVolumeUID = device.uid
            softVolume = savedSoftVolume(for: device.uid)
            softMuted = false
        }
        guard mixer.configure(deviceID: device.id, deviceUID: device.uid, masterGain: softwareGain, outputs: devices) else {
            softwareFailedUID = device.uid
            softwareFailed = true
            return false
        }
        softwareFailed = false
        return true
    }

    /// Squared slider position: roughly perceptual (50% ≈ -12 dB).
    private var softwareGain: Float32 { softMuted ? 0 : Float32(softVolume * softVolume) }

    private func applySoftwareGain() {
        mixer.setMasterGain(softwareGain)
    }

    private func savedSoftVolume(for uid: String) -> Double {
        let map = UserDefaults.standard.dictionary(forKey: Self.softVolumesKey) as? [String: Double]
        return map?[uid] ?? 1
    }

    private func saveSoftVolume() {
        guard let uid = currentDevice?.uid else { return }
        var map = (UserDefaults.standard.dictionary(forKey: Self.softVolumesKey) as? [String: Double]) ?? [:]
        map[uid] = softVolume
        UserDefaults.standard.set(map, forKey: Self.softVolumesKey)
    }

    private func ddcTarget(for device: AudioDevice) -> DisplayItem? {
        let candidates = displays.items.filter { $0.ddc != nil }
        if let key = mappedDisplayKey(for: device),
           let mapped = candidates.first(where: { $0.persistentKey == key }) {
            return mapped
        }
        guard device.isDisplayAudio else { return nil }
        let deviceName = device.name.lowercased()
        if let byName = candidates.first(where: {
            let n = $0.name.lowercased()
            return n == deviceName || deviceName.contains(n) || n.contains(deviceName)
        }) {
            return byName
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private func settableVolumeElements(_ id: AudioObjectID) -> [AudioObjectPropertyElement] {
        if caSettable(id, outputAddress(kAudioDevicePropertyVolumeScalar)) {
            return [kAudioObjectPropertyElementMain]
        }
        return [AudioObjectPropertyElement(1), AudioObjectPropertyElement(2)].filter {
            caSettable(id, outputAddress(kAudioDevicePropertyVolumeScalar, element: $0))
        }
    }

    private func readHardware() {
        guard case .hardware(let elements) = control else { return }
        let values = elements.compactMap {
            caGet(currentID, outputAddress(kAudioDevicePropertyVolumeScalar, element: $0), Float32(0))
        }
        hwVolume = Double(values.max() ?? 0)
        hwMuted = (caGet(currentID, outputAddress(kAudioDevicePropertyMute), UInt32(0)) ?? 0) != 0
    }

    // MARK: Device list

    private func fetchOutputDevices() -> [AudioDevice] {
        var addr = globalAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }

        let result: [AudioDevice] = ids.compactMap { id in
            // Our own private aggregate (software volume) is an implementation detail.
            if let uid = caString(id, kAudioDevicePropertyDeviceUID),
               uid.hasPrefix("pl.patryk.MacAudioController.softvol") {
                return nil
            }
            var streams = outputAddress(kAudioDevicePropertyStreams)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else {
                return nil
            }
            return AudioDevice(
                id: id,
                uid: caString(id, kAudioDevicePropertyDeviceUID) ?? "\(id)",
                name: caString(id, kAudioObjectPropertyName) ?? "Device \(id)",
                transport: caGet(id, globalAddress(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0
            )
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Listeners

    private func installSystemListeners() {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
        ]
        for selector in selectors {
            var addr = globalAddress(selector)
            AudioObjectAddPropertyListenerBlock(system, &addr, DispatchQueue.main) { [weak self] _, _ in
                self?.reload()
            }
        }
    }

    private func addDeviceListeners(_ id: AudioObjectID, elements: [AudioObjectPropertyElement]) {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readHardware() }
        let addresses = elements.map { outputAddress(kAudioDevicePropertyVolumeScalar, element: $0) }
            + [outputAddress(kAudioDevicePropertyMute)]
        for address in addresses {
            var addr = address
            guard AudioObjectHasProperty(id, &addr) else { continue }
            if AudioObjectAddPropertyListenerBlock(id, &addr, DispatchQueue.main, block) == noErr {
                deviceListeners.append((id, address, block))
            }
        }
    }

    private func removeDeviceListeners() {
        for (id, address, block) in deviceListeners {
            var addr = address
            AudioObjectRemovePropertyListenerBlock(id, &addr, DispatchQueue.main, block)
        }
        deviceListeners.removeAll()
    }
}
