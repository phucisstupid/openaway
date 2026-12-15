import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: AppModel
    static let pages: [(id: String, title: String, symbol: String)] = [
        ("general", "General", "gearshape"),
        ("breaks", "Breaks", "cup.and.saucer"),
        ("wellness", "Wellness Reminders", "leaf"),
        ("pauses", "Automation", "bolt"),
        ("shortcuts", "Keyboard Shortcuts", "command"),
        ("insights", "Activity", "chart.xyaxis.line"),
        ("about", "About", "info.circle"),
    ]

    var body: some View {
        Group {
            switch model.selectedPage {
            case "wellness": WellnessView(model: model)
            case "breaks": ScheduleView(model: model)
            case "pauses": AutomaticPauseView(model: model)
            case "shortcuts": KeyboardShortcutsView(model: model)
            case "about": AboutView()
            case "insights": InsightsView(model: model)
            default: GeneralView(model: model)
            }
        }
        .id(model.selectedPage)
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DashboardSidebarView: View {
    @ObservedObject var model: AppModel
    @FocusState private var sidebarFocused: Bool

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Image(nsImage: AppIconImage.current)
                    .resizable().interpolation(.high).scaledToFit().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("Wink").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding([.horizontal, .top])

            List(selection: $model.selectedPage) {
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
