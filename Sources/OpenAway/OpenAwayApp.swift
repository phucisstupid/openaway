import AppKit

@main
enum OpenAwayEntry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count > 1, arguments[1] == "--browser-bridge" {
            if arguments.count >= 3, let browser = SupportedBrowser(rawValue: arguments[2]) {
                BrowserNativeHost.run(for: browser)
            }
            return
        }
        if arguments.contains("--smoke-test") && !arguments.contains("--show-windows")
            && !arguments.contains("--interactive")
        {
            // Run before installing the app delegate or starting the reminder timer.
            let failures = AppModel.smokeTestFailures()
            guard failures.isEmpty else {
                fputs("OpenAway background smoke test failed: \(failures.joined(separator: ", ")).\n", stderr)
                exit(EXIT_FAILURE)
            }
            print("OpenAway background smoke test passed.")
            return
        }
        // AppDelegate owns the settings window and hosts its SwiftUI views.
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
