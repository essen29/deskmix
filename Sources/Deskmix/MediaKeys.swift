import AppKit

enum MediaKey: Int32 {
    case volumeUp = 0
    case volumeDown = 1
    case brightnessUp = 2
    case brightnessDown = 3
    case mute = 7
}

/// Intercepts NX_SYSDEFINED media key events. Requires Accessibility permission.
final class MediaKeyTap {
    /// Return true to consume the key (macOS will not see it).
    var handler: ((MediaKey, NSEvent.ModifierFlags) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var consumed = Set<Int32>()

    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1) << 14 // NX_SYSDEFINED
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
                return me.process(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }
        tap = newTap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        NSLog("[MAC] media key tap started")
        return true
    }

    private func process(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }

        guard type.rawValue == 14,
              let ns = NSEvent(cgEvent: event),
              ns.type == .systemDefined,
              ns.subtype.rawValue == 8 else {
            return pass
        }

        let data = ns.data1
        let code = Int32((data & 0xFFFF_0000) >> 16)
        let flags = data & 0xFFFF
        let isDown = ((flags & 0xFF00) >> 8) == 0xA
        guard let key = MediaKey(rawValue: code) else { return pass }

        if isDown {
            if handler?(key, ns.modifierFlags) == true {
                consumed.insert(code)
                return nil
            }
            return pass
        }
        return consumed.remove(code) != nil ? nil : pass
    }
}
