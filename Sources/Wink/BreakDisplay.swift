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
        return displayIndex(containing: point, in: displays.map(\.frame)).map { displays[$0] }
            ?? main ?? displays.first
    }

    static func displayIndex(containing point: NSPoint, in frames: [NSRect]) -> Int? {
        frames.firstIndex { $0.contains(point) }
            ?? frames.firstIndex {
                point.x >= $0.minX && point.x <= $0.maxX
                    && point.y >= $0.minY && point.y <= $0.maxY
            }
    }
}
