import SwiftUI

struct AppearanceSection: View {
    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<String>

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model) { $0.settings.appearance })
    }

    var body: some View {
        let _ = observer.state
        Section("Appearance") {
            LabeledContent("Color scheme") {
                Picker("Color scheme", selection: model.settingsBinding(\.appearance)) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
        }
    }
}
