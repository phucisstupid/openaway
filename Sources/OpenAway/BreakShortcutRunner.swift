import Foundation

enum BreakShortcutEvent: Hashable {
    case started, finished
}

@MainActor
final class BreakShortcutRunner {
    private var running: [BreakShortcutEvent: Process] = [:]

    func run(_ name: String, event: BreakShortcutEvent, completion: @escaping (String) -> Void) {
        guard !name.isEmpty, running[event] == nil else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", "--", name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let succeeded = process.terminationReason == .exit && process.terminationStatus == 0
            Task { @MainActor [weak self] in
                self?.running.removeValue(forKey: event)
                completion(
                    succeeded ? "Ran \(name)." : "Couldn’t run \(name). Check its name and permissions in Shortcuts.")
            }
        }
        do {
            try process.run()
            running[event] = process
        } catch {
            completion("Couldn’t start the Shortcuts app. \(error.localizedDescription)")
        }
    }
}
