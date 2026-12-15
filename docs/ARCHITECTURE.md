# Architecture

OpenAway has two Swift Package Manager targets and no external dependencies.

## Timer engine

`OpenAwayCore` depends only on Foundation. `AppSettings` owns the version-tolerant
Codable preferences and validates ranges. `BreakEngine` is a value-type state
machine with four phases: focusing, preparing, resting, and paused.

The engine accepts an explicit date for every transition. Active timers use a
deadline, rather than subtracting one second for each callback. A late callback
therefore updates the countdown accurately. Pausing stores the remaining duration
and suspended phase. Completion starts the next focus interval at the observed time,
so a delayed callback never creates a burst of missed breaks.

Scheduled breaks always enter a five-second preparing phase, including after a
late callback. `tick` and `resume` accept an `allowAutomaticBreak` input from the
host. At zero, preparing remains active until that input allows a break; only then
does the full rest duration begin. Explicit manual breaks bypass this gate.
Reducing the interval during a warning preserves its remaining five-second notice,
including while paused. Duration edits retain active rest already elapsed, even
when the new duration is shorter, so history and subsequent edits remain accurate.

Transitions return events for heads-up, break start, and break end. Incomplete
breaks are recorded separately from completed breaks. Only completed short breaks
advance the longer-break cadence. The engine has no knowledge of windows, system
idle time, sound, or persistence.

A new installation starts with a 20-second eye break every 20 minutes. Users
can opt in to long breaks, blink reminders and posture reminders.
Preferences retain saved
choices, including the old enabled default for long breaks in files that predate
that toggle. Reset to Defaults uses the new defaults and retains break history.

## Application model

`AppModel` runs on the main actor. A half-second pulse advances active timers and
publishes engine state only when the countdown second or phase changes, avoiding
redundant updates across every observed view. The timer has 50 milliseconds of
tolerance for wakeup coalescing. While paused, it checks for resume conditions and
reminder expiry without publishing unchanged engine state. Day or calendar changes
still refresh Activity while paused. It converts system conditions into pause reasons,
with system/display sleep, screen lock, and manual pause taking priority over
foreground-app exclusion, meeting/media activity, and idle detection. Idle detection is disabled during
rest, since looking away is the purpose of a break. System or display sleep also
marks focus as away when idle pausing is enabled. Once sleep, lock, and other pause
conditions clear, the fresh-timer preference resets focus; active breaks resume
their remaining duration instead.
Foreground-app exclusion queries run only when the exclusion list is nonempty.

The automatic-break gate uses public CoreGraphics input-idle timing and AppKit's
current mouse-button bitmask, including side buttons. It requires three seconds
without activity and does not install an event tap
or read keys. The advance popup is derived from the preparing phase, so it persists
through activity and returns after pause or preview. Blink and posture reminders
and their previews expire after 1.5 seconds.

Settings and bounded history are JSON-encoded into the app's UserDefaults domain.
The launch-at-login setting uses ServiceManagement; failures are exposed in
General. A preview is independent presentation state and does not alter
the timer or create activity records.

Completed-break counts and rest durations are grouped by calendar day and cached
until history or the current calendar changes. Queries use fresh day boundaries,
so totals still roll over at midnight. The latest eight records are sorted and
cached until history changes, including history restored out of date order.

## Native presentation

`AppDelegate` owns the menu bar item, dashboard window, reminder panel, and an
overlay window per display. Overlay windows join Spaces and support native
full-screen apps. Two distinct Escape presses within two seconds, or the visible Skip button, allow dismissal. The prior
application is restored after the break when appropriate. Changes to the display
configuration rebuild overlays.
New break windows, including previews, fade in together over 0.55 seconds with a
native ease-in/ease-out curve. Reduce Motion uses a brief 0.12-second opacity fade.
Keyboard handling is active throughout the transition; dismissing a break closes
its windows immediately without waiting for the entrance animation.
General, the menu bar and the advance reminder share a timer description.
The menu bar uses a template SF Symbol and an optional countdown. Its menu
updates the summary while open. General and the menu offer the same pause
choices of 5 minutes, 15 minutes, 1 hour, until the next local midnight or
until manually resumed. Timed pauses show their resume time. Shift-Command-P
pauses indefinitely or resumes a manual pause. Automatic pauses show their reason.
Preview and pause states prevent starting a replacement break. The Settings
command opens General.

Blur mode uses an active `NSVisualEffectView` with `behindWindow` blending in clear,
nonopaque break windows. The desktop is never captured. Full-screen breaks center the message and
countdown on a dimmed background, with controls and an Escape hint below.
A clock above the message shows local time in the Mac’s preferred hour format.
It updates every minute, independently of the break countdown. Eye breaks,
long breaks and both inline and full-screen previews use the same clock.
Compact displays use smaller type. The reminder panel cannot become key or main,
keeping the foreground application's typing focus. Blink and posture reminders
pair a short prompt with a static SF Symbol at the center of the current display
and let clicks pass through.
The advance break popup stays at the top center during the warning and wait.
A system symbol and headline show the countdown or idle state. A native control
group keeps the three snooze choices beside the Start Now button. The panel
uses system glass or a solid background with Reduce Transparency and keeps
the controls readable without taking keyboard focus.

Desktop blur is the default background; removed landscape themes migrate to it.
Legacy wallpaper preferences migrate to Image. Legacy User Image preferences
migrate to Image with zero blur to preserve their sharp appearance. Image applies
a saved blur radius from 0–80 points, defaulting to 0; zero keeps the image sharp.
It does not read system wallpaper or capture the screen.
The native image picker validates images with AppKit and atomically saves a local
copy in the app's Application Support directory. The settings store its path and
original name, and `AppModel` caches the decoded image. `BreakBackgroundView` fills
each break overlay's display and dims pictures for text contrast. The native image
smoke check uses the same renderer. Missing pictures fall back to desktop blur.
Removing a picture or resetting settings clears the cached image and local copy.

The dashboard uses `NSSplitViewController` with a full-height sidebar
`NSSplitViewItem`, compact settings groups, and Swift Charts. AppKit owns the
sidebar material, rounded glass on macOS 26+, and native window-control layout.
The sidebar header sits below the native window controls. The detail pane uses
the standard top, side, and bottom margins of a native grouped form.
The 200-point sidebar uses a native SwiftUI `List(selection:)` with `.sidebar`
style for General, Breaks, Wellness Reminders, Automation, Keyboard Shortcuts,
Activity, and About. General opens by default. It starts with the current timer
and a schedule summary that opens Breaks. Launch at login, appearance, the break
screen, and sounds follow. The inline preview uses the same content as a
full-screen preview and supports both eye and long breaks. Breaks shows eye
break timing above optional long breaks. Wellness Reminders groups blink and
posture controls. Automation holds automatic pause settings.
Each page uses native controls and keeps dependent fields visible when disabled.
Image shows choose/change image controls and a continuous native slider without
tick marks that updates the blur live and saves the selected amount. The zero
endpoint is labeled None.
Keyboard Shortcuts lists the app's
commands in their own grouped forms. About shows the app identity, version from
the bundle, a short description, and a native link to the OpenAway GitHub repository.
Activity shows today's completed breaks, rest time, and current streak. A weekly
chart appears when at least one break was completed in the last seven days.
Recent breaks shows up to eight records with their durations and statuses.
Totals count completed breaks, while recent history also includes breaks ended
early. The final form group contains Clear History…, which requires destructive
confirmation and is disabled when history is empty.
The window opens at 740 points wide and up to 780 points tall, bounded by
the available area. AppKit restores the saved position and size. The minimum
window width is 740 points and the minimum detail width is 522 points.
The selected sidebar
row identifies the current section without a repeated header in the detail pane.
The sidebar, settings pages, and Activity remain scrollable; compact About centers
its content in the full detail pane. General and Activity use the system scroll
indicator. Reset to Defaults is the final option in General and preserves break history.
Liquid Glass uses the system glassEffect/button APIs on macOS 26+, with native
material and control fallbacks. Reminder surfaces and the inline preview use
concentric corners on macOS 26+. The reminder radius follows the inset and size
of its symbol or control group. Shared styles and background renderers
live in `Theme.swift`. Custom message editing uses a draft committed on submission
or focus loss, so validation does not interfere with typing spaces.
Closing the dashboard commits field editing and releases its SwiftUI controllers
and content. Reopening rebuilds the views in the same native window, preserving
its position and selected page.
The dashboard window ends native field editing on outside clicks without
consuming the click, so blank space clears focus and controls remain responsive.

## Verification

The XCTest suite exercises the pure core with synthetic dates. `test-core.sh`
executes those same test bodies with a Foundation assertion adapter when the
installed Command Line Tools do not include XCTest. It fails on any assertion
or undiscoverable test class; it is not a general-purpose XCTest replacement.

The bundled executable's `--smoke-test` checks transient app models and exits
before SwiftUI starts the window system. It covers the pause options, preview
isolation, Escape key repeat, countdown, reminder expiry and history. `--smoke-test --show-windows` also
checks real dashboard, reminder, and overlay lifecycles, including preview expiry. It
checks break entrance fades and dismissal during the transition, and simulates
sleep, lock, and foreground exclusion transitions. ActivityMonitor uses
passive CoreAudio/AVFoundation metadata; video classification
is an audio-based heuristic: muted video can be missed, while browser audio can
pause reminders. Wellness reminders fade without activating the app and honor Reduce Motion.
Dismissing a break warning hides it immediately.
Interactive smoke previews (`--smoke-test --interactive`) keep the half-second pulse and fade animations running
so reminders expire as they do in normal use.

Actual multi-monitor hardware behavior and
login-item approval still need manual validation on supported macOS versions.

## Releases

The shared build script renders `scripts/make-icon.swift` into a temporary iconset
and ICNS file, then bundles the ICNS before signing. Local and GitHub release
builds generate the same icon from source; generated icon files stay out of Git.
Release archive verification requires a nonempty bundled icon.

`release.yml` checks out the explicit tag ref, verifies its version, and tests the app on `macos-26`. It uses
`./scripts/build-app.sh` for a native arm64 build, verifies its architecture and
signature, and names the archive `OpenAway-macos-arm64.zip`. It then runs the
same script with `--universal` to produce `OpenAway-macos-universal.zip` and
publishes both ZIPs with their SHA256 files.
A separate `create-dmg` job downloads and verifies the universal ZIP, then uses
the latest published `create-dmg/create-dmg` release, resolved at packaging time,
to package the same ad-hoc signed app in
`OpenAway-macos-universal.dmg`. The shell tool receives a staging folder containing
only the app; it sets a Finder layout with the app and an Applications shortcut.
It leaves the app's extension visibility unchanged to avoid adding Finder metadata
that would invalidate strict signature verification.
It verifies the mounted signature,
arm64/x86_64 architectures, and Applications link before uploading the DMG and
its SHA256 without overwriting existing assets. A `dmg_only` manual dispatch adds
these assets to an existing release without rebuilding or replacing the ZIP.
Recovery accepts the legacy `OpenAway-macos.zip` name and refuses to overwrite
either legacy or explicitly named universal DMG assets.
Local builds continue to produce only the app and ZIP.

The cask and its updater live in `phucisstupid/homebrew-tap`.
That repository's hourly `Update OpenAway cask` workflow on `macos-26`
checks out the tap's default branch,
downloads the published arm64 ZIP and checksum, and verifies the checksum,
bundle version, signature, and exact arm64 architecture before committing the
cask version, checksum, arm64 asset URL, and Apple Silicon architecture requirement
together using the tap's Actions token. Both release runs and cask updates queue
pending work instead of replacing it. The cask accepts only published stable
releases; the updater compares numeric versions to skip downgrades, independently
of GitHub's Latest marker. It skips unchanged files and never force-pushes.
A manual dispatch in the tap accepts an existing tag, requires the arm64 assets,
and performs the same bundle verification without changing the release.
The updater and offline workflow checks run in the tap's branch CI and before
every cask synchronization. GitHub can disable schedules after 60 days of
repository inactivity; the workflow can be re-enabled and dispatched manually.
This app repository keeps a `tap_migrations.json` entry for the former
`phucisstupid/openaway` tap.
