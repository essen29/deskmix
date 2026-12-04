import CoreAudio
import Foundation

func fourCC(_ s: String) -> UInt32 {
    s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
}

enum Transport {
    static let builtIn = fourCC("bltn")
    static let hdmi = fourCC("hdmi")
    static let displayPort = fourCC("dprt")
    static let bluetooth = fourCC("blue")
    static let bluetoothLE = fourCC("blea")
    static let usb = fourCC("usb ")
    static let airPlay = fourCC("airp")
    static let virtual = fourCC("virt")
    static let aggregate = fourCC("grup")
    static let thunderbolt = fourCC("thun")
}

func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector,
                               mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

func outputAddress(_ selector: AudioObjectPropertySelector,
                   element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector,
                               mScope: kAudioObjectPropertyScopeOutput,
                               mElement: element)
}

func caGet<T>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
    var addr = address
    guard AudioObjectHasProperty(id, &addr) else { return nil }
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

@discardableResult
func caSet<T>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
    var addr = address
    var v = value
    let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    return status == noErr
}

func caSettable(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
    var addr = address
    guard AudioObjectHasProperty(id, &addr) else { return false }
    var settable: DarwinBoolean = false
    return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
}

func caString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = globalAddress(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
    guard status == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
}
