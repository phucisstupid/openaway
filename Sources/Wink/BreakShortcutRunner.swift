import Foundation

enum BreakShortcutEvent: Hashable {
    case started, finished
}

@MainActor
final class BreakShortcutRunner {
    private struct ActiveRun {
        let id: UUID
        let name: String
        let process: Process
        let timeoutTask: Task<Void, Never>
    }

    nonisolated private static let defaultTimeoutNanoseconds: UInt64 = 30 * 1_000_000_000
    private let executableURL: URL
    private let argumentsBuilder: @Sendable (String) -> [String]
    private let timeoutNanoseconds: UInt64
    private var running: [BreakShortcutEvent: ActiveRun] = [:]

    init(
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/shortcuts"),
        argumentsBuilder: @escaping @Sendable (String) -> [String] = { ["run", "--", $0] },
        timeoutNanoseconds: UInt64 = BreakShortcutRunner.defaultTimeoutNanoseconds
    ) {
        self.executableURL = executableURL
        self.argumentsBuilder = argumentsBuilder
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    func run(_ name: String, event: BreakShortcutEvent, completion: @escaping @MainActor @Sendable (String) -> Void) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let active = running[event] {
            completion("Waiting for \(active.name) to finish in Shortcuts.")
            return
        }
        let runID = UUID()
        let process = Process()
        process.executableURL = executableURL
        process.arguments = argumentsBuilder(trimmed)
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
        let timeout = timeoutNanoseconds
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled, let self, let active = self.running[event], active.id == runID else { return }
            // If the child already exited, let its queued terminationHandler deliver the real exit status.
            guard active.process.isRunning else { return }
            self.running.removeValue(forKey: event)
            active.process.terminationHandler = nil
            active.process.terminate()
            completion("Timed out waiting for \(trimmed) in Shortcuts.")
        }
        running[event] = ActiveRun(id: runID, name: trimmed, process: process, timeoutTask: timeoutTask)
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            running.removeValue(forKey: event)?.timeoutTask.cancel()
            completion("Couldn’t start the Shortcuts app. \(error.localizedDescription)")
        }
    }

    func cancelAll() {
        for (_, active) in running {
            active.timeoutTask.cancel()
            active.process.terminationHandler = nil
            if active.process.isRunning { active.process.terminate() }
        }
        running.removeAll()
    }

    static func smokeCheck() -> Bool {
        func waitUntil(timeout: TimeInterval = 2.0, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            return condition()
        }

        // Launch failure cleans up running state and reports error.
        let missingRunner = BreakShortcutRunner(
            executableURL: URL(fileURLWithPath: "/nonexistent/wink-missing-shortcuts"),
            argumentsBuilder: { [$0] },
            timeoutNanoseconds: 500_000_000)
        var missingResult: String?
        missingRunner.run("Missing", event: .started) { missingResult = $0 }
        guard missingResult?.hasPrefix("Couldn’t start the Shortcuts app.") == true,
            missingRunner.running.isEmpty
        else { return false }

        // Successful exit and non-zero exit both report expected messages and release slots.
        let okRunner = BreakShortcutRunner(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            argumentsBuilder: { _ in [] },
            timeoutNanoseconds: 2_000_000_000)
        var okResult: String?
        okRunner.run("  Start Break  ", event: .started) { okResult = $0 }
        guard waitUntil({ okResult != nil }), okResult == "Ran Start Break.", okRunner.running.isEmpty else {
            return false
        }

        let failRunner = BreakShortcutRunner(
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            argumentsBuilder: { _ in [] },
            timeoutNanoseconds: 2_000_000_000)
        var failResult: String?
        failRunner.run("Broken", event: .finished) { failResult = $0 }
        guard waitUntil({ failResult != nil }),
            failResult == "Couldn’t run Broken. Check its name and permissions in Shortcuts.",
            failRunner.running.isEmpty
        else { return false }

        // Stalled process rejects overlapping same-event runs, times out, and terminates cleanly.
        let timeoutRunner = BreakShortcutRunner(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            argumentsBuilder: { _ in ["5"] },
            timeoutNanoseconds: 80_000_000)
        defer { timeoutRunner.cancelAll() }
        var timedOutResult: String?
        timeoutRunner.run("SlowStart", event: .started) { timedOutResult = $0 }
        guard let stalledProcess = timeoutRunner.running[.started]?.process else { return false }
        var busyResult: String?
        timeoutRunner.run("DifferentName", event: .started) { busyResult = $0 }
        guard busyResult == "Waiting for SlowStart to finish in Shortcuts." else { return false }
        guard waitUntil({ timedOutResult != nil }),
            timedOutResult == "Timed out waiting for SlowStart in Shortcuts.",
            timeoutRunner.running[.started] == nil,
            waitUntil({ !stalledProcess.isRunning })
        else { return false }

        // Independent events run concurrently, and cancelAll() terminates them and suppresses stale completions.
        let cancelRunner = BreakShortcutRunner(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            argumentsBuilder: { _ in ["5"] },
            timeoutNanoseconds: 5_000_000_000)
        defer { cancelRunner.cancelAll() }
        var cancelledStartResult: String?
        var cancelledFinishResult: String?
        cancelRunner.run("SlowStart", event: .started) { cancelledStartResult = $0 }
        cancelRunner.run("SlowEnd", event: .finished) { cancelledFinishResult = $0 }
        guard let startedProcess = cancelRunner.running[.started]?.process,
            let finishedProcess = cancelRunner.running[.finished]?.process
        else { return false }
        cancelRunner.cancelAll()
        guard cancelRunner.running.isEmpty,
            waitUntil({ !startedProcess.isRunning && !finishedProcess.isRunning }),
            cancelledStartResult == nil,
            cancelledFinishResult == nil
        else { return false }
        return true
    }
}
