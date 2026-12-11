import SwiftUI

struct KeyboardShortcutsView: View {
    var body: some View {
        Form {
            Section("App commands") {
                shortcut("Take an eye break", keys: "⇧⌘B")
                shortcut("Pause or resume", keys: "⇧⌘P")
                shortcut("Open settings", keys: "⌘,")
                shortcut("Quit OpenAway", keys: "⌘Q")
            }
            Section("Break screen") {
                shortcut("Skip break", keys: "esc  esc")
                shortcut("Close preview", keys: "esc")
                Text("Skipping requires two distinct Escape presses within 2 seconds.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(SettingsFormStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
    }

    private func shortcut(_ title: String, keys: String) -> some View {
        LabeledContent(title) {
            Text(keys)
                .font(.system(.body, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.13)) }
        }
    }
}
