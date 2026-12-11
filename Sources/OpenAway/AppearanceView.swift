import SwiftUI

struct AppearanceSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section("Appearance") {
            LabeledContent("Color scheme") {
                Picker("Color scheme", selection: $model.settings.appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
            Toggle("Show countdown in the menu bar", isOn: $model.settings.showCountdownInMenuBar)
        }
    }
}
