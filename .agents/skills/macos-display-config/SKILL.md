---
name: macos-display-config
description: Display configuration in macOS through CoreGraphics (modes and resolution, refresh rate, mirroring, main display, software brightness via gamma, reacting to configuration changes). Use for changes in DisplayManager.swift related to CGDisplay or when adding features from the BetterDisplay list.
---

# Display configuration (CoreGraphics)

Code: `DisplayManager.swift` (`DisplayManager`, `DisplayItem`, `DisplayMode`), UI in `Views/DisplayCard.swift`.

## Display list

- `CGGetOnlineDisplayList`: all connected displays, mirrored ones included. `NSScreen.screens` skips mirrored displays, so it is used only for names (`localizedName`, key `NSScreenNumber`).
- The fallback name is `ProductName` from the IORegistry (DDC), and finally "Monitor".
- `persistentKey = "\(CGDisplayVendorNumber)-\(CGDisplayModelNumber)-\(CGDisplaySerialNumber)"` is the UserDefaults key. `CGDirectDisplayID` is not stable.
- On `refresh()` keep existing `DisplayItem` objects for the same ID so the UI does not lose state.

## Modes and resolution

```swift
let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]
```

- Filter with `isUsableForDesktopGUI()`.
- `width`/`height` are in points, `pixelWidth`/`pixelHeight` in pixels. HiDPI means `pixelWidth > width`.
- Deduplicate by the key `w×h-pw-Hz`. **Insert the current mode (`CGDisplayCopyDisplayMode`) first, before deduplication**, otherwise it can disappear from the list and the menu shows no checkmark.
- Compare modes by `ioDisplayModeID`.

Changing the mode (the same pattern for every configuration change):

```swift
var config: CGDisplayConfigRef?
guard CGBeginDisplayConfiguration(&config) == .success else { return }
CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
CGCompleteDisplayConfiguration(config, .permanently)
```

## Main display

The main display is the one whose origin is (0,0). Move **all** non-mirrored displays by `-bounds(target).origin` in one transaction (`CGConfigureDisplayOrigin`).

## Mirroring

`CGConfigureDisplayMirrorOfDisplay(config, display, masterID)`. Off: `masterID = 0`. State: `CGDisplayMirrorsDisplay(id)` returns 0 when the display is not a mirror.

## Software brightness (gamma)

For displays without DDC and without native brightness (`DisplayItem.hasNativeBrightness` is false; a MacBook panel or Studio Display must never be dimmed with gamma: their slider sets the real backlight through `NativeBrightness` in `DDC.swift`):

```swift
CGSetDisplayTransferByFormula(id, 0, b, 1, 0, b, 1, 0, b, 1)   // b: Float, clamped to >= 0.1
```

- macOS resets gamma after reconfiguration and wake, so call `reapplySoftwareBrightness()` in `refresh()`.
- On quit: `CGDisplayRestoreColorSyncSettings()`. **Do not remove this.**
- Never go down to 0, or the user loses the picture.

## Configuration changes

- `NSApplication.didChangeScreenParametersNotification` calls `scheduleRefresh` with a ~1 s delay (the event comes in bursts).
- `NSWorkspace.didWakeNotification` and `screensDidWakeNotification` trigger a refresh after ~3 s, including DDC rediscovery.

## BetterDisplay features we do not have yet, and how to build them

| Feature | Approach | Risk |
|---|---|---|
| Display rotation | no public API; private `MPDisplay` (MonitorPanel.framework), as in displayplacer | private API |
| HiDPI on a 1080p monitor | `CGVirtualDisplay` (private) in HiDPI plus mirroring the physical display to the virtual one | complex |
| PiP / streaming | `ScreenCaptureKit` (public) plus a preview window | needs Screen Recording permission |
| Color profile | `ColorSyncDeviceSetCustomProfiles` | medium |
| Configuration protection | remember mode and layout, restore in `refresh()` | low |

Ask the owner before implementing any of them. They are not in the v1 scope.
