# Architecture

Wink has two Swift Package Manager targets and no external dependencies.

## Timer engine

`WinkCore` depends only on Foundation. `AppSettings`, `BreakSchedule`, and
`ScreenTimeLog` own version-tolerant Codable decoding (using per-field
`decodeIfPresent` defaults plus `LossyArray`/`LossyDictionary`/`LossyPairDictionary`
helpers so a single corrupt entry does not drop valid sibling data) and validate ranges.
`BreakEngine` is a value-type state machine with four phases: focusing, preparing,
resting, and paused.

The engine accepts an explicit date for every transition. Active timers use a
deadline, rather than subtracting one second for each callback. A late callback
therefore updates the countdown accurately, and backward wall-clock steps rebase
active non-strict deadlines to preserve remaining time rather than freezing or
inflating warnings. Pausing stores the remaining duration
and suspended phase. Completion starts the next focus interval at the observed time,
so a delayed callback never creates a burst of missed breaks.

Scheduled breaks always enter a five-second preparing phase, including after a
late callback. `tick` and `resume` accept an `allowAutomaticBreak` input from the
host. At zero, preparing remains active until that input allows a break; only then
does the full rest duration begin. Explicit manual breaks bypass this gate.

Transitions return events for heads-up, break start, and break end. Incomplete breaks are recorded separately from completed breaks. Only completed short breaks
advance the longer-break cadence. Editing the eye-break interval in settings preserves
any active focus snooze extension above the prior interval, and shortening an interval
during a warning retains the remaining warning countdown. Shortening an active or paused
rest retains the elapsed rest time already spent. A held break whose countdown
finished before a pause still counts as completed if the timer resets on resume.
New profiles and Reset to Defaults use
20-second eye breaks every 20 minutes. Automatic long breaks are opt-in.
Saved long-break choices are preserved, including the original enabled default
for preferences that predate the switch. Custom and planned breaks record their source
and optional title without changing that cadence. The engine has no knowledge
of windows, system idle time, sound, or persistence.

## Application model

`AppModel` runs on the main actor with an adaptive one-shot scheduler on the main
run loop's `.common` mode:

- **0 Hz deep sleep** while stopped, manually paused indefinitely (including
  when idle pause and reset-after-idle are enabled), screen-locked
  (evaluating idle-reset duration on unlock), or sleeping.
- **Full evaluations** during focus run at the earliest upcoming boundary
  (warning deadline, work-hours transition via `WorkSchedule.nextTransitionDate`,
  calendar event edge, wellness reminder, browser heartbeat, or screen-time sample).
- **1 Hz second-aligned countdown ticks** (with coalescing tolerance) update
  the menu bar during focus and active breaks. Between full evaluations, focus
  ticks update the countdown and check for returning input after the screen-time
  idle cutoff. A planned break can cross a second boundary before the regular
  timer does. General updates at that boundary too. Wellness reminders and
  their previews keep the countdown running.
- **Short-interval ticks** (0.25–0.5 s) only during the five-second warning or
  three-second idle gate, and a 1.5-second idle-return check while waiting for
  input after an idle pause.

Before every state transition, `AppModel` flushes elapsed focus, wellness, and
screen-time intervals using pre-transition state and app attribution, and resets
the pulse anchor without crediting elapsed time when leaving paused or resting
states. It publishes engine state only when the countdown second or phase changes,
and wakes immediately on event-driven monitor, calendar, Focus, browser, display,
clock, and workspace notifications. Day or calendar changes still refresh
Activity while paused. It converts system conditions into pause reasons,
with system/display sleep, screen lock, an explicit stop, a manual pause, and
weekly work hours taking priority over activity-based pauses and idle detection.
Idle detection and idle-reset checks stay disabled during rest, including a
paused rest. A timed pause still wakes at its resume deadline. During focus, the app remembers idle
time even when a meeting or screen lock takes priority. System and display sleep
also count as away when idle pausing is enabled. An interrupted break resumes
with its remaining time.

Changing only image blur, break volume, or wellness volume skips scheduling and
activity flushes, leaving the pending activity interval and scheduled wake time
intact. Direct preference changes persist immediately; continuous interactive
slider drags coalesce `UserDefaults` writes and flush synchronously when
dragging ends, Settings closes, a non-slider setting changes, or the app stops.

With idle pausing and restart on return enabled, the default minimum of zero
also recognizes a natural eye break. If there has already been a full eye
break's worth of inactivity when the regular warning is due, Wink waits for
input and starts fresh. This adds no history or long-break credit. An explicit
minimum time away overrides this shortcut. Long breaks, calendar plans and
retries of interrupted breaks keep their own timing.

### Schedules and manual timer commands

Work hours in Breaks can pause reminders outside selected days and hours. A schedule can use
the same hours each day or assign them individually. Overnight hours continue
into the following local calendar day. Pauses retain active focus time. After a
pause of five minutes or more, an ordinary focus timer has at least one minute
left before the next break. This grace period costs no snooze. A fresh start
or an extended pause also clears overdue wellness reminders.

Planned breaks use recurring local start times and durations from one minute to
two hours. The timer, menu, widget and snooze action use the same upcoming
occurrence. A plan takes priority when it falls before the regular focus
deadline or up to five minutes after it, and that five-minute window stays anchored
to the original regular deadline through the post-warning idle wait. Only the selected
break gets a warning.
The scheduler checks from the previous active pulse, allowing up to five seconds
for a late callback. It starts at the current time after launch or resume, so
missed breaks never queue, while boundary transitions (such as work hours opening
or a timed manual pause expiring across a minute edge) briefly carry forward the
prior pulse timestamp within two seconds so an exact-minute plan still triggers.
`BreakPlanner` schedules at most one local-time occurrence per day and plan,
taking the first pass on a fall-back hour and shifting same-day nonexistent
spring-forward times forward to the next valid hour (for example `02:30` to
`03:30` or `00:30` to `01:30`), skipping only if the transition crosses onto
another calendar day. The last handled day for each plan is stored locally
to avoid repeating the occurrence after relaunch.

Take an Eye Break always starts a short eye break. Break Options includes a separate
action for the upcoming plan with its duration, plus long and custom breaks.
Start Now in a warning starts the announced break. A one-off break during a
manual pause returns to the original pause unless it has expired. Custom
duration fields accept minutes and seconds, with a combined range of 5 seconds
to 2 hours. General also offers a timer restart.

Snoozing extends the displayed countdown, including a plan whose warning has
yet to appear. A manual focus pause also allows snoozing the next planned break,
whether before or during its warning, without letting earlier pause time expire it
on resume while preserving total pause duration for the five-minute wellness reset
and one-minute focus grace period. Extending a previously snoozed break during a
pause uses the same rule.
Snoozing during a break records the time already spent as
incomplete and retries the original type, full duration, and message after
a fresh warning. A pause keeps a future retry and discards one whose deadline
passed during the pause. The optional per-break allowance resets
when a break ends or its routine restarts. Daily snooze and advance-skip
allowances use the local calendar day and survive relaunching. The advance-skip
switch and daily allowance cover both regular and planned breaks, including
during the warning. Skipping a plan before its warning preserves the current focus deadline.
Ending a break already in progress does not spend an advance skip. Zero limits
display as Unlimited. Turning reminders off in General clears a manual focus
pause, ends any suspended paused break instead of resuming its overlay, and
persists across launches. The
menu still offers a one-off eye break while reminders are off, and completing a
paused one-off break while stopped clears manual pause state.

Wink receives local Apple events through Cocoa Scripting. Its AppleScript
dictionary declares `turn reminders on`, `turn reminders off`, `restart routine`,
`take next break`, `take long break`, `take custom break duration 60 message "Walk"`,
`pause reminders` (optionally `duration 900`), `resume reminders`,
`delay next break duration 300`, `skip upcoming break`, and `show settings`. Durations are in seconds.
The commands use the same application model and allowance rules as the menu.

### Automatic pauses

Automation groups controls for meetings, video, games, recording, apps, Calendar,
Focus, and idle time. The same form includes the browser connection and website rules.
Video uses audio activity from supported apps and browsers and can be restricted
to the foreground app. `ActivityMonitor` tracks active meetings and audio via
event-driven passive CoreAudio and CoreMediaIO C-function-pointer property
listeners on a background utility queue (preserving the five-second post-inactive
holdover without requesting microphone or camera permission), and caches the
current/previous foreground application (`FrontmostAppCache`) and display geometry
(`DisplayBoundsCache`) from workspace activation, termination, display, and Space
notifications to avoid repeated LaunchServices XPC and Quartz queries on timer ticks.
The model receives a media update only when meeting or video activity changes
or the meeting pause reason changes; audio-output listeners and snapshots filter
to meeting, browser, video, and WebKit bundles while microphone input remains
monitored across all processes.
On macOS 14.2 and later, a failed process listener or property read arms one
shared two-second retry timer on the media queue. Retries refresh missing signals
and leave healthy subscriptions in place. Recovery or teardown cancels the timer.
Games are recognized using the foreground app's bundle
category (memoized per app URL). Each selected app can pause breaks whenever it is in front, or only
while its visible window fills a display. The full-screen check uses Quartz
window geometry and reads no window titles, image data, or input events.

Calendar pause is opt-in. EventKit needs macOS Calendar access to read event
times, availability, attendance, and calendar identifiers. The app does not
change events or save event data. Full-day, free, canceled, and declined events
are ignored. Users can limit the pause to accepted events or selected calendars.
Calendar queries run off the main actor across a cached six-hour busy window,
register `EKEventStoreChanged`, day-change, and time-zone observers lazily only
while Calendar pause is active, expose exact event boundary dates to the adaptive
scheduler, and release the `EKEventStore` when disabled or stopped. Wink rechecks
Calendar access after the permission prompt and when the app becomes active.
When limiting pauses to accepted
events, events without a resolved organizer or participant status are treated
conservatively rather than dropped.

The Wink Breaks Focus filter pauses breaks for an individual macOS Focus.
Automation can also require a Focus that explicitly enables breaks before running
the timer. `AppModel` reloads Focus filter state on launch, activation, wake or
unlock, periodic refreshes, and live `FocusPauseIntent.onChange` callbacks.
Periodic Focus checks stop during sleep, screen lock, a manual pause, or while
reminders are off. Wink requests a fresh value when the pause ends or reminders
resume, coalescing rapid back-to-back reloads and scheduling at most one
follow-up refresh when a request is already in flight.
Full Xcode builds embed App Intents metadata in the app bundle. A Command Line
Tools build can use the timer without that metadata and hides the Focus section
in Automation settings. The optional delay after an activity-based pause applies when
an automatic break is already pending. Wellness Reminders can separately
allow blink and posture reminders during activity-based pauses. Idle settings
can require a longer period away before resetting the focus timer. The current
pause reason appears in the menu bar menu and General.

### Recording and mirroring

Recording Mode is available in Automation. Enable it before
recording or sharing to suspend the current timer, hide break windows and
reminder panels, and stop reminder sounds. Other pause reasons remain in effect
when Recording Mode ends. The display mirroring option uses the public Quartz
display configuration (`CGGetOnlineDisplayList` and `CGDisplayIsInMirrorSet`) and
refreshes when `DisplayConfigurationObserver` receives a macOS display
reconfiguration callback. It pauses reminders while a display is a member of a hardware or software
mirroring set. [Quartz display mirroring](https://developer.apple.com/documentation/coregraphics/cgdisplayisinmirrorset(_:)).

Recorders and other local automations can send a name and active state through
the **Report a Recording Session to Wink** Shortcuts action. Send an active
report before starting the recorder and clear the same name when recording
ends. AppleScript exposes the same operations.

```applescript
tell application id "org.wink.Wink" to report recording started named "my-recorder"
tell application id "org.wink.Wink" to report recording ended named "my-recorder"
```

Repeated reports with the same name are idempotent. Different names may overlap,
and any active report keeps Wink quiet. Clear Reported Sessions in Automation
can recover from a recorder that omitted its final report. Reports and Recording
Mode are held only for the current app session. Third-party screen capture
outside a Quartz mirroring set requires an explicit Recording Mode or automation
signal. [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit).

The automatic-break gate uses public CoreGraphics input-idle timing and
`NSEvent.pressedMouseButtons` so any held mouse button, including side buttons, counts as
activity. It requires three seconds without activity and does not install an event tap
or read keys. The advance popup stays in the preparing phase through activity.
When a preview covers a warning, closing it gives the user five visible seconds
again. A pending warning also gets its full duration after a short pause.
Blink and posture reminders and their previews expire after 1.5 seconds.

Settings and bounded history are JSON-encoded into the app's UserDefaults domain.
The launch-at-login setting uses ServiceManagement; failures are exposed in
General. A preview leaves the focus interval, break cadence, and history alone.

Completed-break counts and rest durations are grouped by calendar day and cached
until history or the current calendar changes. Queries use fresh day boundaries,
so totals still roll over at midnight. Activity sorts and caches up to eight
recent records for the selected local day, including records restored out of order.

Focused screen time is opt-in and uses the same idle timing metadata as the timer. It counts
focus and the advance warning while recent input activity is present, and pauses
during previews, breaks, automatic or manual pauses, and when reminders are off.
If a sample crosses 120 seconds of inactivity, only the portion ending at that
cutoff counts, even when the callback arrives after midnight. Wink checks
browser report freshness at the time of the callback and attributes website time
only for the overlap between `changedAt` and the eligible recording interval
(preserving full total and application screen time while excluding tabs opened
at or after the cutoff). The first sample
on return never fills in time spent away.
App names and durations are collected only when explicitly enabled, with
`FrontmostAppCache` attributing elapsed time to the outgoing app on application
switches. The tracker mutates `ScreenTimeLog` days in place,
groups screen time by the local calendar date when it was recorded, and flushes
pending elapsed time when opening Activity. Totals stay
on that date when the time zone changes. It reads saved snapshots in full, writes
an atomic snapshot asynchronously about once a minute (retrying synchronously on
termination if an async flush failed), and retains 90 days. If loading an
existing snapshot fails, ordinary saves leave the file untouched until the user
explicitly clears history. This protection includes a missing or malformed
`days` container and an unsupported day key format. Valid days in a readable
array survive individual corrupt entries. Older unmarked buckets without time-zone metadata
map to the nearest UTC midnight with collisions merged, and older hourly records
combine into day totals. App and website totals carry forward. Reset to Defaults
preserves screen time and break records. Clear History closes the pending interval
before deleting both sets of records, preserving wellness timers and preventing
the next sample or application exit from restoring time before confirmation.

## Native presentation

`WinkEntry` runs the AppKit event loop with a single app delegate. Settings
uses one AppKit window hosting SwiftUI views, including when opened through
Command-comma or restored after closing.
SwiftUI and AppKit stacks use system spacing. Grouped forms provide their
own margins, and sheet titles and actions use scene padding. AppKit uses
SwiftUI's standard `ViewSpacing` for clearance from screen edges and the pointer.

`AppDelegate` owns the menu bar item, dashboard window, reminder panel, and
break windows. Breaks and previews fill each selected display. They can target
every display, the display under the pointer when the break starts, or a specific
display identified by its system UUID. A disconnected display falls back to the
active display. Pointer lookup checks shared display boundaries before falling
back to inclusive outer edges. Opening settings dismisses a preview. A real
break keeps focus if it covers every display or intersects the resolved
dashboard frame (using the existing window frame, validated saved frame, or
default centered frame on the active screen when the dashboard has not yet been
created), allowing Settings on another display during a single-display break.
Overlay windows join Spaces and support native full-screen apps.
Two distinct Escape presses within two seconds skip a regular break from a focused break
window. In-window buttons also provide Skip and Snooze when available.
If a break is held after its countdown, End Break confirms the completed rest
and starts the next focus interval. On macOS 14+, the overlay cooperatively yields
activation before restoring the prior application when appropriate, and changes
to display configuration rebuild break windows.
New break windows, including previews, fade in together over 0.55 seconds with an
ease-in/ease-out curve. A main-run-loop timer sets window opacity from elapsed time.
Reduce Motion uses a brief 0.12-second opacity fade.
Keyboard handling is active throughout the transition; dismissing a break closes
its windows immediately without waiting for the entrance animation.

### Strict lockout

Breaks → Break behavior offers an opt-in strict lockout for real breaks. A break
captures its mode and duration when it starts. In strict mode it covers all
displays and ends automatically at its deadline.
Wink uses AppKit presentation options to hide the Dock and menu bar and
disable ordinary app switching during the overlay. macOS Force Quit remains
available. Wink restores the previous presentation options when the overlay
closes or the app terminates.

Wink's Skip, Pause, Snooze, and replacement-break commands are unavailable
during a strict break. Sleep and screen lock hide the overlay while the deadline
continues. `AppModel` uses `ContinuousClock` to measure elapsed time across sleep.
Moving the system clock back or forward cannot extend or cut short a strict break.
Wink adjusts the displayed deadline when the clocks diverge by at least one second
or when wall time passes it while strict rest remains. Recording
reports received during strict breaks can pause the next focus session. Connected
browser extensions block new HTTP and HTTPS navigations through the same
short-lived local rules and release them at the deadline.

### Menu bar and reminders

General, the menu bar, and the Get Wink Status action share a timer description.
It accounts for planned breaks, snoozes, the idle wait, and timed pause deadlines.
The menu bar always shows the remaining time beside a template SF Symbol while
a countdown is running. Paused and stopped timers show only the symbol. Wink
ignores the former icon-only preference and drops it on the next settings save.
It caches a fixed `NSStatusItem` width per digit/symbol layout to avoid layout
jitter and clears the cache on display and accessibility display changes.
`NSTrackingArea` callbacks update hover tooltips. The menu updates the summary
while open. Break Options offers the other break durations,
advance skipping, and snoozing when available. In both General and the menu bar,
Pause opens a choice of 5 minutes, 15 minutes, 1 hour, until tomorrow, or until
manually resumed. Settings opens General.

Full-screen breaks center a single message and numeric countdown directly on
a dimmed background. A clock above the message shows local time in the Mac’s
preferred hour format. It updates every minute, independently of the break
countdown, including in previews. Available actions and
the Escape hint sit at the bottom. The app requests VoiceOver announcements for
reminders, break transitions, and the prompt to press Escape again. An active
`NSVisualEffectView` with `behindWindow` blending and a pinned `.darkAqua`
appearance shows the blurred desktop through the clear window so foreground text
stays legible even under Light mode. In Image mode the imported picture
fills the window.
The reminder panel leaves keyboard focus with the foreground application.
Blink and posture reminders are opt-in. Their panels pair a short prompt with
custom monochrome vector icons (a closed-lid blink glyph and an upright seated
posture glyph) that adapt to the system foreground color and tint. They let clicks pass through and follow
the pointer by default. A visible wellness card stays beside the pointer, flips
at screen edges, and stays within the pointer display's visible area. Tracking
stays active through the opacity fade and stops when the panel hides. Blink and
posture reminders begin fading out after 1.5 seconds. Reduce Motion removes
movement during transitions. Reduce Transparency gives panels a solid background.
Custom wellness reminders can pair a message and a symbol from a native picker
with a system sound or play the sound alone. Previously saved symbols remain
available when editing their reminder. Each reminder tracks its own interval
during eligible focus time. The text appears for four seconds in a click-through
panel, and previews leave the interval and break history alone. Blink, posture,
and custom reminders can use small, standard, or large layouts. With Follow
pointer off, each reminder uses its saved fixed position. Optional system tones
share one Wellness Reminders volume setting.
The advance break popup stays at the top center during the warning and wait.
Reminder symbols and instructions use the system foreground color for contrast
over the desktop. The three snooze choices share a native control group beside
Start Now, which uses the prominent `BreakButtonStyle`. Reminder panels use system glass on macOS 26+, regular material on
older versions, and a solid background with a hairline border under Reduce Transparency. They never
take keyboard focus. A borderless panel derives its corners from the padded
symbol or action row. On macOS 26+ the glass follows this container with
SwiftUI concentric corners. Full-screen break actions share a glass container and
use larger buttons when space permits. Break actions use bordered buttons on
older systems or with Reduce Transparency.

Desktop blur is the default background; removed landscape themes migrate to it.
Legacy wallpaper preferences migrate to Image. Legacy User Image preferences
migrate to Image with zero blur to preserve their sharp appearance. Image applies
a saved blur radius from 0–80 points, defaulting to 0; zero keeps the image sharp.
It does not read system wallpaper or capture the screen.
The native image picker validates images with AppKit and atomically saves a local
copy in the app's Application Support directory. The settings store its path and
original name. `AppModel` decodes the saved image lazily on demand using
`CGImageSourceCreateThumbnailAtIndex` bounded to 600 pixels while only Settings
is open and upgrading to the largest display's pixel dimensions for previews,
breaks, and five-second warning pre-warms (preserving EXIF orientation and raw
bytes on disk without upscaling), evicts the cached
bitmap when idle after Settings closes and no overlay is active, and reloads it
when Settings reopens or deminiaturizes. `BreakBackgroundView` fills
each break overlay's display, dims pictures for text contrast, skips the GPU blur
pass when the blur radius is zero, and reuses the 600-pixel thumbnail directly
for the compact General preview (freed when Settings closes). The native image
smoke check uses the same renderer. Missing pictures fall back to desktop blur.
Removing a picture or resetting settings clears the cached image and local copy.

The dashboard uses `NSSplitViewController` with a full-height sidebar
`NSSplitViewItem`, compact settings groups, and Swift Charts. AppKit owns the
sidebar material, Liquid Glass on macOS 26+, and native window-control layout.
The sidebar header sits below the native window controls. The detail pane uses
AppKit's automatic safe area on macOS 26+ and the standard background and
margins of a native grouped form.
The 200-point sidebar uses a native SwiftUI `List(selection:)` with `.sidebar`
style for General, Breaks, Wellness Reminders, Automation, Keyboard Shortcuts,
Activity, and About. General is the startup and default page.
Sidebar rows use standard `Label` controls and SF Symbols. The sidebar gets
initial keyboard focus so the timer stays in view and arrow keys can change
pages immediately. macOS handles selection highlighting and horizontal insets.
Settings sections are visible directly in their forms. Dependent controls remain
visible and are disabled while inactive. Add and edit actions open item editors.
General opens with the next break type, duration, start time, and countdown.
The eye break schedule row shows the configured duration and interval and
opens Breaks, even when the next break is a long or planned one.
The primary timer action uses the prominent system glass style when available.
It offers timed pauses, Resume, and other actions for the current timer state,
followed by Launch at login, Appearance, Break screen, Break sounds, and Reset to Defaults.
Breaks groups eye and long-break timing, work hours, planned breaks, break behavior,
and skip and snooze limits. Strict Lockout and keeping a break open are
available in Break Behavior. Automation contains activity pauses, recording, idle
behavior, and integrations, including browser setup, website blocking, and domain
tracking.
Wellness Reminders sits directly below Breaks. Blink and Posture each have a
switch and preview in the same row. These controls and the sound controls
are individually accessible to VoiceOver. Custom reminders have their own group.
Follow pointer appears first and explains how to enable individual position
pickers. Pause behavior and volume also apply across reminders.
Numeric rows use native `LabeledContent` for label alignment.
General's Appearance section shows system, light, and dark modes.
Break screen opens with an eye or long break sample
drawn by the same SwiftUI view as the actual overlay. The grouped form doesn't
expose its section shape, so the sample provides a rounded container based on
system spacing for concentric clipping on macOS 26+. Background, image blur,
messages, and clock choices update that sample. Desktop blur uses an illustrative
backdrop in settings. The Preview button opens the selected presentation on its target display.
Each break or preview keeps its title once it starts. Explicit custom or planned
break titles take priority. The title can be hidden independently of the clock
and countdown.
Breaks always show a numeric countdown. New
settings show the message and clock and play only the end sound at 50%
volume. Saved choices override these defaults.
Break sounds include a master switch, independent start and finish switches, a volume adjustment,
and a choice of system sound pairs. Each stage can instead use an imported audio
file stored in Application Support. A missing custom file falls back to the
selected pair. Sound previews do not affect the break timer or history and
are disabled while recording awareness silences Wink.
Background remains a native segmented control for Blur Desktop and Image.
The picture controls and blur slider stay visible. The picture controls enable
when Image is selected, and the slider enables once a picture is available. The
continuous slider updates blur live and saves the selected amount. The zero
endpoint is labeled None.
Keyboard Shortcuts shows the break and preview Escape gestures above the global
shortcut recorders. A recorder accepts a combination while it has focus and reports
conflicts beside the affected action. Losing window focus cancels recording
and restores the global shortcuts. The recorder labels function keys through F20.
About shows the app identity, version from
the bundle, a short description, and a native link to the Wink GitHub repository.
Activity opens with totals for the selected date, followed by a seven-day count
of completed breaks when data is available. Selecting a day on the chart updates
the daily totals and usage lists, as do the date picker and arrow buttons. Ranked lists show the saved apps and
websites for the selected day. Recent breaks shows that day's latest eight records with
duration and status. The final group contains Clear History…, which requires
destructive confirmation and is disabled when history is empty.
The window opens at 740 points wide, with a default
height of up to 780 points, bounded by the screen's available area. Restored windows
use their saved size and position, and reopening a miniaturized dashboard restores it cleanly. Native
resizing remains available, with a 740-point minimum window width, a 500-point
minimum height, and a 522-point minimum detail width.
The selected sidebar
row identifies the current section without a repeated header in the detail pane.
The sidebar, settings pages, and Activity remain scrollable; compact About centers
its content in the full detail pane. General and Activity use the system scroll
indicator. Reset to Defaults is the final option in General and preserves break history.
Liquid Glass uses the system glassEffect/button APIs on macOS 26+, with native
material/control fallbacks. Surface styles, `ModelSliceObserver`, and the
`.equatable()` `BreakBackgroundView` renderer live in `Theme.swift`. SwiftUI views subscribe only to their relevant `Equatable` slices of `AppModel`
via `ModelSliceObserver` backed by a single shared `.common`-mode run-loop
broadcaster per `AppModel` so non-countdown tabs, Swift Charts (`InsightsStore`),
and full-screen break backgrounds do not re-evaluate at 1 Hz; continuous blur
and volume sliders are isolated in dedicated leaf views alongside live countdown
leaf views (`FocusCountdownHeader`, `BreakCountdownLeaf`,
`BreakEscapeHintLeaf`, and the synchronous `HeadsUpLeaf` during the five-second
warning so `AppDelegate.sizeReminderPanel` always measures current text).
`InsightsStore` memoizes 7-day chart totals, recent breaks, and ranked usage
keyed on calendar, time zone, locale, day boundary, history, and screen-time
state, refreshing on calendar-day, time-zone, system-clock, and locale changes.
Custom message editing uses a draft initialized from saved settings, committed on
submission, focus loss, disappearance, or when previewing an actively edited
field, and synced on external setting changes or resets so validation does not
interfere with typing spaces.
Closing the dashboard or quitting commits active break message and shortcut
name drafts before the views disappear. Closing releases the SwiftUI controllers
and content. Reopening rebuilds the views in the same native window, preserving
its position and selected page.
The dashboard window ends native field editing on outside clicks without
consuming the click, so blank space clears focus and controls remain responsive.

## Timer widget

The small Wink Timer widget is available in Notification Center and on the
Mac desktop where macOS supports desktop widgets. After installing and opening
the app, add Wink Timer from the system's Edit Widgets gallery. Clicking it
opens General. [Apple documents WidgetKit placement on Mac](https://developer.apple.com/documentation/widgetkit/widgetfamily/systemsmall).

Wink writes the widget's state and absolute countdown deadline (clearing the
deadline for statuses where `showsCountdown` is false) to one local
JSON file when those values change. The widget and menu use the planned time
when a planned break takes priority over the focus timer. `BreakWidgetPublisher` retries identical failed writes after 2, 4, 8, and 16
seconds and stops disk I/O once exhausted; a distinct snapshot (such as a new
countdown deadline from snoozing or restarting, or a phase transition) gets a
fresh recovery attempt and bounded retry budget, and quitting cancels pending
retries. WidgetKit draws the countdown
dynamically. The widget requests a refresh at the deadline or in an hour,
whichever comes first. An elapsed timeline entry asks the user
to open the timer until fresh state arrives. The extension is sandboxed, can read only the shared snapshot outside its
container (bounded to 64 KB), and falls back to unavailable on unreadable or
oversized files, symbolic links, and nonregular files. The build script compiles
and signs the extension for each architecture in the containing app. Widget
gallery discovery depends on macOS registering the installed bundle.

## Automation

Apple Shortcuts actions take scheduled, eye, long, or custom breaks, control the
routine, update break preferences, and return timer status or daily activity. They
call the same main-actor operations as the menu. Builds with the full Xcode
metadata processor bundle discoverable Spotlight, Shortcuts, and Focus metadata.
Command Line Tools builds retain the native app and omit this generated metadata.

An optional local shortcut can run when a real break starts or ends. Wink
passes its name as an argument to macOS's Shortcuts command with a 30-second
timeout so a stalled shortcut terminates and never locks subsequent runs;
`AppModel.stop()` cancels any in-flight shortcut processes via
`BreakShortcutRunner.cancelAll()` on shutdown. A test run is available
under Apple Shortcuts in Automation. Previews never run those automations. A held break runs
its end automation when the user ends it. A missing end shortcut leaves the
result of the start shortcut visible. Activity queries flush pending time first.

## Browser integration

The Browser settings in Automation register Wink's native messaging connection
for Chrome, Chromium, Brave, Edge, or Firefox. Keep Wink at its installed
path. Connect registers the chosen browser and reveals the bundled files.
`BrowserConnection` checks both the native-messaging manifest and whether the
generated shell wrapper still executes `Bundle.main.executableURL`; if Wink
has moved, `BrowserRegistrationStatus` prompts to reconnect.
In Chromium-based browsers, open the extensions manager, enable developer mode,
and use Load unpacked. Firefox supports a temporary load through `about:debugging`
using the bundled `manifest.json`; the temporary extension needs to be loaded again
after a browser restart. If Wink moves, remove and register the connection again.

Website tracking is opt-in in Wink and requires the optional browser permission
granted through the extension toolbar button. The extension sends only the hostname
of the active tab in a focused regular browser window (falling back to
`windows.getLastFocused()` if a cached window ID is missing or unfocused) along
with a `changedAt` timestamp so multiple profiles resolve to the latest focused
change. Wink matches the report
to the current foreground browser and aggregates eligible focused time per domain.
After a directory change, Wink scans report files in one POSIX
`fdopendir`/`readdir` pass shared with periodic cleanup, caching decoded reports
by file inode, modification time, and size so Wink's own state writes do not
force redundant decodes. It decodes reports only for the requested
browser, rechecks the three-second freshness limit on every lookup, and opens
directory watchers with `O_CLOEXEC`.
Closing tabs and windows are excluded from active-domain lookups. Reads of
reports, host manifests, and wrappers use direct bounded POSIX I/O and reject
symbolic links and nonregular files. `BrowserNativeHost` forwards refreshed
leases whenever `expiresAt` changes so the extension never expires early while
Wink's heartbeat is current.
It stores no URLs, paths, page titles, or page content. Website totals follow the
same retention and confirmed history deletion as other Activity data.

Website blocking is separate from tracking. The extension applies native browser
rules to new top-level navigations for the configured domains and their subdomains
during an active real break. It leaves already-open pages alone. Preview, pause,
skip, and end transitions clear blocking. The rules are session-scoped, and a
missing or expired Wink heartbeat clears them. If the browser rejects both
cleanup attempts after disconnect or expiry, a timer and a browser alarm retry
with a delay that doubles from one second up to 30 seconds. A new heartbeat
takes precedence over pending cleanup. Browser connections run over
local native message pipes without a network service, with bounded framing
(`BrowserNativeMessage` limits inbound reads to 4 KB and outbound frames to
1 MB); `BrowserBridge` skips periodic bridge file writes when no browser is
registered.

## Verification

The XCTest suite exercises the pure core with synthetic dates. When Command Line
Tools do not include XCTest, `test-core.sh` compiles `WinkCore` with
`-enable-testing` alongside a Foundation `XCTest` shim module (`setUp`/`tearDown`,
`setUpWithError`/`tearDownWithError`, and standard assertions) and compiles
`Tests/WinkCoreTests/` as separate source files in a compiled
`WinkCoreTests` test module (matching SwiftPM file-private isolation) with
real `#filePath`/`#line` diagnostics. It is a scoped runner for those test files
rather than a full XCTest replacement.

The bundled executable's `--smoke-test` runs `AppModel.smokeTestFailures()`
with transient settings and history before starting `NSApplication`, exercising
timer, schedule, midnight-rollover, lockout, natural-break, pause, wellness, and
reset checks alongside break image import, `BrowserBridge.smokeCheck()`,
`BreakSoundPlayer.smokeCheck()`, `ActivityMonitor.smokeCheck()`,
`BreakWidgetPublisher.smokeCheck()`, `CalendarPauseMonitor.smokeCheck()`,
bundled `WinkScriptCommand.smokeCheck()`, `ScreenTimeTracker` persistence
and pruning, and `BreakWidgetSnapshot` state. `--smoke-test --show-windows` additionally
exercises live dashboard window sizing, full-height sidebar layout, controller
release, status menu updates and no-op KVO suppression, global hot keys,
AppleScript commands, pixel-rendered break images and CIImage blur contrast,
pointer-following and fixed-position wellness cards, five-second warning and
three-second idle wait, preview and real break transitions (display selection,
entrance fades, double-Escape confirmation, pause/sleep/lock hiding and restore,
foreground app exclusion), and strict lockout presentation. ActivityMonitor uses event-driven
passive CoreAudio/CoreMediaIO metadata; video classification
is an audio-based heuristic: muted video can be missed, while browser audio can
pause reminders. The floating
reminder panel fades/slides without activation and honors Reduce Motion.
Interactive smoke previews (`--smoke-test --interactive`) keep the adaptive scheduler and fade animations running
so reminders expire as they do in normal use.

GitHub Actions (`checks.yml`) verifies `swift-format lint --strict`, the
staged-content checks in `scripts/test-hooks.sh`, and Swift 6 concurrency
(both SwiftPM targets including tests and `WinkWidget`) on `macos-26`,
alongside `scripts/test-release.rb`, Node browser extension checks
(`node --check` and `bridge.test.mjs`), `swift test`, `scripts/test-core.sh`,
`scripts/build-app.sh`, and background `--smoke-test` across `macos-15` and
`macos-26`.

Actual multi-monitor hardware behavior and
login-item approval still need manual validation on supported macOS versions.

## Releases

The shared build script passes `-platform_version` explicitly so SwiftPM
stamps the active macOS SDK version into `LC_BUILD_VERSION` (required for
macOS 26+ Liquid Glass adoption) and verifies that SDK version on every slice.
It renders `scripts/make-icon.swift` into a temporary iconset
and ICNS file, then bundles the ICNS before signing. Local and GitHub release
builds generate the same icon from source; generated icon files stay out of Git.
Release archive verification requires a nonempty bundled icon.

`release.yml` checks out the explicit tag ref, verifies its version, and runs
`swift test` and the browser extension checks on `macos-26`. It uses
`./scripts/build-app.sh` for a native arm64 build, verifies `AppIcon.icns`,
`Metadata.appintents/extract.actionsdata`, `WinkWidget.appex` (version,
build, architecture, and codesign), linked `LC_BUILD_VERSION` SDK, strict
bundle signature, architecture, and
background `--smoke-test` on the extracted app, and names the archive
`Wink-macos-arm64.zip`. It then runs the
same script with `--universal`, verifies both arm64 and x86_64 slices and linked
SDK versions across the app and widget alongside `--smoke-test`, and
publishes both ZIPs with their SHA256 files.
A separate `create-dmg` job downloads and verifies the universal ZIP, then uses
the latest published `create-dmg/create-dmg` release, resolved at packaging time,
to package the same ad-hoc signed app in
`Wink-macos-universal.dmg`. The shell tool receives a staging folder containing
only the app (omitting `--hide-extension` so Finder metadata never breaks the
ad-hoc signature); it sets a Finder layout with the app and an Applications shortcut.
It verifies the mounted signature,
arm64/x86_64 architectures, `diff -qr` equality against the staged app, and Applications link before uploading the DMG and
its SHA256 without overwriting existing assets. A `dmg_only` manual dispatch adds
these assets to an existing release without rebuilding or replacing the ZIP.
Recovery accepts `Wink-macos-universal.zip`, `Wink-macos.zip`,
`OpenAway-macos-universal.zip`, and `OpenAway-macos.zip`, verifies and packages
the matching app bundle and executable into the corresponding universal DMG
(`Wink-macos-universal.dmg` or `OpenAway-macos-universal.dmg`), and refuses to
overwrite existing legacy or universal DMG assets for either name.
Local builds continue to produce only the app and ZIP.

The cask and its updater live in `phucisstupid/homebrew-tap`.
That repository's hourly `Update Wink cask` workflow on `macos-26`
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
