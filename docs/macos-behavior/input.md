# macOS behavior: input

What macOS does with keyboard, trackpad and event-tap input that Stagehand's input code depends on, with the evidence. Core facts are at the end.

## Hidden preferences and launch arguments

- `GestureMonitor.disablePreferenceKey`: `defaults write app.stagehand.Stagehand StagehandDisableTrackpadGestures -bool YES` keeps the private MultitouchSupport framework from loading at all, as a recovery switch after a macOS update. Keyboard shortcuts still work.
- `GestureMonitor.heldDragPointsPerPadWidthPreferenceKey`: `StagehandHeldDragPointsPerPadWidth` sets how far the pointer moves for one trackpad width of held-click travel. Without it the distance is 1.25 widths of the main display.
- `traceGestures`: the launch argument `--trace-gestures` logs gesture decisions with NSLog.

## MultitouchSupport (private framework)

- `RawContact`: the contact record has no public contract. The layout follows https://github.com/cyanyux/trident/blob/main/Sources/TridentCore/TouchModels.swift: stride 96 bytes, normalized position at offset 32, absolute position at offset 68. `rawContactLayoutMatches()` checks this before gestures start.
- `maximumContactsPerFrame`: more than 32 contacts in one frame only happens when the frame is corrupt.
- `touchStateMake`, `touchStateTouching`: state 3 means a finger just landed and 4 means it is touching. Valid states run 0 (not tracking) to 7 (out of range).
- `GestureFrameValidator`: after a macOS update the framework may report garbage with the right struct size. Normalized positions can sit slightly outside 0...1 at the edges.
- `touchFrameUptime`: the framework does not document its frame clock. It reads as system uptime; a time more than 60 s from now is not trusted.
- `contactCallback`, `GestureCallbackState.takeHeldClickPointerMove`: MultitouchSupport y grows upward; CoreGraphics y grows downward.
- `trackpadAspect`: a MacBook trackpad is about 10 by 16 cm, so its height is 0.62 of its width.
- `GestureMonitor.start`: keep the framework loaded for the life of the process. A late framework callback would otherwise jump into unloaded code.
- `GestureMonitor.stop`: keep one default-device reference for the life of the process. Releasing a device while its private dequeue thread exits can race the framework's own final release.
- `GestureMonitor.invalidateDevice`: after sleep the device handle can stop delivering frames. A fresh device is made on wake and the old one is leaked on purpose.

## Trackpad input reaching apps

- `GestureInputOwnership`: WindowServer makes two event families from the same fingers: scroll-wheel events and gesture events carrying the touches. Apps build swipes on either. A browser arms back/forward on the first scroll deltas, then follows the touches. Chromium navigates on touchesEnded.
- `GestureInputOwnership`: an NSEvent made from the tap's gesture event carries no touches, so touch phases cannot show a landing finger (input recording, 2026-11-03).
- `GestureInputOwnership`: fingers rarely land together. Frames before the third finger lands go to the app, so a browser may already have armed its swipe on two fingers.
- `liftTailInterval`: a sequence's last scroll and touch events arrived up to 475 ms after the zero-contact frame (diagnostic log, 2026-11-03), so the lift tail is held for 1 s.
- `GestureInputOwnership.suppress`: macOS sends a scroll may-begin (phase 128) the moment fingers touch, and also just before a swipe's own momentum begins. A may-begin never carries momentum of its own. Phase 1 is a live scroll beginning.
- `GestureInputOwnership.suppress`: macOS keeps sending a swipe's momentum after the next fingers touch. In a recording on 2026-11-03, 33 of 39 claimed momentum streams leaked partway after a may-begin, and T3 Code navigated.
- `GestureInputOwnership.suppress`: scroll phase 0 is a mouse wheel, never part of a trackpad sequence.
- `momentumSuppressionWindow`: momentum that begins within 0.15 s of a lift belongs to the lifted gesture.
- `GestureInputOwnership.momentumInactivityInterval`: a claimed momentum stream silent for 0.5 s belongs to something else.
- `suppressibleEventTypeMask`: CoreGraphics has no public names for the gesture event types; the raw values are `NSEvent.EventType`'s. AppKit turns them into touches*WithEvent, swipe(with:) and begin/end gesture.
- `dockControlEventType`: type 30 is kCGSEventDockControl, the events WindowServer sends the Dock for its trackpad gestures, including the swipe between Spaces (HID type 23, kIOHIDEventTypeDockSwipe). Private; named in https://github.com/jurplel/InstantSpaceSwitcher/blob/main/Sources/ISS/ISS.c, which intercepts them with a session event tap.

## Held click and drag-and-drop

- `NavigationGestureRecognizer.heldDropFingerCount`: the finger holding a click is still a contact to macOS. Three fingers swiping beside it make four, which macOS takes for its own four-finger gesture; it then stopped moving the pointer until the drop (2026-10-26). Two fingers beside the held one make three, and macOS's own three-finger gestures must already be off for Stagehand's swipe.
- `GestureCallbackState.pointerLockedBesideHeldClick`: once macOS takes the held click and the fingers beside it for its own gesture, its trackpad handling stops moving the pointer for the whole touch until every finger lifts. The held finger does not lift until the drop (SkyLight SystemGestures, 2026-10-26, with Stagehand's gestures off too).
- `GestureCallbackState.suppress`: a Dock gesture event beside a held click means macOS has locked the touch.
- `GestureCallbackState.suppress`: passing the Dock's events through ran the Space swipe, and passing the first one as cancelled made the Dock follow the held finger (4e4ce6a, 2026-10-26). Neither freed the pointer, which macOS locks either way.
- `GestureCallbackState.process`: only the main thread can read the drag pasteboard, so whether a held click carries a drop is asked there.
- `postHeldClickDrag`: CGEvent posting is thread-safe but asynchronous. Reading the cursor every frame can return a position from before the previous post and lose that frame's movement, so the cursor is read only at a reanchor. Movement under one point is kept for the next frame so a resting finger's jitter does not shake the cursor.
- `syntheticPointerHoldoff`: real drags arriving within 50 ms stop Stagehand's own pointer moves, so the two never move the pointer together.

## Native trackpad gesture settings

- `InputController.nativeGestureConflicts`: macOS publishes no API for these bindings. The preferences live in `com.apple.AppleMultitouchTrackpad` and `com.apple.driver.AppleBluetoothMultitouch.trackpad`. System Settings > Trackpad > More Gestures is authoritative.
- `TrackpadThreeFingerHorizSwipeGesture`: 1 is three-finger "Swipe between pages"; 2 is "Swipe between full-screen applications". `TrackpadThreeFingerVertSwipeGesture`: nonzero is Mission Control or App Exposé. These values are observed, not documented.

## Event taps

- `EventTapThread`: every key event on the system waits for a keyboard tap's callback, and the app-input tap filters every scroll and gesture event. Each tap runs on its own thread so it never waits behind the main thread or Accessibility calls.
- `EventTapThread.stop`: invalidating a tap from another thread does not wake its run loop, so the run loop is also stopped.
- `CGEventType.disablesTap`: macOS disables a tap that times out or on user input and tells the callback with tapDisabledByTimeout or tapDisabledByUserInput. Events may have bypassed the tap by then.
- `OwnerInputMonitor.stop`: disabling a tap makes macOS call back with tapDisabledByUserInput, so the recording is closed first.
- `FocusInputGate.tapReenableDelays`: after re-enabling a tap, protection resumes only once `CGEvent.tapIsEnabled` confirms it. Retries wait 250 ms, 1 s, then 5 s.
- `OwnerInputMonitor.Environment.live`: a HID-level tap sees real input before any session tap, Stagehand's included, can hold or drop it.
- `OwnerInputMonitor`: HIDIdleTime cannot tell a touched run from an untouched one, because synthetic events reset it. A CGEvent carries the process ID of the process that created it.
- `OwnerInputMonitor.Environment.live`, `FocusInputGate.isSecureInputEnabled`: without Accessibility permission, or with Secure Keyboard Entry on, key events are hidden from taps.
- `eventUptime`: `CGEventTimestamp` is documented in nanoseconds but has been mach ticks on Apple silicon.

## Keyboard

- `InputController.start`: Carbon runs the hot key handler on the application event loop (the main thread). The event carries no time of its own.
- `InputController.shouldDispatchHotKey`: a chord the keyboard tap consumes never reaches Carbon. Stagehand command chords pass through the tap to Carbon.
- `FocusInputGate.route`: a held key autorepeats until a transfer commits, which would fill the buffer in seconds. Holding the first press and its release is enough.
- `FocusInputGate.route`: a key-up can be missed while Secure Input is on or the tap is unavailable, so a fresh press overrides stale held-key state.
- `FocusInputGate.startAvailabilityWatch`: with Secure Input on or the tap disabled, new keys bypass the gate while held keys would replay later, reordering typing and splitting key down/up pairs. Held input is dropped instead.
- `FocusInputGate.defaultTransferTimeoutMilliseconds`: focus confirmation can take long when Accessibility is slow; typing is held up to 4 s.
- `ShortcutBinding.requiredModifiers`: Shift or Caps Lock alone would capture ordinary typing.
- `ShortcutBinding.maximumVirtualKeyCode`: virtual key codes above 0x7F are not keyboard keys.
- `ShortcutBinding.systemChords`: ⌘Q, ⌘W, ⌘Tab, ⌘Space, ⌘H, ⌘M, ⌃⌘Q and ⌥⌘Esc belong to macOS.
- `ShortcutBinding.action(forKey:modifiers:in:)`: Caps Lock state arrives in the event flags, so matching treats it as optional.
- `ShortcutBinding.isLegacyWidthDefault`: before preference version 1, width shrink and grow were ⌥⌘1 and ⌥⌘2.

## Core

- `InstanceLock`: two Stagehand processes moving the same windows fight over frames and restore each other's parking. The kernel releases a flock() when the process exits, so a crash leaves no stale lock.
- `FocusOutlineGeometry`: PassKit stops Touch ID while any other process's window lies over its payment sheet, however transparent (logs, 2026-11-14: `Payment UI is occluded: true`).
- `WindowLayout.placements`: Accessibility coordinates have y growing downward. An app's accepted size constraints win over the size Stagehand requests.
- `DisplayID`: the CoreGraphics display UUID string stays the same across reconnects.
