import AppKit

extension NSScreen {
    var preferenceID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(kCFAllocatorDefault, uuid) as String
    }

    static var activeBreakDisplay: NSScreen? {
        display(containing: NSEvent.mouseLocation)
    }

    static func display(containing point: NSPoint) -> NSScreen? {
        let displays = screens
        return displays.first { $0.frame.contains(point) } ?? main ?? displays.first
    }
}
