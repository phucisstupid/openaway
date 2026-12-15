import Carbon
import OpenAwayCore

@MainActor
final class GlobalShortcuts {
    nonisolated private static let signature: OSType = 0x4F50_4E41  // OPNA
    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: ShortcutAction] = [:]
    private var pressed = Set<UInt32>()
    private let perform: (ShortcutAction) -> Void

    init(perform: @escaping (ShortcutAction) -> Void) {
        self.perform = perform
    }

    func register(_ bindings: [String: ShortcutBinding]) -> Set<ShortcutAction> {
        unregisterAll()
        guard !bindings.isEmpty else { return [] }
        if handler == nil {
            let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
            }
            let result = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, context in
                    guard let event, let context else { return OSStatus(eventNotHandledErr) }
                    var key = EventHotKeyID()
                    guard
                        GetEventParameter(
                            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr
                    else { return OSStatus(eventNotHandledErr) }
                    guard key.signature == GlobalShortcuts.signature else { return OSStatus(eventNotHandledErr) }
                    let owner = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                    let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                    MainActor.assumeIsolated { owner.handle(key, isPress: isPress) }
                    return noErr
                },
                events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handler)
            if result != noErr {
                return Set(ShortcutAction.allCases.filter { bindings[$0.rawValue] != nil })
            }
        }
        var unavailable = Set<ShortcutAction>()
        for (index, action) in ShortcutAction.allCases.enumerated() {
            guard let binding = bindings[action.rawValue] else { continue }
            var modifiers: UInt32 = 0
            for (flag, carbon) in [
                (ShortcutBinding.command, cmdKey), (ShortcutBinding.option, optionKey),
                (ShortcutBinding.control, controlKey), (ShortcutBinding.shift, shiftKey),
            ] where binding.modifiers & flag != 0 {
                modifiers |= UInt32(carbon)
            }
            let key = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(
                binding.keyCode, modifiers, key, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
                == noErr,
                let ref
            {
                refs.append(ref)
                actions[key.id] = action
            } else {
                unavailable.insert(action)
            }
        }
        return unavailable
    }

    func invalidate() {
        unregisterAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    static func smokeCheck() -> Bool {
        var triggered = [ShortcutAction]()
        let owner = GlobalShortcuts { triggered.append($0) }
        defer { owner.invalidate() }
        let action = ShortcutAction.takeBreak
        let index = ShortcutAction.allCases.firstIndex(of: action) ?? 0
        let binding = ShortcutBinding(
            keyCode: UInt32(kVK_F18),
            modifiers: ShortcutBinding.control | ShortcutBinding.command | ShortcutBinding.shift
                | ShortcutBinding.option,
            keyName: "F18")
        let preferences = [action.rawValue: binding]
        guard owner.register(preferences).isEmpty else { return false }
        var conflict: EventHotKeyRef?
        let conflictResult = RegisterEventHotKey(
            binding.keyCode, UInt32(cmdKey | optionKey | shiftKey | controlKey),
            EventHotKeyID(signature: Self.signature, id: 100), GetApplicationEventTarget(),
            UInt32(kEventHotKeyExclusive), &conflict)
        if let conflict { UnregisterEventHotKey(conflict) }
        guard conflictResult != noErr else { return false }
        let key = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
        owner.handle(key, isPress: true)
        owner.handle(key, isPress: true)
        owner.handle(key, isPress: false)
        owner.handle(key, isPress: true)
        return triggered == [action, action]
    }

    private func unregisterAll() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        actions.removeAll()
        pressed.removeAll()
    }

    private func handle(_ key: EventHotKeyID, isPress: Bool) {
        guard key.signature == Self.signature, let action = actions[key.id] else { return }
        if isPress {
            if pressed.insert(key.id).inserted { perform(action) }
        } else {
            pressed.remove(key.id)
        }
    }
}
