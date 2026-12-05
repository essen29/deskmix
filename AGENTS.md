# AGENTS.md — Deskmix

Instructions for AI agents (Claude Code, Codex, Gemini, Copilot) working in this repository.

## What the project is

A native macOS menu bar app (no Dock icon). It replaces the paid features of BetterDisplay Pro:

- **Audio**: list of all outputs (built-in, HDMI/DisplayPort, Bluetooth, USB, AirPlay), switching the default output, volume and mute.
- **App mixer** (macOS 14.2+): separate volume and mute for every app that plays audio.
- **Monitor volume over DDC/CI**: an HDMI/DP output has no software volume control in macOS, so the app sends a DDC command (VCP `0x62`) to the monitor, which has the speakers connected.
- **Displays**: brightness (DDC `0x10`, or a gamma table as a fallback), contrast, resolution and refresh rate, input source (DDC `0x60`), mirroring, choosing the main display.
- **Media keys**: intercepting the volume and brightness keys (CGEventTap) when macOS cannot handle them itself; own HUD indicator.

Owner's target hardware: Apple Silicon Mac mini, DELL P2212H and LG ULTRAGEAR monitors, speakers connected to the monitor.

## Stack and requirements

- The app was called MacAudioController before. The bundle id `pl.patryk.MacAudioController`, the signing certificate name "MacAudioController Dev" and the aggregate UID prefix deliberately keep the old name: changing the bundle id would make macOS treat it as a new app (TCC permissions and all UserDefaults would be lost).
- Swift 5 (language mode 5, `swift-tools-version:5.9`), SwiftUI + AppKit, `MenuBarExtra` with the `.window` style.
- macOS 13+ and **Apple Silicon only** (DDC via the private `IOAVService`). Intel is not supported.
- No external dependencies. Frameworks: IOKit, CoreAudio, CoreGraphics, AppKit, ServiceManagement, ApplicationServices.
- Build: Swift Package Manager and `build.sh`, which assembles the `.app` and signs it with the "MacAudioController Dev" certificate (from `scripts/create-signing-cert.sh`), or ad-hoc when it is missing. No Xcode project.

## Layout

```
Package.swift
build.sh                       # builds build/Deskmix.app (--install copies it to /Applications)
scripts/create-signing-cert.sh # one-time: certificate for a stable signature (TCC keeps grants across builds)
scripts/make-dmg.sh            # release: build/Deskmix-<version>.dmg (version from Info.plist)
Resources/Info.plist           # LSUIElement=true, bundle id pl.patryk.MacAudioController
Sources/Deskmix/
  App.swift                    # @main, MenuBarExtra, AppDelegate (lifecycle, keys, refresh)
  Settings.swift               # AppSettings: all user preferences (UserDefaults), launch at login, Accessibility
  DDC.swift                    # IOAVService (private API), DDC/CI protocol, IORegistry discovery
  DisplayManager.swift         # DisplayItem / DisplayManager: CGDisplay, modes, gamma, DDC write queue
  CoreAudioHelpers.swift       # generic get/set/settable for AudioObject
  AudioManager.swift           # output devices, volume control (hardware / software / DDC / none)
  SoftwareVolume.swift         # engine: process tap (all except X / only X) + private aggregate + IOProc
  AppMixer.swift               # app mixer: audio process list, grouping, all engines
  MediaKeys.swift              # CGEventTap on NX_SYSDEFINED
  HUD.swift                    # non-activating panel with a level indicator
  Views/                       # SwiftUI: MenuView (tabs), AudioSection, MixerSection, DisplayCard,
                               # SettingsView (Settings window + SettingsWindowController),
                               # WindowAnchor (keeps the menu window under the menu bar), components
.agents/skills/                # domain knowledge skills, read before changing an area
```

## Skills. Read the right one before changing an area

| Area | Skill |
|---|---|
| DDC/CI, IOAVService, VCP, display pairing | `.agents/skills/ddc-monitor-control/SKILL.md` |
| CoreAudio, outputs, volume, software volume, app mixer | `.agents/skills/coreaudio-output-control/SKILL.md` |
| Resolution, mirroring, main display, gamma | `.agents/skills/macos-display-config/SKILL.md` |
| Media keys, event tap, permissions | `.agents/skills/media-keys-event-tap/SKILL.md` |
| Building, signing, running, diagnostics | `.agents/skills/build-and-debug-macos-app/SKILL.md` |

Agents that do not load skills automatically should open these files manually.
Claude Code looks for skills in `.claude/skills/`. To have them loaded automatically, run once: `mkdir -p .claude && ln -s ../.agents/skills .claude/skills`.

## Architecture rules

1. **Main thread for UI only.** All DDC I/O (write 20–40 ms, read up to ~0.5 s) goes to the serial queue `DisplayItem.queue`. Publish results with `DispatchQueue.main.async`.
2. **Coalesce DDC writes.** A slider produces dozens of events per second. Only the latest value per VCP reaches the monitor (the `pending` dictionary plus `drain()`). Do not send every value separately, or the monitor starts dropping commands.
3. **Volume control order** (`AudioManager.updateControl`): first CoreAudio hardware volume (main element, then channels 1 and 2), then software volume (`SoftwareVolume.swift`, process tap, macOS 14.2+, on by default, `preferSoftware` switch), then DDC of the monitor assigned to the output, and finally no control. Software volume exists so the monitor's OSD does not pop up. Do not change this order without a reason.
4. **Intercept keys only when macOS cannot cope.** If the current output has hardware volume, the event passes through and macOS shows its own OSD.
5. **Persist state in UserDefaults** with keys based on `DisplayItem.persistentKey` (vendor-model-serial), not on `CGDirectDisplayID`, which changes after a reboot or replugging a cable.
6. **Private API only in `DDC.swift`.** `@_silgen_name` declarations must not go into other files.
7. **Everything is in English** (owner's decision): UI texts, script messages, identifiers, code comments and documentation (README, AGENTS.md, skills).

## Code conventions

- Stay in Swift 5 mode. Do not turn on Swift 6 strict concurrency without a separate decision.
- `final class` for managers (`ObservableObject`), `struct` for value models.
- Keep macOS 13 compatibility: do not use the two-parameter `onChange(of:initial:)`, `ContentUnavailableView`, the `@Observable` macro or other macOS 14+ APIs unless inside `if #available`.
- Do not add SPM dependencies without the owner's consent.
- Add new DDC features as a new `case` in `enum VCP` plus a method in `DisplayItem` that uses `enqueue`.
- New user preferences go into `AppSettings` (a `@Published` property saved in `didSet`, default in `init`) and get a control in the matching pane of `SettingsView.swift`. Audio preferences that `AudioManager` itself needs stay in `AudioManager`. The Settings window is a plain `NSWindow` owned by `SettingsWindowController` (an accessory app cannot rely on the SwiftUI `Settings` scene).

## Building and testing

```bash
xcode-select --install          # once, if the tools are missing
./scripts/create-signing-cert.sh # once: stable signature, permissions survive rebuilds
./build.sh                      # build/Deskmix.app
./build.sh --install            # copies to /Applications and launches
swift build                     # quick compile check
./scripts/make-dmg.sh           # DMG for a GitHub release
```

Release: bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, run `./scripts/make-dmg.sh`, then `gh release create v<version> build/Deskmix-<version>.dmg`. The app is signed with the self-signed certificate, not notarized, so users must allow it in Privacy & Security on first launch.

There are no hardware unit tests. Check every change to DDC, audio or keys by hand (checklist in the `build-and-debug-macos-app` skill). An agent running outside macOS (Linux, cloud) **cannot compile** the project. It must say so clearly and must not claim that the code builds.

## Do not

- Do not write anything to `/Library/Displays/...` or require root (the old HiDPI trick does not work on Apple Silicon).
- Do not send DDC `0xD6` (power) without an explicit request. Some monitors do not wake up via DDC once turned off.
- Do not disable the Accessibility check or bypass TCC.
- Do not remove the gamma restore (`CGDisplayRestoreColorSyncSettings`) on quit.

## Roadmap (not done yet)

- Display rotation, HiDPI via a virtual display, PiP and streaming (CGVirtualDisplay, private API).
- Color profiles (ColorSync), keyboard shortcuts for switching audio outputs.
