---
name: build-and-debug-macos-app
description: Building, signing, installing and diagnosing Deskmix (SwiftPM, .app bundle, code signing, TCC permissions, logs, manual hardware tests). Use after every code change, on compile errors, or when the app does not start or does not control the hardware.
---

# Building and diagnostics

## Requirements

- macOS 13+ on Apple Silicon.
- Command Line Tools (`xcode-select --install`) or full Xcode. Check: `swift --version`.
- On Linux or in the cloud the project **does not build** (AppKit, CoreAudio, IOKit). The agent must say so and must not claim the code compiles.

## Commands

```bash
swift build                      # quick compile check (debug)
./scripts/create-signing-cert.sh # once: creates the "MacAudioController Dev" signing certificate
./build.sh                       # release build and the build/Deskmix.app bundle
./build.sh --install             # as above plus copy to /Applications and launch
open build/Deskmix.app
```

`build.sh` runs, in order: `swift build -c release`, creates `Contents/MacOS` and `Contents/Resources`, copies the executable and `Resources/Info.plist`, then signs. With the certificate it runs `codesign --force --sign "MacAudioController Dev"` (override with `SIGN_IDENTITY`); without it, ad-hoc (`--sign -`) plus a warning.

The app must run **from the .app bundle**, not via `swift run`. Only then do `LSUIElement`, `SMAppService` (launch at login) and a stable TCC identity make sense.

## Signing and TCC

- An ad-hoc signature changes with every build. Its designated requirement is the cdhash, so TCC treats each build as a new app and the Accessibility toggle looks on but does nothing.
- With the self-signed certificate the designated requirement is `identifier "pl.patryk.MacAudioController" and certificate leaf = H"…"`, which stays the same across builds, so grants survive.
- `scripts/create-signing-cert.sh` uses `/usr/bin/openssl` (LibreSSL, its PKCS#12 output is accepted by `security import`) and imports into the login keychain with `-T /usr/bin/codesign`. On the first signing macOS may ask for keychain access ("Always Allow").
- In bash scripts write `${NAME}`, not `$NAME`, before non-ASCII characters (quotes such as `”`), otherwise bash reads them as part of the variable name.

## Typical compile errors

| Symptom | Cause and fix |
|---|---|
| `Undefined symbol _IOAVService...` | IOKit not linked; check `linkerSettings` in Package.swift |
| `Sendable` or actor isolation errors | someone enabled Swift 6 mode; stay on `swift-tools-version:5.9` |
| `'xyz' is only available in macOS 14` | a new API was used; wrap it in `if #available(macOS 14, *)` or replace it |
| `kAudio... cannot convert Int` | untyped CoreAudio constants; cast (`AudioObjectID(kAudioObjectSystemObject)`) |

## Permissions

- **Accessibility** (keys): needed for the event tap. If the tap does not run although the app is in the list, run `tccutil reset Accessibility pl.patryk.MacAudioController` and grant it again.
- **System audio recording** (software volume, mixer): requested on the first process tap.
- **Launch at login**: reliable only from `/Applications` (`./build.sh --install`).

## Logs

```bash
/usr/bin/log stream --predicate 'process == "Deskmix"' --level debug
```

In zsh `log` is a shell builtin, so use the full path `/usr/bin/log`. The code logs via `NSLog` with the `[MAC]` prefix, e.g. DDC discovery, display pairing and software volume engines.

## Diagnostics

- Is the key tap running? List event taps (`CGGetEventTapList`) and look for the app's PID. If it is missing, Accessibility is not effective.
- What the system sees: `ioreg -l -w0 | grep -E "DCPAVServiceProxy|AppleCLCD2|ProductName|Location"`.
- Audio devices: `system_profiler SPAudioDataType`.
- Audio processes (what the mixer sees): `kAudioHardwarePropertyProcessObjectList` with `kAudioProcessPropertyPID` and `kAudioProcessPropertyIsRunningOutput`.
- Independent DDC test: `brew install m1ddc`, then `m1ddc display list` and `m1ddc set volume 30`. If m1ddc does not work, our app will not either. Then the monitor, cable or port is to blame.

## Manual checklist after changes

1. The icon is in the menu bar, not in the Dock.
2. The output list matches System Settings → Sound. Switching changes the system output.
3. Monitor HDMI/DP output: the slider changes the volume (software by default, no monitor OSD; DDC when selected).
4. Volume keys / knob on the HDMI output change the volume by 5% and show the HUD. With Bluetooth headphones the native macOS OSD works.
5. Mixer tab: an app's slider changes only that app; other apps keep playing unchanged.
6. Switching tabs keeps the menu window under the menu bar.
7. Brightness on both monitors: DDC where available, gamma where not.
8. Change resolution and back. Mirroring on and off. "Set as main display".
9. Sleep and wake the Mac: DDC and software volume still work.
10. Quitting the app restores colors (gamma) and apps play directly again.
