import CoreAudio
import Foundation

/// Which processes a tap captures. Our own process is never captured (it plays the result).
enum TapScope: Equatable {
    /// Every process except these (the master/"rest" stream).
    case allExcept([AudioObjectID])
    /// Only these processes (one app in the mixer).
    case only([AudioObjectID])
}

/// Software volume: audio of the tapped processes destined for the output device is muted
/// at the source, scaled by `gain` and played back on the same device through a private
/// aggregate device. Used for outputs without hardware volume (no monitor OSD) and for
/// per-app volume in the mixer.
///
/// Latency: the IOProc runs directly on the HAL real-time thread and copies input to output
/// in the same cycle (no ring buffer); the aggregate requests a small I/O buffer.
@available(macOS 14.2, *)
final class SoftwareVolumeEngine {
    static let aggregateUIDPrefix = "pl.patryk.MacAudioController.softvol"
    private static let preferredBufferFrames: UInt32 = 128

    /// Output the result plays on.
    let deviceUID: String
    let deviceID: AudioObjectID
    /// Device whose audio is tapped (the system output). Differs from `deviceUID` when an
    /// app is routed to another output.
    let sourceUID: String
    private(set) var scope: TapScope

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    /// [0] = target gain (written on main), [1] = current gain (real-time thread only).
    private let gain: UnsafeMutablePointer<Float32>

    private var tapDescription: CATapDescription?

    init?(deviceID: AudioObjectID, deviceUID: String, scope: TapScope = .allExcept([]), sourceUID: String? = nil) {
        self.deviceID = deviceID
        self.deviceUID = deviceUID
        self.sourceUID = sourceUID ?? deviceUID
        self.scope = scope
        gain = .allocate(capacity: 2)
        gain.initialize(repeating: 0, count: 2)
        if case .only(let ids) = scope, ids.isEmpty {
            gain.deallocate()
            return nil
        }

        guard createTap(), createAggregate(), startIO() else {
            teardown()
            return nil
        }
        NSLog("[MAC] software volume: running on %@ (%@)", deviceUID, String(describing: scope))
    }

    deinit {
        teardown()
        gain.deallocate()
    }

    /// Linear amplitude 0...1. Applied with a short per-buffer ramp (no clicks).
    func setGain(_ value: Float32) {
        gain[0] = min(1, max(0, value))
    }

    /// Changes the captured process set on the live tap (no audio gap). False if the HAL
    /// refused, then the caller should build a new engine.
    func updateScope(_ newScope: TapScope) -> Bool {
        if newScope == scope { return true }
        guard let description = tapDescription else { return false }
        switch (scope, newScope) {
        case (.allExcept, .allExcept(let ids)):
            description.processes = withOwnProcess(ids)
        case (.only, .only(let ids)) where !ids.isEmpty:
            description.processes = ids
        default:
            return false
        }
        var address = globalAddress(kAudioTapPropertyDescription)
        var ref = Unmanaged.passUnretained(description).toOpaque()
        let status = AudioObjectSetPropertyData(tapID, &address, 0, nil,
                                                UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &ref)
        guard status == noErr else {
            NSLog("[MAC] software volume: tap update failed (%d)", status)
            return false
        }
        scope = newScope
        return true
    }

    private func withOwnProcess(_ ids: [AudioObjectID]) -> [AudioObjectID] {
        guard let own = Self.ownProcessObject, !ids.contains(own) else { return ids }
        return ids + [own]
    }

    // MARK: Setup

    private func createTap() -> Bool {
        // Prefer a tap of exactly this device's stream (same clock, same format, only its audio).
        let candidates: [CATapDescription]
        switch scope {
        case .allExcept(let ids):
            let excluded = withOwnProcess(ids)
            candidates = [
                CATapDescription(excludingProcesses: excluded, deviceUID: sourceUID, stream: 0),
                CATapDescription(stereoGlobalTapButExcludeProcesses: excluded),
            ]
        case .only(let ids):
            candidates = [
                CATapDescription(processes: ids, deviceUID: sourceUID, stream: 0),
                CATapDescription(stereoMixdownOfProcesses: ids),
            ]
        }
        for description in candidates {
            description.name = "Deskmix"
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .mutedWhenTapped
            var tap = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(description, &tap)
            if status == noErr, tap != kAudioObjectUnknown {
                tapID = tap
                tapDescription = description
                tapUUID = description.uuid.uuidString
                deviceSpecificTap = description.deviceUID != nil
                return true
            }
            NSLog("[MAC] software volume: tap creation failed (%d)", status)
        }
        return false
    }

    private var tapUUID = ""
    private var deviceSpecificTap = false

    private func createAggregate() -> Bool {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Deskmix",
            kAudioAggregateDeviceUIDKey: "\(Self.aggregateUIDPrefix).\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUUID,
                // A tap of the output device itself runs on that device's clock: no resampling.
                // Routing to another device (another clock) needs drift compensation.
                kAudioSubTapDriftCompensationKey: !(deviceSpecificTap && sourceUID == deviceUID),
            ]],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard status == noErr, aggregate != kAudioObjectUnknown else {
            NSLog("[MAC] software volume: aggregate creation failed (%d)", status)
            return false
        }
        aggregateID = aggregate
        requestSmallBuffer()
        return true
    }

    private func requestSmallBuffer() {
        let rangeAddress = globalAddress(kAudioDevicePropertyBufferFrameSizeRange)
        var frames = Self.preferredBufferFrames
        if let range = caGet(aggregateID, rangeAddress, AudioValueRange(mMinimum: 0, mMaximum: 0)),
           range.mMaximum > 0 {
            frames = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum))
        }
        caSet(aggregateID, globalAddress(kAudioDevicePropertyBufferFrameSize), frames)
    }

    private func startIO() -> Bool {
        let gain = self.gain
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, nil) { _, input, _, output, _ in
            SoftwareVolumeEngine.render(input: input, output: output, gain: gain)
        }
        guard status == noErr, let proc else {
            NSLog("[MAC] software volume: IOProc creation failed (%d)", status)
            return false
        }
        procID = proc
        let start = AudioDeviceStart(aggregateID, proc)
        if start != noErr { NSLog("[MAC] software volume: start failed (%d)", start) }
        return start == noErr
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Our own process object in the HAL (cached once found).
    private static var cachedOwnProcess: AudioObjectID?
    static var ownProcessObject: AudioObjectID? {
        if let cachedOwnProcess { return cachedOwnProcess }
        var address = globalAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        guard status == noErr, object != kAudioObjectUnknown else { return nil }
        cachedOwnProcess = object
        return object
    }

    // MARK: Real-time render (no allocation, no locks)

    private static func render(input: UnsafePointer<AudioBufferList>,
                               output: UnsafeMutablePointer<AudioBufferList>,
                               gain: UnsafeMutablePointer<Float32>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        var inChannels = 0
        for buffer in inList { inChannels += Int(buffer.mNumberChannels) }

        let target = gain[0]
        let start = gain[1]
        gain[1] = target

        var outChannelBase = 0
        for outBuffer in outList {
            let channels = Int(outBuffer.mNumberChannels)
            guard channels > 0, let outData = outBuffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let frames = Int(outBuffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)

            for c in 0..<channels {
                let global = outChannelBase + c
                // Source channel: same index; mono input feeds every channel; extra outputs get silence.
                let sourceIndex = global < inChannels ? global : (inChannels == 1 ? 0 : -1)
                guard sourceIndex >= 0, let source = channelPointer(inList, sourceIndex) else {
                    for f in 0..<frames { outData[f * channels + c] = 0 }
                    continue
                }
                let (src, srcStride, srcFrames) = source
                let n = min(frames, srcFrames)
                if start == target {
                    for f in 0..<n { outData[f * channels + c] = src[f * srcStride] * target }
                } else {
                    let step = (target - start) / Float32(max(n, 1))
                    var g = start
                    for f in 0..<n {
                        g += step
                        outData[f * channels + c] = src[f * srcStride] * g
                    }
                }
                if n < frames {
                    for f in n..<frames { outData[f * channels + c] = 0 }
                }
            }
            outChannelBase += channels
        }
    }

    private static func channelPointer(_ list: UnsafeMutableAudioBufferListPointer,
                                       _ index: Int) -> (UnsafePointer<Float32>, Int, Int)? {
        var base = 0
        for buffer in list {
            let channels = Int(buffer.mNumberChannels)
            if index < base + channels {
                guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float32.self) else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
                return (UnsafePointer(data + (index - base)), channels, frames)
            }
            base += channels
        }
        return nil
    }
}
