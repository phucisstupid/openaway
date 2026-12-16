import AppKit
import Carbon
import SwiftUI
import WinkCore

extension ShortcutAction {
    var title: String {
        switch self {
        case .takeBreak: "Take an eye break"
        case .takeLongBreak: "Take a long break"
        case .customBreak: "Take a custom break"
        case .pauseResume: "Pause or resume"
        case .snooze: "Snooze for 5 minutes"
        case .skipUpcoming: "Skip next break"
        case .restartCycle: "Restart timer"
        case .showActivity: "Show activity"
        }
    }
}

struct KeyboardShortcutsView: View {
    private struct Slice: Equatable {
        let globalShortcuts: [String: ShortcutBinding]
        let unavailableShortcuts: Set<ShortcutAction>

        @MainActor init(_ model: AppModel) {
            globalShortcuts = model.settings.globalShortcuts
            unavailableShortcuts = model.unavailableShortcuts
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var message: (action: ShortcutAction, text: String)?

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        Form {
            Section {
                LabeledContent("Close a preview", value: "Escape")
                LabeledContent("Skip a break", value: "Escape twice")
            } header: {
                Text("During a break")
            } footer: {
                Text("Press Escape twice within 2 seconds. Strict breaks always run to the end.")
            }
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    let binding = state.globalShortcuts[action.rawValue]
                    HStack {
                        Text(action.title).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        ShortcutRecorder(
                            title: binding?.label ?? "Record…", actionName: action.title,
                            onRecording: { model.coordinator?.setShortcutRecording($0) },
                            onKey: { save($0, for: action) }
                        )
                        .fixedSize()
                        if binding != nil {
                            Button {
                                model.settings.globalShortcuts.removeValue(forKey: action.rawValue)
                                if message?.action == action { message = nil }
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove shortcut")
                            .accessibilityLabel("Remove shortcut for \(action.title)")
                        } else {
                            Image(systemName: "xmark.circle").hidden()
                                .accessibilityHidden(true)
                        }
                    }
                    if let message, message.action == action {
                        Text(message.text).font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if state.unavailableShortcuts.contains(action) {
                        Text("This shortcut is unavailable. Try a different combination.")
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                Text("Global shortcuts")
            } footer: {
                Text("Use Control, Option, or Command–Shift with another key. Press Escape to cancel.")
            }
        }
        .onDisappear { model.coordinator?.setShortcutRecording(false) }
    }

    private func save(_ key: ShortcutBinding, for action: ShortcutAction) -> String? {
        guard key.isValid else {
            let error = "Use Control, Option, or Command and Shift with a key."
            message = (action, error)
            return error
        }
        if let other = ShortcutAction.allCases.first(where: {
            $0 != action && model.settings.globalShortcuts[$0.rawValue]?.matches(key) == true
        }) {
            let error = "\(key.label) is already assigned to \(other.title.lowercased())."
            message = (action, error)
            return error
        }
        model.settings.globalShortcuts[action.rawValue] = key
        message = nil
        return nil
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    var title: String
    var actionName: String
    var onRecording: (Bool) -> Void
    var onKey: (ShortcutBinding) -> String?

    func makeNSView(context: Context) -> ShortcutRecorderButton { ShortcutRecorderButton() }

    func updateNSView(_ view: ShortcutRecorderButton, context: Context) {
        view.idleTitle = title
        view.setAccessibilityLabel("Record shortcut for \(actionName)")
        if !view.isRecording { view.setAccessibilityValue(title) }
        view.onRecording = onRecording
        view.onKey = onKey
    }
}

private final class ShortcutRecorderButton: NSButton {
    var onRecording: ((Bool) -> Void)?
    var onKey: ((ShortcutBinding) -> String?)?
    var idleTitle = "" { didSet { if !recording { title = idleTitle } } }
    private var recording = false
    var isRecording: Bool { recording }

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(begin)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { finish() }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func begin() {
        if recording {
            finish()
        } else if let window, window.makeFirstResponder(self) {
            recording = true
            title = "Press shortcut…"
            let prompt = "Press shortcut, or Escape to cancel"
            setAccessibilityValue(prompt)
            if NSWorkspace.shared.isVoiceOverEnabled {
                NSAccessibility.post(
                    element: self, notification: .announcementRequested,
                    userInfo: [.announcement: prompt])
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResignedKey(_:)), name: NSWindow.didResignKeyNotification,
                object: window)
            onRecording?(true)
        }
    }

    override func resignFirstResponder() -> Bool {
        finish()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        capture(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if recording { capture(event) } else { super.keyDown(with: event) }
    }

    private func capture(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        if Int(event.keyCode) == kVK_Escape {
            finish()
            if NSWorkspace.shared.isVoiceOverEnabled {
                NSAccessibility.post(
                    element: self, notification: .announcementRequested,
                    userInfo: [.announcement: "Shortcut recording cancelled"])
            }
            return
        }
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        let masks: [(NSEvent.ModifierFlags, UInt32)] = [
            (.command, ShortcutBinding.command), (.shift, ShortcutBinding.shift),
            (.option, ShortcutBinding.option), (.control, ShortcutBinding.control),
        ]
        for (flag, mask) in masks where flags.contains(flag) {
            modifiers |= mask
        }
        let fixedNames = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥",
            kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_ANSI_KeypadClear: "Clear",
            kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_Help: "Help",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
            kVK_F19: "F19", kVK_F20: "F20",
        ]
        let characters = event.charactersIgnoringModifiers?.uppercased() ?? ""
        let name = fixedNames[Int(event.keyCode)] ?? characters.trimmingCharacters(in: .controlCharacters)
        let key = ShortcutBinding(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyName: name)
        let error = onKey?(key)
        if error == nil {
            idleTitle = key.label
        }
        finish()
        if NSWorkspace.shared.isVoiceOverEnabled {
            let announcement = error ?? "Shortcut set to \(key.label)"
            NSAccessibility.post(
                element: self, notification: .announcementRequested,
                userInfo: [.announcement: announcement])
        }
    }

    @objc private func windowResignedKey(_ notification: Notification) {
        finish()
    }

    private func finish() {
        guard recording else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        recording = false
        title = idleTitle
        setAccessibilityValue(idleTitle)
        onRecording?(false)
    }
}
