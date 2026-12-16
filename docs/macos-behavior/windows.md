# macOS behavior: windows, Spaces, displays and processes

What macOS does that the window system in `Sources/StagehandPlatform` (Windows/, Spaces/, Displays/, Processes/) relies on, anchored to the symbols that depend on it.

## Accessibility calls

- `AccessibilityWindowNumber`: `_AXUIElementGetWindow` is private. It is resolved lazily so Stagehand still launches if the symbol disappears; without it every identity lookup is nil, which `RecoverySearch.identityAvailable` must not read as "every window closed".
- `WindowTuning.accessibilityMessagingTimeoutSeconds`: setting the timeout on the system-wide element sets it for every element.
- `observationQueue(pid:)`: a launching or busy app answers each `AXObserverAddNotification` with cannotComplete only at the messaging timeout; four on the main thread blocked it for about 400 ms. Both application-level (cd459be) and window-level notification registration and unregistration run on the app's own serial queue.
- `AccessibilityValues.batchedStatus`, `WindowScanMetadata.read`: some apps reject batched reads, and a busy app answers a batch with a timeout per attribute inside a successful reply.
- `AccessibilityClient.readFrame`: one batched read returns position and size from the same run-loop turn; two separate reads can straddle a move.
- `ApplicationWindowReader.readAll`: each slow app waits out the timeout, so apps are read in parallel; three slow apps read in turn made a 330 ms scan (2026-11-21).

## Window lists, Spaces and admission

- `recoverInterruptedSession`: behind the lock screen every app's AX window list reads empty. A relaunch while locked once found all seven records "absent" (2026-10-26 11:56Z); 1b8a185 keeps records then.
- `RecoverySearch`, `NativeSpaces`: AX lists only windows on the current Space. A native full-screen window gets a Space of its own, whose `CGSSpaceGetType` is 4 (checked on macOS 27.0.1; a Desktop is 0). `kCGSAllSpacesMask` is 7. 8b60add drops the record of a full-screen window instead of blocking Start until the app quits.
- `RecoverySearch.absent`: some apps publish their AX window list late after Stagehand launches, so absence needs a second complete inventory.
- `applyCandidate`: presence in `AXWindows` means the window exists even when one attribute times out.
- `admitsOnDesktop`: pid and bounds come back from `CGWindowList` without Screen Recording permission.
- `ApplicationWindowRead.Candidate.hostsTrackedChild`: Chrome reports its browser window as `AXDialog` while a JavaScript dialog is open.
- `isUnattachedDialog`: Xcode's component installer is a dialog attached to no window. Agent prompts such as Gatekeeper's must stay floating, so only Dock apps qualify.
- `VisibleWindowList.read`: app-modal alerts sit at the modal-panel level.
- `awaitVisibility`: AX reports a new window before WindowServer shows it; a new Terminal window waited 155 ms and System Settings 891 ms (2026-11-21).
- `reportedMissingMetadata`: Finder lists one window permanently without the metadata a scan needs.
- `VisibleWindowList.readOffMain`: with WindowServer loaded, one main-thread window-list read waited 9 s (2026-10-25).
- `WindowServerWindows.separateConnection`: every public window-list call (`CGWindowListCopyWindowInfo`, `CGWindowListCreate`, `CGWindowListCreateDescriptionFromArray`) first waits for the last Core Animation transaction on the process's main WindowServer connection, up to 500 ms, and holds that connection's lock while it waits (`SLSConnectionSynchronizeSLSCATransaction`, macOS 27.2.1). The main thread takes the same lock to register each transaction it commits, so a background read that lands between two transactions of one commit leaves both waiting until the 500 ms run out (sampled in a benchmark run, 2026-12-16). A connection that draws nothing has no transaction to wait for. In a probe that moved three windows while a background thread read the list, five launches gave 26 such freezes with the public call and none with a separate connection. The main connection must exist first: the first connection a process opens becomes its main one.
- `WindowServerQuery.window`: the public list reports the window as drawn, so a window WindowServer scales (Stage Manager's strip) needs `SLSWindowIteratorGetScreenRect`; `GetBounds` is its unscaled frame.

## Minimize, close and parking

- `unavailability`: some apps minimize or close a window without posting the AX notification.
- `focus(windowID:)`: a busy app answers `kAXMinimized` with cannotComplete, as Chrome does for its remaining windows just after one closes.
- `RecoveryLedger.deferred`: the Dock tile hides a parked position; a minimized window's frame can often still be written.
- `ParkCheck.readReason`: AX can move a parked window back onscreen, and some apps move windows silently. e31ae1f (2026-09-24) read every parked window on every parking round, about 45 main-thread round trips per switch (2026-10-26 launch trace); 40b9652 trusts a verified window until a move notification, a changed display, bounds, or remnant width, or `ParkCheck.lifetime`. `preferredSide` is omitted because `WindowParking.park` leaves an already-parked window on its current edge regardless of preferred side.
- `park(windowID:)`: a thin remnant avoids macOS's fully-offscreen clamp.
- `WindowParking.park`: Y is kept because some apps apply AX moves asynchronously; a native Space transition can move a parked window onscreen.
- `WindowParking.restore`: the aggregate frame setter can fail on a read-only size even though the position moved; apps can clamp X, Y, width and height to a keep-onscreen margin.
- `returnToOriginalFrame`: native full screen hands the window to macOS.
- `returnToRecordedFrame`: apps clamp an AX resize at the screen edge.
- `FrameWriteResult.write`: an unchanged size is not written, which avoids resize animations; size, position, size handles display-dependent minimum sizes; parked windows leave the side before resizing.

## Focus and companion panels

- `CompanionPanelPlacer`: macOS centers an agent's panel on the screen. The authentication panel reports a standard subrole, sits at level 1000, appears a moment after its process activates, and `_AXUIElementGetWindow` returns nil for it.
- `FocusReader.read`, `WindowFocusReport.Observation.readsTargetDirectly`: global AX can name a process that is not frontmost: Stagehand after its Start menu closes, Raycast, Spotlight.
- `focusedWindowIDOffMain`: the refresh after a change asks the app just activated, while it is busiest; on the main thread it delayed typing in every app (21 stalls, 1.75 s in real use since 2026-10-25T12:10).
- `deliverFocusReport`: a delayed focus notification can arrive after the app lost activation.
- `AccessibilityFocusDriver.observe`: AX cannot confirm focus before AppKit reports the app active.
- `WindowFocusAttempt.recoveryDecision`: the target can claim `AXFrontmost` behind a system dialog; loginwindow can be frontmost while headless.
- `OwnApplication.activate`: cooperative `activate()` is refused while another app owns focus; AppKit's AXFrontmost handler is not.
- `WindowIdentityMatcher.windowID(of:isSheet:)`: AX reports an attached sheet as the focused window, and its `AXWindow` is the owner; a new modal can take focus before the next scan.
- `AccessibilityClient.explicitOwner`: a standard window reports itself and its app in `AXWindow` and `AXParent`.

## Sheets and titles

- `sheetNotifications`: sheet moves follow the window.
- `SheetRead`: an opening sheet reports zero height until it is resized.
- `sheetCreated`: the app is busy animating the sheet in.
- `attachSheet`: a sheet can close before its subscription lands.
- `SheetPlacement`: AppKit centers a sheet below the title bar and moves it with the window.
- `PaymentSheetGuard.paymentExtensionPIDs`: the kernel stores a truncated executable name; a hosted payment view may have no WindowServer entry.
- `readTitleOffMain`: terminals retitle several times a second; one title read waited up to 175 ms under load (2026-11-21).

## Observers

- `removeObserver`: unsubscribing is a round trip answered at the timeout for a busy or dead app.
- `unobserveWindow`: removing an unregistered notification fails harmlessly.
- `handleApplicationNotification`: the terminate notification can carry no pid.

## Stagehand's own windows

- `NativeWindowRegistry.setFrame`: AppKit resizes any window, while AX refuses a size for a window without a resize control.
- `isKeyOrHostsKeySheet`: a sheet takes key status from its window.
- `WindowCornerRadius`: WindowServer reads 0 for clear-background windows that AppKit draws rounded; SkyLight returns four radii in a private order; `GetCornerRadii` ownership is undocumented, so it is taken unretained.

## Displays and Spaces

- `SkyLight.activeSpace`: Space IDs are native identities, not Mission Control positions. With separate Spaces, `CGSGetActiveSpace` follows the display with keyboard focus.
- `ManagedDisplaySpacesReader`: "Display Identifier" is a UUID, or "Main" when displays share Spaces; mirror copies have no Spaces of their own.
- `DisplayID.logPrefix`: display names can carry the owner's name.
- `DesktopScope`: the session-active notification arrives before WindowServer clears its locked flag.
- `DisplayModeSwitch`: with `.forAppOnly`, macOS restores the mode when the app exits or crashes.
- `AccessibilityCoordinates.flipped`: the same vertical reflection converts AppKit to Accessibility coordinates and back.

## Processes and responsiveness

- `ProcessLaunchDate`: `NSRunningApplication.launchDate` is nil for some apps, Finder among them.
- `ProcessLiveness.isAlive`: `P_WEXIT` and `SZOMB` show before LaunchServices reports termination.
- `resolvedProcessIdentifier`: AppKit reports pid -1 for apps launched from inside another app's bundle, such as Xcode's Device Hub.
- `EnhancedUserInterfaceSuspension`: Chrome keeps `AXEnhancedUserInterface` on once any client asks; AppKit then animates AX moves while answering the write at once.
- `ApplicationResponsiveness`: a beach-balling app answers between spins (Terminal, 2026-11-18); a cannotComplete returned in under 80 ms did not wait on the app. One layout waited out up to 16 timeouts in a row (2026-11-21).
- `MotionPositionWriter.raise`: an idle app answers a raise at once; activation is what keeps it busy.
- `ApplicationLaunchDiscovery`: launch, reopen and window-created events all arrive before a usable window exists.
- `MainThreadActivity`: the diagnostic log records nothing while the main thread is blocked.
