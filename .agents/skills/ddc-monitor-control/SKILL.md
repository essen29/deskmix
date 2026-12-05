---
name: ddc-monitor-control
description: Controlling external monitors over DDC/CI on Apple Silicon (IOAVService). Use for changes to monitor brightness, contrast, volume and mute, input source, new VCP codes, and pairing DDC services with CGDirectDisplayID.
---

# DDC/CI on Apple Silicon

Code: `Sources/Deskmix/DDC.swift`, used in `DisplayManager.swift` (`DisplayItem`).

## Private API

The functions are exported from `IOKit.framework` but are missing from the headers. We declare them in `DDC.swift`:

```swift
typealias IOAVService = CFTypeRef
@_silgen_name("IOAVServiceCreateWithService")
func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<IOAVService>?
@_silgen_name("IOAVServiceReadI2C")
func IOAVServiceReadI2C(_ s: IOAVService, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C")
func IOAVServiceWriteI2C(_ s: IOAVService, _ chip: UInt32, _ addr: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
```

`Create` returns a +1 object, so we use `takeRetainedValue()`. MonitorControl and m1ddc use the same functions, so they are proven references if something breaks after a macOS update.

`NativeBrightness.isSupported(id)` (also in `DDC.swift`) asks `DisplayServicesCanChangeBrightness` from the private DisplayServices framework whether macOS controls a display's brightness itself; `NativeBrightness.get/set` use `DisplayServicesGetBrightness/SetBrightness` (0...1, return 0 on success). Loaded with `dlopen`/`dlsym` (nothing to link; a missing `CanChange` falls back to "built-in or Apple vendor 0x610"). Such displays show a normal brightness slider that drives the real backlight (no DDC, no gamma); their brightness keys are not intercepted. `readNativeBrightness()` picks up macOS-side changes on refresh and when the menu opens.

## Discovery (IORegistry)

We iterate recursively over `kIOServicePlane` from the root and look at the object's **class** (`IOObjectCopyClass`):

1. `AppleCLCD2` or `IOMobileFramebufferShim` is a framebuffer. We remember its `DisplayAttributes.ProductAttributes`: `ProductName`, `LegacyManufacturerID`, `ProductID`, `SerialNumber`, plus `EDID UUID`.
2. `DCPAVServiceProxy` with `Location == "External"` is a DDC service. It pairs with the **most recently seen** framebuffer.

## Pairing with CGDirectDisplayID

Score for (service, external display) pairs:

- `LegacyManufacturerID == CGDisplayVendorNumber`: +1
- `ProductID == CGDisplayModelNumber`: +2
- `SerialNumber == CGDisplaySerialNumber` (non-zero): +3
- `ProductName == NSScreen.localizedName`: +1

Assignment is greedy from the highest score. If exactly one service and one display remain afterwards, we pair them. Two identical monitors without serial numbers can be swapped. This is a known limitation.

## Packet format

Chip address `0x37`, data address `0x51`.

**Write (Set VCP):** `[0x84, 0x03, vcp, valHi, valLo, chk]`, where `chk = 0x6E ^ 0x51 ^ all previous bytes`. We send each write **twice** 10 ms apart, because some monitors drop the first one.

**Read (Get VCP):** we send `[0x82, 0x01, vcp, chk]` with `chk = 0x6E ^ bytes`. No 0x51, same as MonitorControl and m1ddc. After ~50 ms we read 11 bytes:

```
[0]=0x6E [1]=0x88 [2]=0x02(reply) [3]=result(0=OK) [4]=vcp [5]=type [6..7]=max [8..9]=current [10]=chk
```

The reply is valid when `[2]==0x02`, `[3]==0x00` and `[4]==vcp`. Up to 4 attempts, 20 ms apart.

## VCP codes (`enum VCP`)

| Code | Meaning | Notes |
|---|---|---|
| `0x10` | brightness | max usually 100 |
| `0x12` | contrast | |
| `0x62` | volume | also controls the monitor's headphone output (the owner's speakers) |
| `0x8D` | mute | 1 = mute, 2 = unmute; many monitors ignore it, so we also write volume 0 |
| `0x60` | input source | 0x01 VGA, 0x03 DVI1, 0x04 DVI2, 0x0F DP1, 0x10 DP2, 0x11 HDMI1, 0x12 HDMI2, 0x1B USB-C |
| `0xD6` | power | **do not use** without an explicit request |

Values are normalized to 0…1 against the `max` from the read (100 by default when the read failed).

## Pitfalls

- **Never do DDC I/O on the main thread.** Use `DisplayItem.enqueue` and `queue`.
- **Every DDC volume change makes the monitor show its OSD.** That is why software volume is the default for monitor outputs; DDC volume is the fallback and an option.
- **M1 Mac mini, built-in HDMI port:** DDC does not work (hardware limitation). USB-C/DP or a USB-C→HDMI adapter helps. M2/M4 do not have this problem.
- **The monitor must have DDC/CI enabled** in its OSD menu.
- **After waking from sleep** the services must be discovered again (`DisplayManager.refresh()` after `NSWorkspace.didWakeNotification`).
- LG monitors often use non-standard input codes (VCP `0xF4`, values `0x90+`). If `0x60` does not work, that is the first lead.
- A monitor without DDC (or connected through an adapter that blocks it) gets software brightness via gamma and no volume.

## Adding a new DDC feature

1. Add a `case` to `enum VCP`.
2. In `DisplayItem` add a `@Published` value and a setter that calls `enqueue(.new, normalized:)` or `enqueueRaw`.
3. If the value can be read, add the VCP to the list in `readDDC()` and handle it in `applyReads`.
4. Add a control in `Views/DisplayCard.swift`, visible only when `item.ddc != nil`.
