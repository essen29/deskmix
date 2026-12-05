---
name: media-keys-event-tap
description: Intercepting macOS media keys (volume, mute, brightness, also keyboard volume knobs) with a CGEventTap, Accessibility permission and the HUD indicator. Use for changes in MediaKeys.swift, HUD.swift or key handling in App.swift.
---

# Media keys

Code: `MediaKeys.swift` (tap), `App.swift` (`AppDelegate.handleKey`), `HUD.swift`.

## How events arrive

Volume and brightness keys are `NX_SYSDEFINED` events (`CGEventType` rawValue **14**), subtype **8** (`NX_SUBTYPE_AUX_CONTROL_BUTTONS`). Keyboard volume knobs (QMK/VIA and similar) send the same HID consumer codes, so they arrive the same way. Decoding via `NSEvent(cgEvent:)`:

```swift
let code  = Int32((ns.data1 & 0xFFFF0000) >> 16)   // key code
let flags = ns.data1 & 0xFFFF
let down  = ((flags & 0xFF00) >> 8) == 0xA          // 0xA = pressed, 0xB = released
let rep   = (flags & 0x1) == 1                      // autorepeat
```

Codes: `0` volume up, `1` volume down, `2` brightness up, `3` brightness down, `7` mute.

Check `ns.type == .systemDefined` **before** reading `ns.subtype`. Reading `subtype` for other types throws.

## Tap

- `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: 1 << 14, ...)`.
- The callback is `@convention(c)`, so it cannot capture context. The object is passed through `userInfo` (`Unmanaged.passUnretained(self).toOpaque()`).
- Returning `nil` swallows the event; `Unmanaged.passUnretained(event)` passes it on.
- On `.tapDisabledByTimeout` or `.tapDisabledByUserInput`, re-enable the tap. macOS disables it when the callback takes too long, **so do no I/O in the callback**. DDC writes go to the queue asynchronously.
- A key release is swallowed only if we swallowed its press (the `consumed` set).

## When to intercept

- **Volume:** only when `audio.control` is `.software` or `.ddc` and the `volumeKeys` setting is on. With hardware volume we pass the event through so macOS shows its native OSD and works normally.
- **Brightness:** when `brightnessKeys` is on. It applies to the display under the cursor (`displays.itemUnderMouse()`).
- **Brightness target** (Settings → Keyboard): display under the cursor (default), main display, or all displays at once.
- Displays with `hasNativeBrightness` (built-in panel, Studio Display, Pro Display XDR, LG UltraFine) are never targets: their key press passes to macOS (real backlight, native OSD). With "all displays" the others are changed and the event still passes through, so macOS handles the native one.
- Steps come from Settings (`AppSettings.volumeStep`, default 5%; `brightnessStep`, default 1/16). Option+Shift: volume 1%, brightness 1/64. The value is snapped to the step grid.
- Optional feedback sound (`feedbackSound`): the macOS `volume.aiff` from BezelServices, played after a volume change, so it goes through the new volume.

## Permissions (TCC)

- An active tap (`.defaultTap`) needs consent in **System Settings → Privacy & Security → Accessibility**.
- Check: `AXIsProcessTrusted()`. Request with the system dialog: `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`.
- Without consent `tapCreate` returns `nil`. `AppDelegate` checks every 2 s whether consent has been given and then starts the tap.
- **An ad-hoc signature changes with every build**, so macOS treats the new build as a different app and the toggle in Settings looks on but does nothing. Sign with the certificate from `scripts/create-signing-cert.sh` (see the `build-and-debug-macos-app` skill). Otherwise, after a rebuild, remove the entry from the Accessibility list ("−") and add it again, or run `tccutil reset Accessibility pl.patryk.MacAudioController`.

## HUD

- `NSPanel` with `[.borderless, .nonactivatingPanel]`, `level = .statusBar`, `ignoresMouseEvents = true`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`, transparent background.
- `HUD.show(..., target:)`: `.volume` uses the display chosen in Settings (`hudScreen`, default the main display = `NSScreen.screens.first`, the one with the menu bar; `NSScreen.main` follows keyboard focus); `.display(id)` shows it on that display (brightness).
- Position, size, duration, name and percentage come from `AppSettings` (`hud*`); the panel is sized from the hosting view's `fittingSize`. The `generation` counter makes sure the end of the fade-out does not hide a HUD that was just shown again.
- Do not activate the app (`NSApp.activate`) when showing the HUD, or it takes focus from another app.
