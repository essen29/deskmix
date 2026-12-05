import AppKit
import CoreAudio
import Darwin

/// One row in the per-app mixer. Helper processes (browser renderers, GPU processes)
/// are grouped under their main app.
struct MixerApp: Identifiable, Equatable {
    let id: String
    let name: String
    let iconPath: String?
    var processes: [AudioObjectID]
    var isPlaying: Bool
    var volume: Double
    var muted: Bool
    /// Output this app plays on; nil = the system output.
    var outputUID: String?

    var isAdjusted: Bool { muted || volume < 0.999 }
    /// Anything worth saving: volume, mute or a chosen output.
    var isCustomized: Bool { isAdjusted || outputUID != nil }
    /// Squared slider position, same curve as the master software volume.
    var gain: Float32 { muted ? 0 : Float32(volume * volume) }
}

/// Per-app volume and output (macOS 14.2+). Every app whose volume is not 100% or that is
/// routed to another output gets its own `SoftwareVolumeEngine` with a tap of only its
/// processes; the master software engine (HDMI/DP outputs) taps everything else. Apps at
/// 100% on the system output are not touched at all.
final class AppMixer: ObservableObject {
    @Published private(set) var apps: [MixerApp] = []
    /// A per-app tap could not be created (most often: missing audio capture permission).
    @Published private(set) var appTapFailed = false
    /// Outputs an app can be routed to.
    @Published private(set) var outputs: [AudioDevice] = []

    private var deviceID = AudioObjectID(0)
    private var deviceUID: String?
    /// Master gain when the output uses software volume; nil = output plays natively.
    private var masterGain: Float32?

    private var restEngine: AnyObject?
    private var appEngines: [String: AnyObject] = [:]

    private var seenPlaying = Set<String>()
    private var groupCache: [pid_t: Group] = [:]
    private var pollTimer: Timer?
    private static let settingsKey = "appMixerSettings"

    private struct Group {
        let key: String
        let name: String
        let iconPath: String?
    }

    init() {
        guard AudioManager.softwareAvailable else { return }
        var address = globalAddress(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main) {
            [weak self] _, _ in self?.refresh()
        }
        refresh()
        // "Is playing" has no cheap global notification; a light poll keeps the list current.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    // MARK: Called by AudioManager

    /// Points all engines at the current output. Returns false when software master volume
    /// was requested (`masterGain != nil`) but its engine could not start.
    @discardableResult
    func configure(deviceID: AudioObjectID?, deviceUID: String?, masterGain: Float32?,
                   outputs: [AudioDevice]) -> Bool {
        if self.outputs != outputs { self.outputs = outputs }
        self.deviceID = deviceID ?? 0
        self.deviceUID = deviceUID
        self.masterGain = masterGain
        return sync()
    }

    func setMasterGain(_ value: Float32) {
        guard masterGain != nil else { return }
        masterGain = value
        applyGains()
    }

    func shutdown() {
        appEngines.removeAll()
        restEngine = nil
    }

    // MARK: UI actions

    func setVolume(_ app: MixerApp, _ value: Double) {
        update(app.id) {
            $0.volume = min(1, max(0, value))
            if value > 0 { $0.muted = false }
        }
    }

    func setMuted(_ app: MixerApp, _ muted: Bool) {
        update(app.id) { $0.muted = muted }
    }

    /// nil = follow the system output.
    func setOutput(_ app: MixerApp, _ outputUID: String?) {
        update(app.id) { $0.outputUID = outputUID }
    }

    func reset(_ app: MixerApp) {
        update(app.id) {
            $0.volume = 1
            $0.muted = false
            $0.outputUID = nil
        }
    }

    /// Every app back to 100% on the system output, including apps not running now.
    func resetAll() {
        UserDefaults.standard.removeObject(forKey: Self.settingsKey)
        for index in apps.indices {
            apps[index].volume = 1
            apps[index].muted = false
            apps[index].outputUID = nil
        }
        sync()
        refresh()
    }

    /// The output an app is routed to, when it is connected and is not the system output.
    func routedOutput(_ app: MixerApp) -> AudioDevice? {
        guard let uid = app.outputUID, uid != deviceUID else { return nil }
        return outputs.first { $0.uid == uid }
    }

    private func update(_ key: String, _ change: (inout MixerApp) -> Void) {
        guard let index = apps.firstIndex(where: { $0.id == key }) else { return }
        change(&apps[index])
        save(apps[index])
        sync()
    }

    // MARK: Process list

    func refresh() {
        guard AudioManager.softwareAvailable else { return }
        let settings = loadSettings()
        var groups: [String: (group: Group, processes: [AudioObjectID], playing: Bool)] = [:]
        var alive = Set<pid_t>()

        for object in processObjects() {
            guard let pid = caGet(object, globalAddress(kAudioProcessPropertyPID), pid_t(0)), pid > 0,
                  pid != ProcessInfo.processInfo.processIdentifier else { continue }
            alive.insert(pid)
            let group = groupCache[pid] ?? makeGroup(pid: pid, object: object)
            groupCache[pid] = group
            let playing = (caGet(object, globalAddress(kAudioProcessPropertyIsRunningOutput), UInt32(0)) ?? 0) != 0
            var entry = groups[group.key] ?? (group, [], false)
            entry.processes.append(object)
            entry.playing = entry.playing || playing
            groups[group.key] = entry
        }
        groupCache = groupCache.filter { alive.contains($0.key) }

        var result: [MixerApp] = []
        for (key, entry) in groups {
            if entry.playing { seenPlaying.insert(key) }
            let saved = settings[key]
            guard seenPlaying.contains(key) || saved != nil else { continue }
            result.append(MixerApp(id: key,
                                   name: entry.group.name,
                                   iconPath: entry.group.iconPath,
                                   processes: entry.processes.sorted(),
                                   isPlaying: entry.playing,
                                   volume: saved?.volume ?? 1,
                                   muted: saved?.muted ?? false,
                                   outputUID: saved?.output))
        }
        result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        if result != apps {
            let processSetsChanged = !result.elementsEqual(apps) { $0.id == $1.id && $0.processes == $1.processes }
            apps = result
            if processSetsChanged { sync() }
        }
    }

    private func processObjects() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = globalAddress(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Maps a process to the app the user knows: the outermost .app bundle in its path
    /// (Chrome/Firefox/Electron helpers), WebKit XPC services to Safari, else its own name.
    private func makeGroup(pid: pid_t, object: AudioObjectID) -> Group {
        let bundleID = caString(object, kAudioProcessPropertyBundleID)
        let path = executablePath(pid)

        // The first ".app/" in the path is the outermost bundle, i.e. the main app.
        if let path, let appRange = path.range(of: ".app/") {
            let fullAppPath = String(path[..<appRange.lowerBound]) + ".app"
            let key = Bundle(path: fullAppPath)?.bundleIdentifier ?? fullAppPath
            var name = FileManager.default.displayName(atPath: fullAppPath)
            if name.hasSuffix(".app") { name.removeLast(4) }
            return Group(key: key, name: name, iconPath: fullAppPath)
        }
        if let bundleID, bundleID.hasPrefix("com.apple.WebKit") {
            let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")?.path
            return Group(key: "com.apple.Safari", name: "Safari (WebKit)", iconPath: safari)
        }
        let running = NSRunningApplication(processIdentifier: pid)
        let name = running?.localizedName
            ?? path.map { ($0 as NSString).lastPathComponent }
            ?? bundleID
            ?? "PID \(pid)"
        return Group(key: bundleID ?? running?.bundleIdentifier ?? name, name: name, iconPath: running?.bundleURL?.path)
    }

    private func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    // MARK: Engines

    @discardableResult
    private func sync() -> Bool {
        guard #available(macOS 14.2, *) else { return masterGain == nil }
        guard let uid = deviceUID, deviceID != 0 else {
            shutdown()
            return masterGain == nil
        }

        var failed = false
        var handled: [MixerApp] = []

        for app in apps where !app.processes.isEmpty {
            let route = routedOutput(app)
            guard app.isAdjusted || route != nil else { continue }
            let targetID = route?.id ?? deviceID
            let targetUID = route?.uid ?? uid
            let scope = TapScope.only(app.processes)
            let gain = gain(for: app)

            if let engine = appEngines[app.id] as? SoftwareVolumeEngine,
               engine.deviceUID == targetUID, engine.deviceID == targetID, engine.sourceUID == uid,
               engine.updateScope(scope) {
                engine.setGain(gain)
                handled.append(app)
                continue
            }
            appEngines[app.id] = nil
            if let engine = SoftwareVolumeEngine(deviceID: targetID, deviceUID: targetUID, scope: scope, sourceUID: uid) {
                engine.setGain(gain)
                appEngines[app.id] = engine
                handled.append(app)
            } else {
                failed = true
            }
        }
        let keep = Set(handled.map(\.id))
        for key in Array(appEngines.keys) where !keep.contains(key) {
            appEngines[key] = nil
        }
        appTapFailed = failed

        guard let masterGain else {
            restEngine = nil
            return true
        }
        // Processes owned by a running app engine must not also be in the master tap.
        let excluded = handled.flatMap(\.processes).sorted()
        let scope = TapScope.allExcept(excluded)
        if let engine = restEngine as? SoftwareVolumeEngine,
           engine.deviceUID == uid, engine.deviceID == deviceID, engine.updateScope(scope) {
            engine.setGain(masterGain)
            return true
        }
        restEngine = nil
        guard let engine = SoftwareVolumeEngine(deviceID: deviceID, deviceUID: uid, scope: scope) else {
            return false
        }
        engine.setGain(masterGain)
        restEngine = engine
        return true
    }

    /// App gain; the master software volume applies only when the app plays on the system output.
    private func gain(for app: MixerApp) -> Float32 {
        routedOutput(app) == nil ? app.gain * (masterGain ?? 1) : app.gain
    }

    private func applyGains() {
        guard #available(macOS 14.2, *) else { return }
        if let masterGain, let rest = restEngine as? SoftwareVolumeEngine {
            rest.setGain(masterGain)
        }
        for app in apps {
            (appEngines[app.id] as? SoftwareVolumeEngine)?.setGain(gain(for: app))
        }
    }

    // MARK: Persistence (by app key, e.g. bundle ID)

    private func loadSettings() -> [String: (volume: Double, muted: Bool, output: String?)] {
        let raw = UserDefaults.standard.dictionary(forKey: Self.settingsKey) as? [String: [String: Any]] ?? [:]
        return raw.mapValues { ($0["volume"] as? Double ?? 1, $0["muted"] as? Bool ?? false, $0["output"] as? String) }
    }

    private func save(_ app: MixerApp) {
        var raw = UserDefaults.standard.dictionary(forKey: Self.settingsKey) as? [String: [String: Any]] ?? [:]
        var entry: [String: Any] = ["volume": app.volume, "muted": app.muted]
        if let output = app.outputUID { entry["output"] = output }
        raw[app.id] = app.isCustomized ? entry : nil
        UserDefaults.standard.set(raw, forKey: Self.settingsKey)
    }
}
