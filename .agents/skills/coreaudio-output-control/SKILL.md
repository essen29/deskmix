---
name: coreaudio-output-control
description: macOS audio outputs through CoreAudio (device list, default output, volume, mute, listeners), redirecting HDMI/DisplayPort volume to the monitor's DDC, software volume via process taps and the per-app mixer. Use for any change in AudioManager.swift, CoreAudioHelpers.swift, SoftwareVolume.swift or AppMixer.swift.
---

# CoreAudio: outputs and volume

Code: `AudioManager.swift`, `CoreAudioHelpers.swift`, `SoftwareVolume.swift`, `AppMixer.swift`; UI in `Views/AudioSection.swift` and `Views/MixerSection.swift`.

## Basics

- The system object is `AudioObjectID(kAudioObjectSystemObject)`. `kAudioObjectSystemObject` imports as `Int`, so a cast is needed.
- An address is `AudioObjectPropertyAddress(mSelector:mScope:mElement:)`. Use the helpers `globalAddress(_:)` and `outputAddress(_:element:)`.
- Helpers: `caGet(id, address, initial) -> T?`, `caSet(id, address, value) -> Bool`, `caSettable(id, address) -> Bool`, `caString(id, selector) -> String?`.
- Read CF strings via `Unmanaged<CFString>?` and `takeRetainedValue()`. Otherwise you get warnings or leaks.

## Output list

1. `kAudioHardwarePropertyDevices` (global scope) returns all devices.
2. A device is an output if `kAudioDevicePropertyStreams` in `kAudioObjectPropertyScopeOutput` has size > 0.
3. Name: `kAudioObjectPropertyName`. UID (stable across launches, used as the UserDefaults key): `kAudioDevicePropertyDeviceUID`.
4. Transport: `kAudioDevicePropertyTransportType`. Compare with the FourCCs in `enum Transport` (`fourCC("hdmi")`, `"dprt"`, `"blue"`, `"blea"`, `"bltn"`, `"usb "`, `"airp"`, `"virt"`, `"grup"`, `"thun"`), because the system constants import inconsistently.

## Default output

Set **both** `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyDefaultSystemOutputDevice` (system sounds), so alerts play where the music plays.

## Auto-switching (`AudioManager.autoSwitch`, on by default)

- In `reload()` the new device list is compared with `knownUIDs` (nil on the first load, so nothing switches at launch).
- A newly appeared `isPersonal` output (Bluetooth, Bluetooth LE, USB) becomes the default. The previous output is kept in `returnToUID`, the new one in `autoSelectedUID`. If macOS already switched by itself, we only record them.
- When `autoSelectedUID` disappears from the list we go back to `returnToUID` (only if `autoSwitchBack` is on, the default; off = `returnToUID` is never recorded). This does not depend on event order (macOS may change the default before the device list changes).
- A manual choice in the UI (`select`) clears both, so we never undo the user's own choice.

## Volume: strategy (`VolumeControl`)

1. `.hardware(elements:)`. Check `kAudioDevicePropertyVolumeScalar` (output scope) on the main element (`kAudioObjectPropertyElementMain`). If it is not settable, check channels 1 and 2. The value is a `Float32` 0…1. Built-in speakers, Bluetooth and most USB devices work this way.
2. `.software`. Outputs without hardware volume when `AudioManager.preferSoftware` is on (default). See "Software volume" below.
3. `.ddc(DisplayItem)`. HDMI/DP outputs have **no** settable volume in macOS. We look for a monitor with DDC: first the manual assignment (`UserDefaults["audioDisplayMap"][deviceUID] = display.persistentKey`), then a name match (the HDMI audio device name comes from EDID, so it usually equals `NSScreen.localizedName`), and finally the only monitor with DDC.
4. `.none`: no control. The UI says so, keys pass to the system.

Mute: `kAudioDevicePropertyMute` (`UInt32` 0/1) if settable. Otherwise we set the volume to 0. For DDC, `DisplayItem.setMuted` handles mute. For software volume, gain 0.

We do not use `kAudioHardwareServiceDeviceProperty_VirtualMainVolume`. It needs `AudioHardwareService*` from AudioToolbox and gives nothing beyond the channel scalars.

## Listeners

- On the system object: `Devices` and `DefaultOutputDevice` call `reload()`.
- On the current device: `VolumeScalar` (every element in use) and `Mute` call `readHardware()`, e.g. when someone changes the volume with the buttons on Bluetooth headphones.
- `AudioObjectAddPropertyListenerBlock(id, &addr, DispatchQueue.main, block)`. When the device changes, **remove** the old listeners with the same block and the same queue (`deviceListeners`), otherwise they pile up.
- `AudioManager` subscribes to `displays.$items` with `.receive(on: DispatchQueue.main)`. `@Published` emits in `willSet`, so without `receive(on:)` you read the old value.

## Pitfalls

- Bluetooth can report a wrong volume state for ~1 s after connecting. The listener fixes it.
- Aggregate and virtual devices (BlackHole, Teams, Zoom) are outputs too and we show them. Do not filter them without being asked. The only exception is our own private aggregate (see below).
- CoreAudio calls are fast, but do **not** make them in SwiftUI view `body`. Keep state in `@Published`.

## Software volume (`SoftwareVolume.swift`)

Used for outputs without hardware volume (HDMI/DP) when `AudioManager.preferSoftware` is on (default). It replaces DDC so the monitor does not show its OSD. The monitor plays at a fixed level, and 100% on the slider is that level.

- `SoftwareVolumeEngine(deviceID:deviceUID:scope:)` with `TapScope.allExcept([...])` (master) or `TapScope.only([...])` (one app). Our own process is always excluded (`kAudioHardwarePropertyTranslatePIDToProcessObject`, cached once found), otherwise there is a feedback loop.
- Tap: `CATapDescription(excludingProcesses:deviceUID:stream: 0)` or `CATapDescription(processes:deviceUID:stream: 0)`, with the global stereo variants as a fallback. `muteBehavior = .mutedWhenTapped`, `isPrivate = true`.
- Private aggregate: main sub-device = the output, the tap in `kAudioAggregateDeviceTapListKey`. For a tap of the same device drift compensation is off (same clock, no resampling).
- Low latency: the IOProc runs on the HAL thread (`queue = nil`) and copies input to output in the same cycle, with no ring buffer. The aggregate asks for 128 frames (`kAudioDevicePropertyBufferFrameSize`, clamped to the range).
- The IOProc is real-time: no allocation, locks or Objective-C calls. The gain lives in an `UnsafeMutablePointer<Float32>` ([0] target, [1] current), with a linear ramp per buffer.
- Curve: gain = slider². The volume is saved per output UID in `UserDefaults["softwareVolumes"]`.
- `updateScope(_:)` changes the process set on a live tap through `kAudioTapPropertyDescription` (no audio gap). Only if the HAL refuses is the engine rebuilt.
- The aggregate's UID has the prefix `pl.patryk.MacAudioController.softvol` and is filtered out of the output list. Engines are not rebuilt when the output UID and ID did not change (otherwise the aggregate appearing would loop through the `Devices` listener). A failed start is not retried for the same output (`softwareFailedUID`) until the output or the mode changes.
- Permission: `NSAudioCaptureUsageDescription` in Info.plist, TCC "Screen & System Audio Recording". Without consent the tap delivers silence (and the apps are muted), so the UI shows a button to the settings.
- `AppMixer` (`AudioManager.mixer`) owns every engine. `AudioManager` only calls `mixer.configure(deviceID:deviceUID:masterGain:)` (`masterGain == nil` = the output plays natively, no master engine) and `setMasterGain`.
- On quit `AudioManager.shutdown()` destroys the aggregates and taps. If the process dies, the system does it and audio comes back without attenuation.

## App mixer (`AppMixer.swift`)

- Process list: `kAudioHardwarePropertyProcessObjectList` (listener) plus polling `kAudioProcessPropertyIsRunningOutput` every 2 s. PID: `kAudioProcessPropertyPID`, bundle ID: `kAudioProcessPropertyBundleID`.
- Grouping helper processes under their app: the first `.app/` in the `proc_pidpath` path is the main bundle (Chrome, Firefox, Electron). `com.apple.WebKit.*` services go to the Safari group (including audio from other WebKit apps). The group key is the main app's bundle ID; settings are saved under it (`UserDefaults["appMixerSettings"]`).
- We show apps that played audio in this session or have a saved setting, as long as their process is alive.
- An app at 100%, not muted and on the system output has no engine and is not touched. A changed app gets its own `SoftwareVolumeEngine` with `TapScope.only(processes)`, gain = app² × master. The master engine (`TapScope.allExcept`) excludes the processes handled by app engines.
- A change in the process set (e.g. a new browser renderer process) goes through `updateScope` with no audio gap.
- Works on every output: with hardware volume or DDC there is no master engine, only app engines.
- **Per-app output** (`MixerApp.outputUID`, nil = system output): the app's engine taps the app's audio on the system output (`sourceUID`) and plays it on the chosen device (`deviceUID`). Source and target have different clocks, so drift compensation is on for such taps. The master software volume does not apply to a routed app (only its own gain). If the chosen device is not connected, or it is the system output right now, the app simply follows the system output; the choice stays saved and applies again when the device returns.
- `mixer.outputs` (the routable devices) comes from `AudioManager` via `configure(..., outputs:)`.
- Settings per app: `volume`, `muted`, `output` in `UserDefaults["appMixerSettings"]`; an app at 100%, unmuted, on the system output has no entry.
