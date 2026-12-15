import AppKit

@objc(OpenAwayScriptCommand)
final class OpenAwayScriptCommand: NSScriptCommand {
    @MainActor static weak var model: AppModel?

    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let model = Self.model else {
                return fail("OpenAway is still starting.")
            }
            let event = withUnsafeBytes(of: commandDescription.appleEventCode.bigEndian) {
                String(decoding: $0, as: UTF8.self)
            }
            if model.engine.isStrictBreak && event != "RecS" && event != "RecE" {
                return fail("A strict break is in progress.")
            }
            if model.isQuietForRecording && ["Next", "Long", "Cust"].contains(event) {
                return fail("Breaks are paused for recording or display mirroring.")
            }
            switch event {
            case "On__": model.setRemindersEnabled(true)
            case "Off_": model.setRemindersEnabled(false)
            case "Rset": model.restartCycle()
            case "Next": model.startNextBreak()
            case "Long": model.startBreak(kind: .long)
            case "Cust":
                guard let duration = duration(in: 5...7200) else {
                    return fail("Use a break duration of 5 to 7200 seconds.")
                }
                guard model.canStartCustomBreak else { return fail("A break is already in progress.") }
                model.startCustomBreak(durationSeconds: duration, message: evaluatedArguments?["message"] as? String)
            case "Paus":
                let duration = duration(in: 1...86_400)
                if evaluatedArguments?["duration"] != nil, duration == nil {
                    return fail("Use a pause duration of 1 to 86400 seconds.")
                }
                model.pause(seconds: duration)
            case "Rsme": model.resume()
            case "RecS", "RecE":
                guard let name = evaluatedArguments?["sessionName"] as? String else {
                    return fail("Specify a recording session name.")
                }
                do {
                    try model.reportRecordingSession(name, active: event == "RecS")
                } catch {
                    return fail(error.localizedDescription)
                }
            case "Dlay":
                guard let duration = duration(in: 1...10_800) else {
                    return fail("Use a delay of 1 to 10800 seconds.")
                }
                guard model.canSnooze else { return fail("No snooze is available for this break.") }
                model.snooze(seconds: duration)
            case "Sets":
                model.selectedPage = "general"
                model.showDashboard()
            default: return fail("OpenAway doesn’t recognize this command.")
            }
            return nil
        }
    }

    private func duration(in range: ClosedRange<Int>) -> Int? {
        guard let seconds = evaluatedArguments?["duration"] as? Int, range.contains(seconds) else { return nil }
        return seconds
    }

    private func fail(_ message: String) -> Any? {
        scriptErrorNumber = -2700
        scriptErrorString = message
        return nil
    }

    @MainActor static func smokeCheck() -> Bool {
        guard let model else { return false }
        let suite = NSScriptSuiteRegistry.shared()
        let pause = suite.commandDescription(withAppleEventClass: 0x4f70_4177, andAppleEventCode: 0x5061_7573)
        let resume = suite.commandDescription(withAppleEventClass: 0x4f70_4177, andAppleEventCode: 0x5273_6d65)
        guard let pause = pause?.createCommandInstance() as? OpenAwayScriptCommand,
            let resume = resume?.createCommandInstance() as? OpenAwayScriptCommand
        else { return false }
        pause.arguments = ["duration": 60]
        _ = pause.execute()
        let paused = model.engine.phase == .paused && pause.scriptErrorNumber == 0
        _ = resume.execute()
        guard paused && model.engine.phase != .paused && resume.scriptErrorNumber == 0 else { return false }
        let beginRecording = suite.commandDescription(withAppleEventClass: 0x4f70_4177, andAppleEventCode: 0x5265_6353)
        let endRecording = suite.commandDescription(withAppleEventClass: 0x4f70_4177, andAppleEventCode: 0x5265_6345)
        guard let begin = beginRecording?.createCommandInstance() as? OpenAwayScriptCommand,
            let end = endRecording?.createCommandInstance() as? OpenAwayScriptCommand
        else { return false }
        begin.arguments = ["sessionName": "Smoke test"]
        end.arguments = ["sessionName": "Smoke test"]
        _ = begin.execute()
        let recording = model.isQuietForRecording && model.engine.phase == .paused && begin.scriptErrorNumber == 0
        _ = end.execute()
        return recording && !model.isQuietForRecording && model.engine.phase != .paused && end.scriptErrorNumber == 0
    }
}
