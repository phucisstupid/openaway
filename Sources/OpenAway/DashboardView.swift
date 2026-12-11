import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: AppModel
    static let pages: [(id: String, title: String, symbol: String)] = [
        ("general", "General", "gearshape"),
        ("breaks", "Breaks", "timer"),
        ("wellness", "Wellness Reminders", "heart"),
        ("pauses", "Automation", "slider.horizontal.3"),
        ("shortcuts", "Keyboard Shortcuts", "keyboard"),
        ("insights", "Activity", "chart.bar"),
        ("about", "About", "info.circle"),
    ]

    var body: some View {
        Group {
            switch model.selectedPage {
            case "wellness": WellnessView(model: model)
            case "breaks": ScheduleView(model: model)
            case "pauses": AutomaticPauseView(model: model)
            case "shortcuts": KeyboardShortcutsView()
            case "about": AboutView()
            case "insights": InsightsView(model: model)
            default: GeneralView(model: model)
            }
        }
        .id(model.selectedPage)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(
            model.settings.appearance == "dark" ? .dark : model.settings.appearance == "light" ? .light : nil)
    }
}

struct SettingsFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        let form = Form(configuration).formStyle(.grouped)
        // The grouped macOS form adds a 20-point gutter inside its scroll content.
        if #available(macOS 14.0, *) {
            form.contentMargins(.top, -20, for: .scrollContent)
        } else {
            form.padding(.top, -20)
        }
    }
}

struct DashboardSidebarView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 31, height: 31)
                    .accessibilityHidden(true)
                Text("OpenAway")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
            }
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 16)
            .padding(.top, 4)

            Divider()
                .padding(.horizontal, 16)

            List(selection: $model.selectedPage) {
                ForEach(DashboardView.pages, id: \.id) { page in
                    Label(page.title, systemImage: page.symbol)
                        .lineLimit(1)
                        .frame(minHeight: 30)
                        .tag(page.id)
                        .help(page.title)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.automatic)
        }
    }
}
