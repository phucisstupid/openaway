import Foundation

enum BreakShortcutEvent: Hashable {
    case started, finished
}

@MainActor
final class BreakShortcutRunner {
    private struct ActiveRun {
        let id: UUID
        let process: Process
        let timeoutTask: Task<Void, Never>
    }

    private var running: [BreakShortcutEvent: ActiveRun] = [:]
    private let timeoutSeconds: TimeInterval

    init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = timeoutSeconds
    }

    func run(_ name: String, event: BreakShortcutEvent, completion: @escaping @MainActor @Sendable (String) -> Void) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard running[event] == nil else {
            completion("Waiting for \(trimmed) to finish in Shortcuts.")
            return
        }
        let runID = UUID()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", "--", trimmed]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let succeeded = process.terminationReason == .exit && process.terminationStatus == 0
            Task { @MainActor [weak self] in
                guard let self, self.running[event]?.id == runID else { return }
                let active = self.running.removeValue(forKey: event)
                active?.timeoutTask.cancel()
                completion(
                    succeeded
                        ? "Ran \(trimmed)."
                        : "Couldn’t run \(trimmed). Check its name and permissions in Shortcuts.")
            }
        }
        let timeoutNanoseconds = UInt64(max(0.1, timeoutSeconds) * 1_000_000_000)
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            guard !Task.isCancelled, let self, self.running[event]?.id == runID else { return }
            let active = self.running.removeValue(forKey: event)
            if active?.process.isRunning == true {
                active?.process.terminate()
            }
            completion("Timed out waiting for \(trimmed) in Shortcuts.")
        }
        running[event] = ActiveRun(id: runID, process: process, timeoutTask: timeoutTask)
        do {
            try process.run()
        } catch {
            running.removeValue(forKey: event)?.timeoutTask.cancel()
            completion("Couldn’t start the Shortcuts app. \(error.localizedDescription)")
        }
    }

    func cancelAll() {
        for (_, active) in running {
            active.timeoutTask.cancel()
            if active.process.isRunning { active.process.terminate() }
        }
        running.removeAll()
    }
}
