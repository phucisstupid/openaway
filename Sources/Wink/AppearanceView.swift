import SwiftUI

struct AppearanceSection: View {
    private struct Slice: Equatable {
        let appearance: String
        let showCountdownInMenuBar: Bool

        @MainActor init(_ model: AppModel) {
            appearance = model.settings.appearance
            showCountdownInMenuBar = model.settings.showCountdownInMenuBar
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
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
            Toggle("Show countdown in menu bar", isOn: model.settingsBinding(\.showCountdownInMenuBar))
        }
    }
}
