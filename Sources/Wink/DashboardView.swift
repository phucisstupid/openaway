import SwiftUI

struct DashboardView: View {
    let model: AppModel
    @StateObject private var pageObserver: ModelSliceObserver<String>

    static let pages: [(id: String, title: String, symbol: String)] = [
        ("general", "General", "gearshape"),
        ("breaks", "Breaks", "cup.and.saucer"),
        ("wellness", "Wellness Reminders", "leaf"),
        ("pauses", "Automation", "bolt"),
        ("shortcuts", "Keyboard Shortcuts", "command"),
        ("insights", "Activity", "chart.xyaxis.line"),
        ("about", "About", "info.circle"),
    ]

    init(model: AppModel) {
        self.model = model
        _pageObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.selectedPage })
    }

    var body: some View {
        let selectedPage = pageObserver.state
        Group {
            switch selectedPage {
            case "wellness": WellnessView(model: model)
            case "breaks": ScheduleView(model: model)
            case "pauses": AutomaticPauseView(model: model)
            case "shortcuts": KeyboardShortcutsView(model: model)
            case "about": AboutView()
            case "insights": InsightsView(model: model)
            default: GeneralView(model: model)
            }
        }
        .id(selectedPage)
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DashboardSidebarView: View {
    let model: AppModel
    @StateObject private var pageObserver: ModelSliceObserver<String>
    @FocusState private var sidebarFocused: Bool

    init(model: AppModel) {
        self.model = model
        _pageObserver = StateObject(wrappedValue: ModelSliceObserver(model) { $0.selectedPage })
    }

    var body: some View {
        let _ = pageObserver.state
        VStack(alignment: .leading) {
            HStack {
                Image(nsImage: AppIconImage.current)
                    .resizable().interpolation(.high).scaledToFit().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("Wink").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding([.horizontal, .top])

            List(
                selection: Binding(
                    get: { model.selectedPage },
                    set: { model.selectedPage = $0 }
                )
            ) {
                ForEach(DashboardView.pages, id: \.id) { page in
                    Label(page.title, systemImage: page.symbol)
                        .lineLimit(1)
                        .tag(page.id)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .focused($sidebarFocused)
            .task { sidebarFocused = true }
        }
    }
}
