import Foundation
import XCTest

@testable import WinkCore

final class AppSettingsTests: XCTestCase {
    func testDefaultsImplementTwentyTwentyRule() {
        let settings = AppSettings()
        XCTAssertEqual(settings.breakIntervalMinutes, 20)
        XCTAssertEqual(settings.breakDurationSeconds, 20)
        XCTAssertFalse(settings.longBreakEnabled)
        XCTAssertTrue(settings.idlePauseEnabled)
        XCTAssertTrue(settings.pauseForMeetings)
        XCTAssertTrue(settings.pauseForVideo)
        XCTAssertFalse(settings.launchAtLogin)
        XCTAssertEqual(settings.breakTheme, "blur")
        XCTAssertNil(settings.breakImagePath)
        XCTAssertNil(settings.breakImageName)
        XCTAssertEqual(settings.breakImageBlurRadius, 0)
        XCTAssertEqual(settings.breakPresentation, BreakPresentationSettings())
        XCTAssertEqual(settings.breakSounds, BreakSoundSettings())
        XCTAssertFalse(settings.postureReminderEnabled)
        XCTAssertFalse(settings.blinkReminderEnabled)
        XCTAssertFalse(settings.recordScreenTime)
        XCTAssertTrue(settings.breakPresentation.showsClock)
        XCTAssertFalse(settings.breakSounds.playsStart)
        XCTAssertTrue(settings.soundEnabled && settings.breakSounds.playsEnd)
        XCTAssertEqual(settings.breakSounds.volume, 0.5)
        XCTAssertTrue(settings.wellnessPresentation.followsPointer)
    }

    func testSavedLongBreakChoiceOverridesTheDefault() throws {
        for enabled in [true, false] {
            var settings = AppSettings()
            settings.longBreakEnabled = enabled
            let data = try JSONEncoder().encode(settings)
            let restored = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(restored.longBreakEnabled, enabled)
        }
    }

    func testNormalizationSafelyBoundsExtremeInputs() {
        var settings = AppSettings()
        settings.breakIntervalMinutes = Int.min
        settings.breakDurationSeconds = Int.max
        settings.longBreakEvery = 0
        settings.longBreakDurationMinutes = Int.max
        settings.idleThresholdMinutes = -1
        settings.blinkIntervalMinutes = Int.max
        settings.postureIntervalMinutes = Int.min
        settings.normalize()
        XCTAssertEqual(settings.breakIntervalMinutes, 1)
        XCTAssertEqual(settings.breakDurationSeconds, 600)
        XCTAssertEqual(settings.longBreakEvery, 1)
        XCTAssertEqual(settings.longBreakDurationMinutes, 60)
        XCTAssertEqual(settings.idleThresholdMinutes, 1)
        XCTAssertEqual(settings.blinkIntervalMinutes, 60)
        XCTAssertEqual(settings.postureIntervalMinutes, 1)
    }

    func testNormalizationSanitizesDisplaySettingsAndDeduplicatesExclusions() {
        var settings = AppSettings()
        settings.appearance = "invalid"
        settings.breakTheme = "invalid"
        settings.breakMessage = " \n "
        settings.excludedBundleIDs = [" com.apple.Keynote ", "", "com.apple.Keynote", "com.apple.Terminal"]
        settings.normalize()
        XCTAssertEqual(settings.appearance, "system")
        XCTAssertEqual(settings.breakTheme, "blur")
        XCTAssertEqual(settings.breakMessage, "Look into the distance")
        XCTAssertEqual(settings.excludedBundleIDs, ["com.apple.Keynote", "com.apple.Terminal"])
        settings.breakMessage = String(repeating: "🌿", count: 200)
        settings.normalize()
        XCTAssertEqual(settings.breakMessage.count, 160)
    }

    func testOlderSettingsDecodeWithNewDefaultsAndNormalizeValues() throws {
        let data = Data(
            #"{"breakIntervalMinutes":10,"breakDurationSeconds":-4,"wellnessPresentation":{"blink":{"position":"topRight","size":"large"}}}"#
                .utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.breakIntervalMinutes, 10)
        XCTAssertEqual(settings.breakDurationSeconds, 5)
        XCTAssertEqual(settings.breakTheme, "blur")
        XCTAssertNil(settings.breakImagePath)
        XCTAssertNil(settings.breakImageName)
        XCTAssertEqual(settings.breakImageBlurRadius, 0)
        XCTAssertTrue(settings.breakPresentation.showsClock)
        XCTAssertEqual(settings.breakPresentation.display, "all")
        XCTAssertFalse(settings.breakPresentation.holdUntilEnded)
        XCTAssertEqual(settings.breakSounds.pair, .glass)
        XCTAssertFalse(settings.breakSounds.playsStart)
        XCTAssertTrue(settings.breakSounds.playsEnd)
        XCTAssertTrue(settings.longBreakEnabled)
        XCTAssertTrue(settings.pauseForMeetings)
        XCTAssertTrue(settings.pauseForVideo)
        XCTAssertTrue(settings.wellnessPresentation.followsPointer)
        XCTAssertEqual(settings.wellnessPresentation.blink.position, .topRight)
        XCTAssertEqual(settings.wellnessPresentation.blink.size, .large)
    }

    func testSettingsAndHistoryRoundTrip() throws {
        var settings = AppSettings()
        settings.breakMessage = "Let your eyes wander."
        settings.excludedBundleIDs = ["com.apple.Keynote"]
        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        settings.breakPresentation.longBreakMessage = "Stand and stretch."
        settings.breakPresentation.display = UUID().uuidString
        settings.breakPresentation.showsClock = false
        settings.breakPresentation.showsTitle = false
        settings.breakPresentation.holdUntilEnded = true
        settings.breakSounds.pair = .soft
        settings.breakSounds.volume = 1
        settings.breakSounds.playsStart = true
        settings.postureReminderEnabled = true
        settings.recordScreenTime = true
        settings.breakSounds.customEndName = "Chime.aiff"
        settings.wellnessPresentation.followsPointer = false
        settings.wellnessPresentation.posture.position = .topLeft
        var reminder = CustomWellnessReminder()
        reminder.message = "Drink water."
        reminder.icon = "drop"
        reminder.intervalMinutes = 10
        reminder.tone = .ping
        reminder.appearance.position = .topRight
        settings.customWellnessReminders = [reminder]
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: encoded), settings)

        let record = BreakRecord(
            date: Date(timeIntervalSince1970: 100), durationSeconds: 20, kind: .short, completed: true)
        let history = try JSONEncoder().encode([record])
        XCTAssertEqual(try JSONDecoder().decode([BreakRecord].self, from: history), [record])
    }

    func testAdaptivePausePreferencesDecodePartialSettings() throws {
        let data = Data(
            #"""
            {
              "excludedBundleIDs": ["org.example.Game"],
              "adaptivePause": {
                "pauseForCalendar": true,
                "selectedCalendarIDs": [],
                "resumeDelaySeconds": 900,
                "fullscreenOnlyBundleIDs": ["org.example.Game", "org.example.Other"]
              }
            }
            """#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertTrue(settings.adaptivePause.pauseForCalendar)
        XCTAssertFalse(settings.adaptivePause.pauseForGames)
        XCTAssertFalse(settings.adaptivePause.videoFrontmostOnly)
        XCTAssertFalse(settings.adaptivePause.keepWellnessReminders)
        XCTAssertEqual(settings.adaptivePause.selectedCalendarIDs, [])
        XCTAssertEqual(settings.adaptivePause.resumeDelaySeconds, 300)
        XCTAssertEqual(settings.adaptivePause.fullscreenOnlyBundleIDs, ["org.example.Game"])
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: encoded), settings)
    }

    func testBlurThemeRoundTripsAndObsoleteHeadsUpSettingIsIgnored() throws {
        let data = Data(#"{"breakTheme":"blur","headsUpSeconds":300}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.breakTheme, "blur")
        XCTAssertEqual(BreakEngine.headsUpSeconds, 5)
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: encoded), settings)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("headsUpSeconds"))
    }

    func testLegacyPictureThemeKeepsImageAndSharpAppearance() throws {
        let data = Data(
            #"{"breakTheme":"picture","breakImagePath":"/Users/example/Library/Application Support/Wink/BreakImage.jpg","breakImageName":"Mountain.jpg","breakImageBlurRadius":48}"#
                .utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.breakTheme, "blurImage")
        XCTAssertEqual(settings.breakImageBlurRadius, 0)
        XCTAssertEqual(settings.breakImagePath, "/Users/example/Library/Application Support/Wink/BreakImage.jpg")
        XCTAssertEqual(settings.breakImageName, "Mountain.jpg")
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: encoded), settings)
    }

    func testBlurImageThemeAndRadiusRoundTrip() throws {
        var settings = AppSettings()
        settings.breakTheme = "blurImage"
        settings.breakImageBlurRadius = 47.5
        settings.normalize()
        XCTAssertEqual(settings.breakTheme, "blurImage")
        XCTAssertEqual(settings.breakImageBlurRadius, 47.5)
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: encoded), settings)
    }

    func testLegacyWallpaperThemeMigratesToBlurImage() throws {
        let data = Data(#"{"breakTheme":"wallpaper"}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.breakTheme, "blurImage")
        XCTAssertEqual(settings.breakImageBlurRadius, 0)
    }

    func testImageBlurRadiusClampsAndRejectsNonfiniteValues() {
        for (input, expected) in [
            (-1.0, 0.0), (81.0, 80.0), (0.0, 0.0), (80.0, 80.0),
            (Double.nan, 0.0), (Double.infinity, 0.0), (-Double.infinity, 0.0),
        ] {
            var settings = AppSettings()
            settings.breakImageBlurRadius = input
            settings.normalize()
            XCTAssertEqual(settings.breakImageBlurRadius, expected)
        }
    }

    func testRemovedBuiltInThemesInOlderSettingsMigrateToBlur() throws {
        for theme in ["grove", "ocean", "dusk"] {
            let data = try JSONSerialization.data(withJSONObject: ["breakTheme": theme])
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(settings.breakTheme, "blur")
            XCTAssertNil(settings.breakImagePath)
            XCTAssertNil(settings.breakImageName)
        }
    }

    func testInvalidDecodedThemeFallsBackToBlur() throws {
        let data = Data(#"{"breakTheme":"unknown"}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.breakTheme, "blur")
    }

    func testBreakPresentationAndSoundSettingsToleratePartialOrUnknownValues() throws {
        let data = Data(
            #"{ "breakPresentation": { "style": "unknown", "timer": "hidden", "display": "unknown", "longBreakMessage": "  " }, "breakSounds": { "pair": "unknown", "volume": 2 } }"#
                .utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.breakPresentation.display, "all")
        XCTAssertEqual(settings.breakPresentation.longBreakMessage, "Stand up and stretch")
        XCTAssertTrue(settings.breakPresentation.showsClock)
        XCTAssertTrue(settings.breakPresentation.showsTitle)
        XCTAssertEqual(settings.breakSounds.pair, .glass)
        XCTAssertEqual(settings.breakSounds.volume, 1)
        XCTAssertTrue(settings.breakSounds.playsEnd)
    }

    func testLegacyBreakStylesAreDroppedWhenSettingsAreSaved() throws {
        for style in ["cover", "split", "notification"] {
            let data = Data(
                #"{"breakPresentation":{"style":"\#(style)","display":"active","timer":"progress"}}"#.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(settings.breakPresentation.display, "active")
            let encoded = try JSONEncoder().encode(settings.breakPresentation)
            let preferences = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            XCTAssertEqual(preferences?["display"] as? String, "active")
            XCTAssertNil(preferences?["style"])
            XCTAssertNil(preferences?["timer"])
        }
    }

    func testLegacyMenuBarVisibilityIsIgnoredAndDroppedOnSave() throws {
        let data = Data(#"{"showCountdownInMenuBar":false,"appearance":"dark","breakIntervalMinutes":35}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.appearance, "dark")
        XCTAssertEqual(settings.breakIntervalMinutes, 35)
        let encoded = try JSONEncoder().encode(settings)
        let preferences = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        XCTAssertNil(preferences?["showCountdownInMenuBar"])
    }

    func testLegacyBreakTimersAreDroppedWhenSettingsAreSaved() throws {
        for timer in ["hidden", "progress", "countdown", "unknown"] {
            let data = Data(
                #"""
                {
                  "breakPresentation": {
                    "timer": "\#(timer)", "display": "active", "showsClock": false,
                    "showsTitle": false, "holdUntilEnded": true, "strictLockoutEnabled": true
                  }
                }
                """#.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(settings.breakPresentation.display, "active")
            XCTAssertFalse(settings.breakPresentation.showsClock)
            XCTAssertFalse(settings.breakPresentation.showsTitle)
            XCTAssertTrue(settings.breakPresentation.holdUntilEnded)
            XCTAssertTrue(settings.breakPresentation.strictLockoutEnabled)
            let encoded = try JSONEncoder().encode(settings.breakPresentation)
            let preferences = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            XCTAssertNil(preferences?["timer"])
            XCTAssertEqual(preferences?["display"] as? String, "active")
            XCTAssertEqual(preferences?["showsClock"] as? Bool, false)
            XCTAssertEqual(preferences?["showsTitle"] as? Bool, false)
            XCTAssertEqual(preferences?["holdUntilEnded"] as? Bool, true)
            XCTAssertEqual(preferences?["strictLockoutEnabled"] as? Bool, true)
        }
    }

    func testLegacyRandomizedBreakTitlesMigrateOnlyWithoutCustomMessages() throws {
        let oldLists = Data(
            #"""
            {"breakMessage":"Look up. Breathe out.","breakPresentation":{"longBreakMessage":"Time to stretch.",
            "randomShortTitles":true,"shortTitles":[""," Breathe. ","Look away."],"randomLongTitles":true,
            "longTitles":[" Stretch. "]}}
            """#
            .utf8)
        let migrated = try JSONDecoder().decode(AppSettings.self, from: oldLists)
        XCTAssertEqual(migrated.breakMessage, "Breathe.")
        XCTAssertEqual(migrated.breakPresentation.longBreakMessage, "Stretch.")

        let oldFixedMessages = Data(
            #"{"breakMessage":"Rest your eyes.","breakPresentation":{"longBreakMessage":"Take a walk.","randomShortTitles":true,"shortTitles":["Breathe."],"randomLongTitles":true,"longTitles":["Stretch."]}}"#
                .utf8)
        let preserved = try JSONDecoder().decode(AppSettings.self, from: oldFixedMessages)
        XCTAssertEqual(preserved.breakMessage, "Rest your eyes.")
        XCTAssertEqual(preserved.breakPresentation.longBreakMessage, "Take a walk.")

        let oldDisabledLists = Data(
            #"{"breakPresentation":{"randomShortTitles":false,"shortTitles":["Breathe."],"longTitles":["Stretch."]}}"#
                .utf8)
        let defaults = try JSONDecoder().decode(AppSettings.self, from: oldDisabledLists)
        XCTAssertEqual(defaults.breakMessage, AppSettings().breakMessage)
        XCTAssertEqual(defaults.breakPresentation.longBreakMessage, BreakPresentationSettings().longBreakMessage)
    }

    func testCustomWellnessNormalizesTimingAndDeduplicatesIdentity() {
        var reminder = CustomWellnessReminder()
        reminder.intervalMinutes = -1
        reminder.message = " Drink water.  "
        reminder.icon = ""
        reminder.showsOnScreen = false
        var settings = AppSettings()
        settings.customWellnessReminders = [reminder, reminder]
        settings.normalize()
        XCTAssertEqual(settings.customWellnessReminders.count, 1)
        XCTAssertEqual(settings.customWellnessReminders.first?.id, reminder.id)
        XCTAssertEqual(settings.customWellnessReminders.first?.intervalMinutes, 1)
        XCTAssertEqual(settings.customWellnessReminders.first?.message, "Drink water.")
        XCTAssertEqual(settings.customWellnessReminders.first?.icon, "leaf")
        XCTAssertEqual(settings.customWellnessReminders.first?.showsOnScreen, true)
    }

    func testEngineNormalizesSettingsAtEntry() {
        var settings = AppSettings()
        settings.breakIntervalMinutes = -20
        var engine = BreakEngine(settings: settings)
        XCTAssertEqual(engine.remainingSeconds, 60)
        settings.breakIntervalMinutes = Int.max
        engine.updateSettings(settings, now: Date())
        XCTAssertEqual(engine.settings.breakIntervalMinutes, 180)
    }

    func testLossyCollectionDecodingPreservesValidSettingsAndHistory() throws {
        let validPlanID = UUID()
        let validShortcut = ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.control, keyName: "A")
        let encodedShortcut = String(decoding: try JSONEncoder().encode(validShortcut), as: UTF8.self)
        let settingsData = Data(
            #"""
            {
              "breakIntervalMinutes": 35,
              "breakMessage": "Look across the room",
              "workSchedule": "corrupt",
              "plannedBreaks": [
                {"id": "\#(validPlanID.uuidString)", "title": "Lunch", "startMinute": 720, "durationMinutes": 20, "days": [2]},
                "bad-plan"
              ],
              "customWellnessReminders": [
                {"message": "Hydrate"},
                123
              ],
              "globalShortcuts": {
                "takeBreak": \#(encodedShortcut),
                "snooze": {"keyCode": "bad"}
              },
              "excludedBundleIDs": ["com.apple.Keynote", 42]
            }
            """#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: settingsData)
        XCTAssertEqual(settings.breakIntervalMinutes, 35)
        XCTAssertEqual(settings.breakMessage, "Look across the room")
        XCTAssertEqual(settings.plannedBreaks.count, 1)
        XCTAssertEqual(settings.plannedBreaks.first?.id, validPlanID)
        XCTAssertEqual(settings.customWellnessReminders.count, 1)
        XCTAssertEqual(settings.customWellnessReminders.first?.message, "Hydrate")
        XCTAssertEqual(settings.globalShortcuts, [ShortcutAction.takeBreak.rawValue: validShortcut])
        XCTAssertEqual(settings.excludedBundleIDs, ["com.apple.Keynote"])

        let historyData = Data(
            #"[{"date":10,"durationSeconds":20,"kind":"short","completed":true},{"bad":true}]"#.utf8)
        let history = try JSONDecoder().decode(LossyArray<BreakRecord>.self, from: historyData).elements
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.durationSeconds, 20)
        XCTAssertTrue(history.first?.completed == true)
    }

    func testCorruptAndNullJSONRecoveryAcrossSettingsPresentationAndHistory() throws {
        let validPlanID = UUID()
        let validReminderID = UUID()
        let validShortcut = ShortcutBinding(
            keyCode: 1, modifiers: ShortcutBinding.command | ShortcutBinding.shift, keyName: "S")
        let encodedShortcut = String(decoding: try JSONEncoder().encode(validShortcut), as: UTF8.self)
        let settingsData = Data(
            #"""
            {
              "breakIntervalMinutes": null,
              "workSchedule": null,
              "plannedBreaks": [
                null,
                {"id": "\#(validPlanID.uuidString)", "title": "Stretch", "startMinute": 600, "durationMinutes": 10, "days": [2, null, 4]},
                "corrupt"
              ],
              "customWellnessReminders": [
                null,
                {"id": "\#(validReminderID.uuidString)", "message": "Posture", "intervalMinutes": 20},
                "corrupt"
              ],
              "adaptivePause": {
                "requiresFocusToRun": true,
                "selectedCalendarIDs": null,
                "fullscreenOnlyBundleIDs": null,
                "resumeDelaySeconds": "bad"
              },
              "globalShortcuts": {
                "takeBreak": \#(encodedShortcut),
                "snooze": null,
                "skipUpcoming": "corrupt"
              },
              "excludedBundleIDs": [null, "  com.example.App  ", "", 99],
              "breakImagePath": null,
              "breakImageBlurRadius": null,
              "breakPresentation": {
                "timer": "unknown",
                "showsClock": "not-bool",
                "longBreakMessage": null,
                "strictLockoutEnabled": true
              },
              "breakSounds": {
                "pair": "soft",
                "playsStart": null,
                "volume": "loud"
              },
              "wellnessPresentation": {
                "followsPointer": "bad",
                "blink": null,
                "postureTone": "ping",
                "volume": null
              }
            }
            """#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: settingsData)
        XCTAssertEqual(settings.breakIntervalMinutes, 20)
        XCTAssertEqual(settings.plannedBreaks.count, 1)
        XCTAssertEqual(settings.plannedBreaks.first?.id, validPlanID)
        XCTAssertEqual(settings.plannedBreaks.first?.days, [.monday, .wednesday])
        XCTAssertEqual(settings.customWellnessReminders.count, 1)
        XCTAssertEqual(settings.customWellnessReminders.first?.id, validReminderID)
        XCTAssertTrue(settings.adaptivePause.requiresFocusToRun)
        XCTAssertNil(settings.adaptivePause.selectedCalendarIDs)
        XCTAssertEqual(settings.adaptivePause.resumeDelaySeconds, 0)
        XCTAssertEqual(settings.globalShortcuts, [ShortcutAction.takeBreak.rawValue: validShortcut])
        XCTAssertEqual(settings.excludedBundleIDs, ["com.example.App"])
        XCTAssertNil(settings.breakImagePath)
        XCTAssertEqual(settings.breakImageBlurRadius, 0)
        XCTAssertTrue(settings.breakPresentation.showsClock)
        XCTAssertTrue(settings.breakPresentation.strictLockoutEnabled)
        XCTAssertEqual(settings.breakSounds.pair, .soft)
        XCTAssertEqual(settings.breakSounds.volume, 0.5)
        XCTAssertTrue(settings.wellnessPresentation.followsPointer)
        XCTAssertEqual(settings.wellnessPresentation.postureTone, .ping)
        XCTAssertEqual(settings.wellnessPresentation.volume, 1.0)

        let historyData = Data(
            #"[null,{"date":25,"durationSeconds":30,"kind":"short","completed":true},{"date":"bad"},{"completed":true}]"#
                .utf8)
        let history = try JSONDecoder().decode(LossyArray<BreakRecord>.self, from: historyData).elements
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.durationSeconds, 30)
    }

    func testCorruptShortcutKeyCodeIsDroppedInsteadOfCoercedToZero() throws {
        let corruptBinding = Data(#"{"keyCode":"corrupt","modifiers":1,"keyName":"S"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(ShortcutBinding.self, from: corruptBinding))

        let validShortcut = ShortcutBinding(
            keyCode: 1, modifiers: ShortcutBinding.command | ShortcutBinding.shift, keyName: "S")
        let encodedShortcut = String(decoding: try JSONEncoder().encode(validShortcut), as: UTF8.self)
        let settingsData = Data(
            #"""
            {
              "globalShortcuts": {
                "takeBreak": \#(encodedShortcut),
                "snooze": {"keyCode": "corrupt", "modifiers": 1, "keyName": "S"}
              }
            }
            """#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: settingsData)
        XCTAssertEqual(settings.globalShortcuts, [ShortcutAction.takeBreak.rawValue: validShortcut])
    }

    func testAdaptivePauseSetFieldsDecodeLossilyAndPreserveNilVsEmptyCalendars() throws {
        let mixedData = Data(
            #"""
            {
              "excludedBundleIDs": ["com.apple.Keynote", "com.apple.Pages"],
              "adaptivePause": {
                "selectedCalendarIDs": ["cal-a", null, 123, "cal-b"],
                "fullscreenOnlyBundleIDs": ["com.apple.Keynote", null, 42]
              }
            }
            """#.utf8)
        let mixed = try JSONDecoder().decode(AppSettings.self, from: mixedData)
        XCTAssertEqual(mixed.adaptivePause.selectedCalendarIDs, Set(["cal-a", "cal-b"]))
        XCTAssertEqual(mixed.adaptivePause.fullscreenOnlyBundleIDs, Set(["com.apple.Keynote"]))

        let emptyCalendars = try JSONDecoder().decode(
            AdaptivePausePreferences.self, from: Data(#"{"selectedCalendarIDs":[]}"#.utf8))
        XCTAssertEqual(emptyCalendars.selectedCalendarIDs, Set<String>())

        let nilCalendars = try JSONDecoder().decode(
            AdaptivePausePreferences.self, from: Data(#"{"selectedCalendarIDs":null}"#.utf8))
        XCTAssertNil(nilCalendars.selectedCalendarIDs)

        let corruptCalendars = try JSONDecoder().decode(
            AdaptivePausePreferences.self, from: Data(#"{"selectedCalendarIDs":"corrupt"}"#.utf8))
        XCTAssertNil(corruptCalendars.selectedCalendarIDs)
    }

    func testSoundAndWellnessVolumeNormalizationRejectsNonFiniteAndClampsBounds() {
        for (input, expected) in [
            (-0.5, 0.0), (0.0, 0.0), (0.75, 0.75), (1.0, 1.0), (2.5, 1.0),
            (Double.nan, 0.5), (Double.infinity, 0.5), (-Double.infinity, 0.5),
        ] {
            var settings = AppSettings()
            settings.breakSounds.volume = input
            settings.normalize()
            XCTAssertEqual(settings.breakSounds.volume, expected)
        }
        for (input, expected) in [
            (-0.5, 0.0), (0.0, 0.0), (0.4, 0.4), (1.5, 1.0),
            (Double.nan, 1.0), (Double.infinity, 1.0), (-Double.infinity, 1.0),
        ] {
            var settings = AppSettings()
            settings.wellnessPresentation.volume = input
            settings.normalize()
            XCTAssertEqual(settings.wellnessPresentation.volume, expected)
        }
    }

    func testCorruptLongBreakEnabledFallsBackToOptInDefaultAndLimitsNormalize() throws {
        let legacyMissing = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(legacyMissing.longBreakEnabled)

        for payload in [#"{"longBreakEnabled":null}"#, #"{"longBreakEnabled":"yes"}"#] {
            let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(payload.utf8))
            XCTAssertFalse(decoded.longBreakEnabled)
        }

        let displayID = UUID()
        var settings = AppSettings()
        settings.snoozesPerBreak = -5
        settings.snoozesPerDay = 250
        settings.advanceSkipsPerDay = 120
        settings.breakStartShortcut = "  " + String(repeating: "a", count: 200) + "  "
        settings.breakEndShortcut = "  " + String(repeating: "b", count: 200) + "  "
        settings.breakPresentation.display = displayID.uuidString.lowercased()
        settings.customWellnessReminders = (0..<25).map { index in
            var reminder = CustomWellnessReminder()
            reminder.message = "Reminder \(index)"
            return reminder
        }
        settings.normalize()
        XCTAssertEqual(settings.snoozesPerBreak, 0)
        XCTAssertEqual(settings.snoozesPerDay, 99)
        XCTAssertEqual(settings.advanceSkipsPerDay, 99)
        XCTAssertEqual(settings.breakStartShortcut.count, 160)
        XCTAssertEqual(settings.breakEndShortcut.count, 160)
        XCTAssertEqual(settings.breakPresentation.display, displayID.uuidString)
        XCTAssertEqual(settings.customWellnessReminders.count, CustomWellnessReminder.limit)
    }

    func testShortcutBindingValidationEnforcesKeyCodeModifierAndNameBounds() {
        XCTAssertTrue(ShortcutBinding(keyCode: 127, modifiers: ShortcutBinding.control, keyName: "A").isValid)
        XCTAssertFalse(ShortcutBinding(keyCode: 128, modifiers: ShortcutBinding.control, keyName: "A").isValid)
        XCTAssertTrue(ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.option, keyName: "A").isValid)
        XCTAssertFalse(ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.command, keyName: "A").isValid)
        XCTAssertFalse(ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.shift, keyName: "A").isValid)
        XCTAssertTrue(
            ShortcutBinding(
                keyCode: 0, modifiers: ShortcutBinding.command | ShortcutBinding.shift, keyName: "A"
            ).isValid)
        let allModifiers = ShortcutBinding(keyCode: 0, modifiers: 15, keyName: "A")
        XCTAssertTrue(allModifiers.isValid)
        XCTAssertEqual(allModifiers.label, "⌃⌥⇧⌘A")
        XCTAssertFalse(ShortcutBinding(keyCode: 0, modifiers: 16, keyName: "A").isValid)
        XCTAssertFalse(ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.control, keyName: "").isValid)
        XCTAssertTrue(
            ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.control, keyName: String(repeating: "A", count: 12))
                .isValid)
        XCTAssertFalse(
            ShortcutBinding(keyCode: 0, modifiers: ShortcutBinding.control, keyName: String(repeating: "A", count: 13))
                .isValid)
    }
}
