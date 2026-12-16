import AppKit

@objc(WinkScriptCommand)
final class WinkScriptCommand: NSScriptCommand {
    @MainActor static weak var model: AppModel?

    override func performDefaultImplementation() -> Any? {
        let event = withUnsafeBytes(of: commandDescription.appleEventCode.bigEndian) {
            String(decoding: $0, as: UTF8.self)
        }
        let durationArg = evaluatedArguments?["duration"] as? Int
        let hasDurationArg = evaluatedArguments?["duration"] != nil
        let messageArg = evaluatedArguments?["message"] as? String
        let sessionNameArg = evaluatedArguments?["sessionName"] as? String
        let errorMessage: String? = MainActor.assumeIsolated {
            Self.executeOnMainActor(
                event: event, durationArg: durationArg, hasDurationArg: hasDurationArg,
                messageArg: messageArg, sessionNameArg: sessionNameArg)
        }
        if let errorMessage {
            scriptErrorNumber = -2700
            scriptErrorString = errorMessage
        } else {
            scriptErrorNumber = 0
            scriptErrorString = nil
        }
        return nil
    }

    @MainActor
    private static func executeOnMainActor(
        event: String, durationArg: Int?, hasDurationArg: Bool, messageArg: String?, sessionNameArg: String?
    ) -> String? {
        guard let model = Self.model else {
            return "Wink is still starting."
        }
        if model.engine.isStrictBreak && event != "RecS" && event != "RecE" {
            return "A strict break is in progress."
        }
        if model.isQuietForRecording && ["Next", "Long", "Cust"].contains(event) {
            return "Breaks are paused for recording or display mirroring."
        }
        switch event {
        case "On__": model.setRemindersEnabled(true)
        case "Off_": model.setRemindersEnabled(false)
        case "Rset":
            guard model.canRestartCycle else {
                return "The timer can’t be restarted right now."
            }
            model.restartCycle()
        case "Next":
            guard model.canStartCustomBreak else {
                return "A break is already in progress."
            }
            model.startNextBreak()
        case "Long":
            guard model.canStartCustomBreak else {
                return "A break is already in progress."
            }
            model.startBreak(kind: .long)
        case "Cust":
            guard let duration = durationArg, (5...7200).contains(duration) else {
                return "Use a break duration of 5 to 7200 seconds."
            }
            guard model.canStartCustomBreak else {
                return "A break is already in progress."
            }
            model.startCustomBreak(durationSeconds: duration, message: messageArg)
        case "Paus":
            guard !model.isStopped || model.engine.hasActiveBreak else {
                return "Reminders are turned off."
            }
            let duration = durationArg.flatMap { (1...86_400).contains($0) ? $0 : nil }
            if hasDurationArg, duration == nil {
                return "Use a pause duration of 1 to 86400 seconds."
            }
            model.pause(seconds: duration)
        case "Rsme": model.resume()
        case "RecS", "RecE":
            guard let name = sessionNameArg else {
                return "Specify a recording session name."
            }
            do {
                try model.reportRecordingSession(name, active: event == "RecS")
            } catch {
                return error.localizedDescription
            }
        case "Dlay":
            guard let duration = durationArg, (1...10_800).contains(duration) else {
                return "Use a delay of 1 to 10800 seconds."
            }
            guard !model.isPreviewing, model.canSnooze else {
                return "No snooze is available for this break."
            }
            model.snooze(seconds: duration)
        case "Skip":
            guard model.canSkipUpcomingBreak else {
                return "No upcoming break can be skipped."
            }
            model.skipUpcomingBreak()
        case "Sets":
            model.coordinator?.showDashboard(page: "general")
        default: return "Wink doesn’t recognize this command."
        }
        return nil
    }

    @MainActor static func smokeCheck() -> Bool {
        let previousModel = Self.model
        let testModel = AppModel(persists: false, inputIdleSecondsProvider: { 0 })
        testModel.settings.pauseForMeetings = false
        testModel.settings.pauseForVideo = false
        testModel.settings.soundEnabled = false
        testModel.settings.idlePauseEnabled = false
        Self.model = testModel
        defer { Self.model = previousModel }

        let suite = NSScriptSuiteRegistry.shared()
        func run(_ code: OSType, arguments: [String: Any] = [:]) -> Int? {
            guard let desc = suite.commandDescription(withAppleEventClass: 0x5769_6e6b, andAppleEventCode: code),
                let cmd = desc.createCommandInstance() as? WinkScriptCommand
            else { return nil }
            cmd.arguments = arguments
            _ = cmd.execute()
            return cmd.scriptErrorNumber
        }
        func succeeded(_ code: OSType, arguments: [String: Any] = [:]) -> Bool {
            run(code, arguments: arguments) == 0
        }
        func rejected(_ code: OSType, arguments: [String: Any] = [:]) -> Bool {
            run(code, arguments: arguments).map { $0 != 0 } ?? false
        }

        let pause: OSType = 0x5061_7573
        let resume: OSType = 0x5273_6d65
        let beginRecording: OSType = 0x5265_6353
        let endRecording: OSType = 0x5265_6345
        let skip: OSType = 0x536b_6970
        let next: OSType = 0x4e65_7874
        let long: OSType = 0x4c6f_6e67
        let custom: OSType = 0x4375_7374
        let delay: OSType = 0x446c_6179
        let turnOff: OSType = 0x4f66_665f
        let turnOn: OSType = 0x4f6e_5f5f
        let restart: OSType = 0x5273_6574
        let showSettings: OSType = 0x5365_7473

        Self.model = nil
        guard rejected(pause) else { return false }
        Self.model = testModel

        guard rejected(pause, arguments: ["duration": 0]),
            rejected(pause, arguments: ["duration": 86_401]),
            succeeded(pause), testModel.engine.phase == .paused,
            succeeded(resume), testModel.engine.phase != .paused,
            succeeded(pause, arguments: ["duration": 60]), testModel.engine.phase == .paused,
            rejected(restart),
            succeeded(resume), testModel.engine.phase != .paused
        else { return false }

        guard rejected(beginRecording, arguments: ["sessionName": "   "]),
            rejected(beginRecording)
        else { return false }

        guard succeeded(beginRecording, arguments: ["sessionName": "Smoke test"]),
            testModel.isQuietForRecording, testModel.engine.phase == .paused,
            rejected(next),
            rejected(delay, arguments: ["duration": 120]),
            succeeded(endRecording, arguments: ["sessionName": "Smoke test"]),
            !testModel.isQuietForRecording, testModel.engine.phase != .paused
        else { return false }

        guard rejected(custom, arguments: ["duration": 4]),
            rejected(custom, arguments: ["duration": 7_201]),
            rejected(delay, arguments: ["duration": 0]),
            rejected(delay, arguments: ["duration": 10_801]),
            succeeded(turnOff), testModel.isStopped,
            rejected(pause, arguments: ["duration": 60]), !testModel.isManuallyPaused,
            rejected(delay, arguments: ["duration": 120]),
            rejected(skip),
            // One-off breaks while reminders are off can still be started and paused.
            succeeded(next), testModel.engine.hasActiveBreak,
            succeeded(pause, arguments: ["duration": 60]), testModel.engine.phase == .paused,
            succeeded(resume), testModel.engine.hasActiveBreak
        else { return false }
        testModel.skipBreak()
        guard succeeded(turnOn), !testModel.isStopped else { return false }

        testModel.previewBreak()
        guard rejected(restart), rejected(delay, arguments: ["duration": 120]), rejected(skip), testModel.isPreviewing
        else { return false }
        testModel.closePreview()

        guard succeeded(delay, arguments: ["duration": 120]),
            succeeded(skip),
            succeeded(custom, arguments: ["duration": 45, "message": "Stretch"]),
            testModel.engine.hasActiveBreak, testModel.displayBreakMessage == "Stretch",
            rejected(long)
        else { return false }
        testModel.skipBreak()
        guard succeeded(restart) else { return false }

        testModel.settings.breakPresentation.strictLockoutEnabled = true
        guard succeeded(next), testModel.engine.isStrictBreak,
            rejected(pause, arguments: ["duration": 60]),
            rejected(skip),
            rejected(delay, arguments: ["duration": 120]),
            rejected(turnOff),
            rejected(restart),
            rejected(showSettings),
            succeeded(beginRecording, arguments: ["sessionName": "Smoke test"]), testModel.isQuietForRecording,
            succeeded(endRecording, arguments: ["sessionName": "Smoke test"]), !testModel.isQuietForRecording
        else { return false }
        return true
    }
}
