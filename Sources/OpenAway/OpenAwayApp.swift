import SwiftUI

@main
enum OpenAwayEntry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--smoke-test") && !arguments.contains("--show-windows")
            && !arguments.contains("--interactive")
        {
            // Run before SwiftUI installs the app delegate or starts the reminder timer.
            let failures = AppModel.smokeTestFailures()
            guard failures.isEmpty else {
                fputs("OpenAway background smoke test failed: \(failures.joined(separator: ", ")).\n", stderr)
                exit(EXIT_FAILURE)
            }
            print("OpenAway background smoke test passed.")
            return
        }
        OpenAwayApp.main()
    }
}

struct OpenAwayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}
