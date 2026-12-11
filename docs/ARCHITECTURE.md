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
General → Application. A preview is independent presentation state and does not alter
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
The status menu's normal heading is OpenAway followed by the bundle version.
It opens General through Settings and labels its reminder toggle Pause or Resume.
It has no duplicate Open OpenAway command.
The menu bar button updates its title and tooltip only when their text changes,
avoiding redundant native layout and redraw work on the half-second pulse.

Blur mode uses an active `NSVisualEffectView` with `behindWindow` blending in clear,
nonopaque break windows. The desktop is never captured. The centered glass panel holds the break type, message, and countdown.
On large displays the panel grows to 860 points wide, with a headline up to 78
points and a 70-point countdown. Compact displays use smaller type and insets.
The current time sits above the panel and break controls sit below it. The reminder panel cannot
become key or main, keeping the foreground application's typing focus.
Blink and posture reminders show only a circular gradient icon at the center of
the current display and let clicks pass through. Native SwiftUI paths animate a
blink using only inward-facing chevrons: their upper and lower strokes move
vertically in a 0.4-second cycle, closing fully into straight lines, with narrow
lid openings and space between the eyes. Posture shows a minimal seated figure
on a fixed chair, straightening its back in 0.8 seconds, then holding upright.
Both use the same gradient and dark strokes. Reduce Motion keeps both icons still.
The advance break popup stays at the top center during the warning and wait.
Its message wraps above a single row of full-size Start now and snooze buttons.
Its SwiftUI content uses an active control appearance so enabled buttons stay
readable even though the panel does not take focus. Changes between the icon and
advance popup resize and reposition the same panel.
The warning's native buttons also highlight on hover, with animation disabled
when Reduce Motion is enabled.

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
The sidebar header sits below the native window controls. Settings forms start
at the top edge of the detail pane and keep their native side and bottom margins.
An inset divider separates the app icon and name from the navigation list.
The 200-point sidebar uses a native SwiftUI `List(selection:)` with `.sidebar`
style for General, Breaks, Wellness Reminders, Automation, Keyboard Shortcuts,
Activity, and About. General opens by default. It groups the focus timer,
appearance, break screen, sounds, and application preferences. The break screen
miniature uses the same panel as a full-screen preview and supports short and
long breaks. Breaks groups interval and duration controls, Wellness Reminders
groups blink and posture controls, and Automation holds automatic pause settings.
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
The window opens at 740 points wide, with a default
height of up to 900 points, bounded by the screen's available area. Restored windows
use the same opening width while keeping their saved position and height. Native
resizing remains available, with a 740-point minimum window width and a 522-point
minimum detail width.
The selected sidebar
row identifies the current section without a repeated header in the detail pane.
The sidebar, settings pages, and Activity remain scrollable; compact About centers
its content in the full detail pane. General and Activity use the system scroll
indicator. Reset to Defaults is the final option in General and preserves break history.
Liquid Glass uses the system glassEffect/button APIs on macOS 26+, with native
material/control fallbacks. SwiftUI views observe `AppModel`. Shared colors and background renderers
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
before SwiftUI starts the window system. `--smoke-test --show-windows` also
checks real dashboard, reminder, and overlay lifecycles, including preview expiry. It
checks break entrance fades and dismissal during the transition, and simulates
sleep, lock, and foreground exclusion transitions. ActivityMonitor uses
passive CoreAudio/AVFoundation metadata; video classification
is an audio-based heuristic: muted video can be missed, while browser audio can
pause reminders. The floating
reminder panel fades/slides without activation and honors Reduce Motion.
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
