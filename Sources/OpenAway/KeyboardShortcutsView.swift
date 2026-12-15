import SwiftUI

struct KeyboardShortcutsView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Close a preview", value: "Escape")
                LabeledContent("Skip a break", value: "Escape twice")
            } header: {
                Text("During a break")
            } footer: {
                Text("Press Escape twice within 2 seconds. Holding it down counts as one press.")
            }
            Section("App commands") {
                LabeledContent("Take an eye break", value: "⇧⌘B")
                LabeledContent("Pause or resume", value: "⇧⌘P")
                LabeledContent("Open settings", value: "⌘,")
                LabeledContent("Quit OpenAway", value: "⌘Q")
            }
        }
    }
}
