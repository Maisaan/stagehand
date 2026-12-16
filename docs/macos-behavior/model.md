# macOS behaviour the model relies on

What macOS does that shapes the model, motion, app and diagnostic code, each anchored to the symbol that depends on it.

## Accessibility and permissions

- `StagehandModel.startAccessibilityMonitor`: macOS sends no notification when the user revokes Accessibility, and `didBecomeActive` fires only when Stagehand's own windows come forward, so the grant is polled (`AXIsProcessTrusted` is cheap).
- `StagehandModel.accessibilityRevoked`: without the permission every Accessibility write fails; windows that could not be put back are kept in the journal and replayed on the next grant.
- `StagehandModel+RecoveryWatch`: Accessibility reaches only the current Space's windows, so a pause from another Space or the lock screen cannot restore them. Before the watch, nothing retried until Start (2026-10-26 11:56Z: seven windows stayed parked at the screen edges).
- `pointerLocationProvider`: Accessibility coordinates have a top-left origin, flipped against the first screen.

## Desktop, displays, lock and sleep

- `StagehandModel.observeSessionNotifications`: unlocking posts no NSWorkspace notification, only the distributed `com.apple.screenIsUnlocked`; without it a long lock left resume to the 5 s backoff check.
- `unlockDesktopChecks`, `StagehandModel.nativeDesktopChanged`: WindowServer reports the Desktop as unavailable on the lock screen and for a moment after the unlock notification.
- `displayCheckDelay`: display sets change in steps (clamshell, wake, a cable), so a new display is acted on 1 s after the set settles.
- `StagehandModel.systemWillSleep`, `RibbonMotion.watchdogGrace`: the display link stops ticking while the display sleeps.
- `parkedFrameShowsOnlyRemnant`: macOS clamps a fully offscreen window back on screen, hence the remnant strip parking leaves.
- `StagehandModel.offSpaceWindowOnScreen`: apps can move a parked window back on screen by themselves.

## Window events and refresh

- `StagehandModel.wireWindowLifecycle` (`onWindowCreated`): a new window is what a launch waits for, so it scans at once; moves and resizes come in bursts and keep the debounce.
- `StagehandModel.scheduleRefresh`: cancelling a scan already reading windows lost about 110 ms and a full scan (launch on 2026-10-26 15:25:15 local), so a change during a read asks for one more scan instead (01a4583). Observer registration delayed a new window's scan by 100 ms (2026-11-21 09:45:20 local). Repeated stale off-main scans fall back to a synchronous scan.
- `StagehandModel.wireWindowObservation` (`onSheetChange`): reading a frame while a sheet animates blocks on the app, so the border redraws from the last frame.
- `StagehandModel.applicationResponsivenessChanged`: the app the user is in keeps its windows during a hang so typed keys stay with it. A freshly hung app costs about 1.5 s of waits before it is marked (`hangEpisodeLimitMilliseconds`, from the Terminal hang of 2026-11-18).
- `RelaunchPlaces`: windows report their destruction one at a time before an app quits; a relaunch brings them back in a burst.
- `WorkspaceLayoutStore`: a window ID is a PID plus a WindowServer number, valid only while that process runs.

## Focus

- `StagehandModel.focusManagedWindow`: a fresh focus read blocks on the outgoing app.
- `LayoutRequestPolicy.confirmFocus`: activating a hung app only queues requests; the frontmost app does not say which of its windows receives typed keys; re-activating steals key status from another process's panel, such as an authentication prompt.
- `StagehandModel.observedFocusChanged`: activating the selected app can raise its window above the border; macOS owns the click-to-focus handoff.
- `StagehandModel.handleGesture`: reading focus is an Accessibility call to the app being left.
- `KeyboardSinkWindow.performKeyEquivalent`: without it, Stagehand's own menu acts on ⌘Q, ⌘, and Edit keys typed on an empty space.

## Layout

- `StagehandModel.applyLayout`: frame setters and focus confirmation are separate operations, so the old outline is hidden first and their intermediate notifications are ignored (`isLayingOutWindows`).
- `StagehandModel.writeFrames(of:slideStarts:pass:_:_:)`: the focused window is written last so clamped neighbours stay behind it.
- `StagehandModel.writeLayoutFrame`: `setFrame` verifies an accepted write to within a point; only a refusal is read back.
- `StagehandModel.revealAndFocus`: waiting for activation kept the old space on screen, so the destination is raised and the old space parked before activation (9e78613).
- `StagehandModel.correctFocusedFrameAfterSlide`: an app can resize its window while activating.
- `StagehandModel.heldInputDeliveryAllowance`: posting keys to a process is asynchronous, not a delivery acknowledgement, hence the 12 ms wait.
- `StagehandModel.slideAndFocus`: the destination is raised before a motion-first slide so it slides in on top instead of popping forward.
- `moveContestedWindowsToPointer`: negative tile gaps overlap neighbours.

## Motion

- `SystemRibbonFrameDriver`: Accessibility moves are synchronous cross-process calls; at 120 Hz they exceed the frame budget, so motion is capped at 60 frames per second.
- `RibbonMotion.follow`: trackpad callbacks arrive between display refreshes, so only the newest frame is kept.
- `RibbonMotion.interpolate`: a restored app may still report its parked y position.
- `writeRibbonPositions`: writes during motion are hints; a failed one is retried on a later tick.
- `commitRibbonPositions`, `windowWriteRetryDelays`: an unreadable window is closing or its app is not answering, and a write would wait on it, so only wrong positions are retried, at 8, 24 and 56 ms.
- `runMotionFirstNavigation`: an activating app answers moves late, which froze its window mid-slide.
- `StagehandModel.applyMotionFrames`: an unresolved corner radius queries WindowServer on every tick; a drag-and-drop moves no window.
- `StagehandModel.settleRibbon`: `finishMotionWrites` lets the last motion writes land before the commit. The 0.16 s settle without velocity matching (07eec52) and the shorter settle for short moves (13465ef) replaced longer, velocity-matched settles.

## Pointer and drag

- `PointerDragTracker`: only a drag session changes the drag pasteboard's change count; macOS stops sending pointer events for a held click when it takes the fingers for its own gesture.
- `StagehandModel.wireNavigation` (`onDropCheckRequested`): a drop report sent before the trackpad saw the button go down is ignored there, and the tracker reports each press only once, so it is answered every time.

## App lifecycle

- `AppDelegate.applicationDidFinishLaunching`: a main-actor Task created before `NSApplication.run` can run before AppKit finishes launching, so launch commands start from here.
- `AppDelegate.deliverRunReport`: a LaunchServices launch uses Stagehand's own Accessibility grant and has no stdout, so reports go to `--acceptance-output`.
- `AppDelegate.claimSingleInstance`: the kernel drops the instance lock if its holder crashes; two controllers would park and restore each other's windows. `NSRunningApplication` can still list a copy that has exited (a relaunch was refused on 2026-12-16), so the kernel decides whether it is alive.
- `AppDelegate.renderPreviews`: `cacheDisplay` cannot capture transparent title bars.
- `AppDelegate.recordLaunchWindowOrder`: on 2026-10-26 16:42 local a neighbour (Finder) stayed drawn over the focused window after launch.
- `main.swift` termination signal sources: kill, Ctrl-C or a closed login session skip `applicationWillTerminate`, which left windows parked offscreen.

## Diagnostics and files

- `DiagnosticLogger`: rotates at 5 MiB; `O_APPEND` keeps appends safe against prunes; older logs were world-readable; a crash leaves a partial last line; wall time can step back.
- `DiagnosticLogger.entries(since:)`: a rotation mid-run moves earlier lines to the archive, so the acceptance and hang summaries read both files.
- `PrivateFile.replace`: a write then chmod left the file world-readable for a moment; the temporary file is created 0600 and renamed over the target.
- `MainThreadWatchdog`, `MainThreadLatencyMonitor`: `mach_thread_self()` adds a send right on every call; `pthread_mach_thread_np` does not. `CFRunLoopGetMain()` fires `.afterWaiting` before servicing sources, timers, or `DispatchQueue.main` blocks and `.beforeWaiting` before sleeping, so `MainThreadWatchdog` parks while the main run loop sleeps. Core Animation commits from a `.beforeWaiting` observer of order 2,000,000 (checked on 27.2.1); the watchdog's has the last order, so a slow commit still counts as awake.
- `ResourceSampler.currentUsage`: rusage CPU times are in Mach time units.
- `StagehandModel.measureRapidPhase`: a busy probe spins 150 ms on activation, longer than the 100 ms Accessibility timeout, so focus is read after 300 ms.
- `StagehandModel.frontmostPoll`: polling the public window list every 4 ms froze the main thread for about 500 ms (476fd8e); `WindowServerWindows.separateConnection` in windows.md has the cause.
- `StagehandModel.arrangeBenchmarkTile`: three 640-point tiles at a -140 gap fit an 1800-point screen, so the benchmark widens them to make every switch scroll.

## State

- `WorkspaceRestoration.openSpace`: a rollback during a transition would undo the opened space.
- `PreferenceKey.tileGap`: stored as `"windowGap"` so older saved gaps carry over.
