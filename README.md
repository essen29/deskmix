# Deskmix

A free macOS menu bar app. It controls the volume of speakers connected to a monitor, switches between all audio outputs, sets the volume of each app separately and manages displays.

## Features

The menu has two tabs: **Audio & Displays** and **Mixer**.

**Audio**
- List of all outputs: monitor (HDMI/DP), Bluetooth speakers, headphones, USB, AirPlay, virtual devices. One-click switching (system sounds follow).
- Volume slider and mute for every output:
  - **hardware** (Bluetooth, USB, built-in): through CoreAudio,
  - **software** (default for HDMI/DisplayPort, macOS 14.2+): the app turns the sound down before it reaches the monitor, so the monitor does not show its on-screen menu. 100% is the level set on the monitor. Needs the system audio recording permission (nothing is recorded). A few ms of latency.
  - **via the monitor (DDC)**, selectable instead of software: changes the volume in the monitor itself (the monitor shows its OSD).
- **Auto-switch**: when Bluetooth or USB headphones/speakers connect, they become the output; when they disconnect, the previous output comes back. Can be turned off.
- Manual "this audio output → this monitor" assignment if automatic matching by name fails.
- **Keyboard volume keys** (and volume knobs) also work for HDMI, with an own HUD indicator on the main display. 5% per press by default (adjustable in Settings), 1% with Option+Shift.

**Mixer** (macOS 14.2+)
- Master volume of the current output.
- A separate slider and mute for every app that plays audio. Browser helper processes are grouped under their app.
- A separate output for every app (speaker icon next to the volume): e.g. music on the monitor speakers and a call on Bluetooth headphones. "System output" follows the default output.
- Settings are remembered per app (also after a reboot, as long as the app launches at login). Right click → "Reset (100%, system output)". Works on every output.

**Displays** (one card per display)
- Brightness over DDC, or in software (gamma) when the monitor does not support it. Brightness keys control the display under the cursor.
- Monitor volume and mute, contrast.
- Resolution and refresh rate (all modes, HiDPI too if the monitor offers it).
- Input source (HDMI/DP/USB-C/DVI/VGA).
- Mirroring, "Set as main display".
- Launch at login.

**Settings** (button "Settings…" in the menu, ⌘,)
- General: launch at login, menu bar icon, volume shown next to the icon, tab the menu opens on, menu width.
- Keyboard: volume and brightness keys on/off, step size, feedback sound, which displays the brightness keys change (under the cursor, main, all).
- Level indicator: on which display the volume indicator appears, position, size, how long it stays, name and percentage, preview.
- Audio: software volume for HDMI/DP, switching to headphones and back.
- Mixer: only playing apps, order, hidden apps (right click → "Hide from mixer"), reset all apps.
- Displays: show displays in the menu, monitor volume slider, DDC status line.

## Installation

### Download

1. Download `Deskmix-<version>.dmg` from [Releases](https://github.com/essen29/deskmix/releases), open it and drag Deskmix to Applications.
2. The app is not notarized by Apple, so the first launch is blocked ("Apple could not verify…"). Open System Settings → Privacy & Security, scroll down and click **Open Anyway**. Or run once:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Deskmix.app
   ```

Requirements: macOS 13 or newer (software volume and the mixer need 14.2+), an Apple Silicon Mac.

### Build from source

Requirements: macOS 13 or newer, an Apple Silicon Mac, Xcode command line tools.

```bash
xcode-select --install            # only if you do not have the tools yet
git clone https://github.com/essen29/deskmix.git
cd deskmix
./scripts/create-signing-cert.sh  # once: stable signature, permissions survive rebuilds
./build.sh --install              # builds, copies to /Applications and launches
```

On first launch macOS asks for **Accessibility** (System Settings → Privacy & Security → Accessibility) and, for software volume and the mixer, for **system audio recording**. Without Accessibility everything works except intercepting keys.

> Without the certificate from `scripts/create-signing-cert.sh` every rebuild gets a new signature and macOS "forgets" the permissions. Then remove the entry from the Accessibility list and add it again, or run:
> `tccutil reset Accessibility pl.patryk.MacAudioController`

## When monitor volume does not work

1. Turn on **DDC/CI** in the monitor's OSD menu.
2. Check that the display card shows "DDC active". If it shows "DDC unavailable", DDC does not get through the connection.
3. **M1 Mac mini: the built-in HDMI port does not pass DDC.** Connect the monitor over USB-C/Thunderbolt (USB-C→DP or USB-C→HDMI cable). Mac mini with M2 and M4 does not have this problem.
4. Some adapters and KVM switches block DDC.
5. Independent test: `brew install m1ddc && m1ddc set volume 30`. If that does not work either, the limitation is in the hardware.
6. LG monitors may use non-standard input switching codes. Volume and brightness usually work anyway.

Logs: `/usr/bin/log stream --predicate 'process == "Deskmix"'` (in zsh, plain `log` is a shell builtin).

## Not there yet (compared with BetterDisplay Pro)

Display rotation, forced HiDPI on 1080p monitors, picture in picture (PiP), display streaming, color profiles, configuration protection. `AGENTS.md` and `.agents/skills/` describe how to build them.

## Structure

Details for developers and AI agents are in [AGENTS.md](AGENTS.md).
