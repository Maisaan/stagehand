# Live acceptance

Use disposable documents or text fields for typing checks, not a shell or a production form. These checks require the built app's Accessibility grant and the physical trackpad. They are not marked as passed by the automated suite.

## Short cleanup check for focus and navigation

`./scripts/run-acceptance.sh` automates steps 2 to 4 against disposable probe windows. Quit Stagehand first, and keep hands off the keyboard and trackpad until it prints a result. It exits 0 only on PASS; an empty report, a FAIL or INVALID verdict, or a run longer than `STAGEHAND_ACCEPTANCE_TIMEOUT` seconds (default 180, after which it stops Stagehand) exits 1. It tests `STAGEHAND_APP` when set, otherwise `dist/Stagehand.app` from the last `scripts/build-app.sh`, otherwise `/Applications/Stagehand.app`; the chosen build needs its own Accessibility grant. It manages only the probe's windows, makes rapid switches in both directions with reversals, switches between two spaces, arranges all three windows as one tile with ⌃⌥ W (one wide over two), moves focus between its panes, swaps two panes, and breaks it apart with ⌃⌥ U (`Tile steps: 7 of 7`), checks where typing lands during and after transitions, pauses, verifies restored frames, and summarizes focus times and any pauses from the log. It does not cover trackpad gestures, Desktop changes, or other apps unless the system stage below is on; run the relevant manual checks below for those.

### Owner input

The second line of the report says whether anyone used the keyboard, mouse, or trackpad during the run: `Owner input during run: none`, or `Owner input during run: 3 (keyboard 2, mouse 1), first at 4.2 s; result INVALID`. A touched run is not evidence, so its verdict is `INVALID (owner input)` instead of PASS or FAIL, and the script exits 1.

- **What counts.** Key presses and releases, modifier keys, pointer moves, clicks and drags, scrolling, and trackpad gesture events, from any source except events Stagehand created. Every CGEvent carries the process ID of the process that created it, and all synthetic input in the run (probe typing, the system stage's Desktop shortcut, the pointer drags Stagehand posts for a held finger) is created by Stagehand; the probe windows post nothing. The system stage's scaling change reconfigures the display and posts no input. The source state cannot tell them apart: Stagehand creates its events from the HID system state, as hardware does. Input posted by another app counts too.
- **How.** `OwnerInputMonitor` (StagehandPlatform) is a listen-only event tap at the HID level, where real input arrives before any session tap, Stagehand's included, can hold or swallow it. It only reads events and exists only during the run.
- **Unknown.** When the tap could have missed input, the line reads `unknown (<reason>)` and the verdict reads `PASS (owner input unknown)` or `FAIL (owner input unknown)`: the tap could not be created, the build lacks Accessibility permission, Secure Keyboard Entry was on at the start or end (macOS hides keys from taps then), or macOS timed out or disabled the tap during the run; the reason names which. Input that was seen still makes the run INVALID. An unknown run is not proof that it was untouched.

This replaces the HIDIdleTime re-check after acceptance runs: synthetic typing resets HIDIdleTime, so every run looked touched. The check before a hands-off run stays: start only when the screen is unlocked and HIDIdleTime is at least 120 s.

### System stage (opt-in)

`ACCEPTANCE_SYSTEM=1 ./scripts/run-acceptance.sh` adds two checks after the tile steps. Without it the run is unchanged. Each check reports `ok`, one `FAIL:` line per problem, or `not run (<reason>)` when a prerequisite is missing; a not-run check does not fail the run, but it is listed in the report and in the verdict line (`system stage: scaling change ok, desktop switch not run`).

- **Scaling change.** Parks one probe window by moving it to another space, switches the built-in display to the nearest scaled mode of the same shape with a different point size, and waits for macOS to report the new screen size and for Stagehand's next layout to read the parked windows again. Each parked window must still be parked, showing no more than its parking strip inside any screen's visible frame. It then switches back and checks the same. The screen flickers or fades twice. The mode is changed for Stagehand only (`CGConfigureOption.forAppOnly`), so macOS restores the user's mode if Stagehand exits, crashes, or is stopped by the runner's timeout; Stagehand also restores it explicitly at the end of the step, including after a failure. Not run when the built-in display is inactive (lid closed) or has no other scaled mode.
- **Desktop switch.** Posts the "Move right a space" shortcut (or "Move left a space" when the current Desktop is the last one) as real key events, checks that Stagehand suspends, starts no layout, and leaves the probe windows where they were while away, then posts the opposite shortcut. Stagehand must resume with the same spaces, order, widths, and focus, and a typed string must land in the focused probe. If anything fails while away, it still switches back whenever Stagehand's Desktop is not showing; if it cannot tell which Desktop is showing, it says so and leaves the return to you. Prerequisites: the built-in display has at least two Desktops, and both shortcuts are on in System Settings > Keyboard > Keyboard Shortcuts > Mission Control (read from `com.apple.symbolichotkeys`; a shortcut that was never changed may be missing there until it is turned off and on once). With other displays connected, macOS may switch the Desktop of the display in use; Stagehand suspends either way.

`ACCEPTANCE_HANG=1 ./scripts/run-acceptance.sh` adds the hang stage after the frame check, with a 300 s default timeout. It launches a third probe (`h`, two windows) with `--hangable`: SIGUSR1 blocks its main thread, so it stops answering Accessibility like an app showing the spinning cursor, and SIGUSR2 releases it; the probe releases itself after 90 s. `h-1` goes to space 2 and `h-0` to the end of space 1, so ribbon motion parks and moves both. Each check reports `ok` with its main-thread stalls, measured by the stage's own watchdog (a diagnostic run has none otherwise), or `FAIL:` lines and what it measured. Where the app is already marked as not answering, a single stall of 500 ms or more fails; a first encounter may cost up to 2 s in total, the waits before it is marked. Keys typed where none belong are uppercase, and any uppercase letter in any probe window fails the run.

- **First switch onto a freshly hung window.** From the last healthy window, the probe is held and `h-0` is switched to at once, with typing straight after: the path of the 2026-11-18 incident. Stagehand must keep running with both hung windows out of the layout.
- **Healthy navigation while hung.** Eight switches among the healthy windows, typing during every other one. No pause, no rejected focus, no single stall of 500 ms.
- **Pause and Start while hung.** Pause must leave at least one hung window pending (it cannot put them back), then Start must succeed without the hung windows in the layout.
- **Rejoin after answering.** The probe is released. Within 10 s both hung windows must be back without the ribbon's or macOS's focus moving, and typing after a switch to `h-0` must land there.
- **Set aside and rejoin while running.** With `h-0` last in space 1 and `h-1` in space 2, the probe is held during healthy navigation until it is set aside, then released: `h-0` must return to space 1 and `h-1` to space 2 without focus moving.
- **Switch to the hung app's other window.** `h-1` is placed next to `h-0` in space 1 and `h-0` is focused; the probe is held and the switch to `h-1` typed into. Stagehand must keep running, set the app aside, and deliver the keys nowhere.
- **Healthy navigation while flapping.** The probe stops and answers in turn (six cycles of 400 ms each) during eight healthy switches, as Terminal did on 2026-11-18.
- **Hung app's frames restored** on pause, and **typing during the hang stage** landed where expected.

Lock and unlock, external displays, and changes to the Dock position and menu-bar visibility stay manual: unlocking needs the password, and posting the lock notifications would only test Stagehand's own handling of them.

Run this on the build before and after a cleanup that touches focus, input, gestures, window ordering, parking, overlays, or lifecycle. Use the same apps, display, shortcuts, and signing identity for both runs. Confirm the rebuilt app still has Accessibility permission. Keep Diagnostic logging enabled.

1. Record the UTC start time for each run: `start_utc=$(date -u '+%Y-%m-%dT%H:%M:%S.000Z')`.
2. With two apps and two windows from one of them, make 30 rapid switches in both directions. Reverse direction during a transition. Include the navigation methods affected by the change. Type distinct short strings into disposable fields after several switches and check their destinations.
3. Click the focused window, switch to another app and back, and check that the focus border follows the real focused window. Pause Stagehand and check that the original window frames return.
4. Inspect only events since `start_utc` for unexpected pauses, layout failures, and rejected focus:

   ```sh
   jq -r --arg start "$start_utc" '
     select(.timestamp >= $start)
     | select(.event == "automatic_pause" or .event == "layout_failed" or
              (.event == "navigation_focus_confirmed" and .details.focusConfirmed == "false"))
     | [.timestamp, .event, (.details.reason // .details.operation // "")] | @tsv
   ' ~/Library/Logs/Stagehand/stagehand.log
   ```

   Compare focus times from the same run with the baseline. Investigate any new long delay, even if the app did not pause:

   ```sh
   jq -r --arg start "$start_utc" '
     select(.timestamp >= $start and .event == "navigation_focus_confirmed" and .details.focusReport)
     | [.timestamp, .details.operation, (.details.focusReport | fromjson | .elapsedMilliseconds)] | @tsv
   ' ~/Library/Logs/Stagehand/stagehand.log
   ```

Record the app pairs, pass/fail result, and any relevant log timestamps in the commit message or handoff. A modal dialog should still cause a safe pause, and an app that stopped answering is set aside (see the hang stage); this check uses ordinary responsive windows.

## Start and stop

- Grant Accessibility to the built Stagehand.app. Leave Input Monitoring disabled.
- Launch after setup with several ordinary windows on one native macOS Desktop; confirm Stagehand starts and arranges them without pressing Start.
- Launch without Accessibility granted; confirm Stagehand stays paused and leaves windows unchanged.
- Pause and Quit independently. Verify every managed window returns to its pre-Start frame. Stagehand must never minimize a window to the Dock.
- Repeatedly pause/start during navigation. No stale operation should move windows after pause.
- Arrange and share windows across several numbered spaces, with different orders and widths. Pause, close one shared window, and resume. Preserve the surviving memberships, orders, and widths; omit the closed window from every space.
- Repeat after an automatic pause caused by failed focus or parking. Resume should use the layout before an interrupted transition. If an app is still busy at resume, verify its windows regain their saved memberships when discovery recovers, including after another pause/resume.
- Cause one automatic pause with an app that answers but refuses focus, such as one with a modal dialog. After 100 ms, Stagehand should try to resume once. If the same failure persists, it must stay paused, restore the original frames, and offer Start for a manual retry. Manual Pause and Quit must cancel a pending retry. Switch native Desktops before the retry and verify it does not bind to the new Desktop.
- With disposable windows, force-quit Stagehand while a window is parked and another is in the ribbon. Relaunch it. Both windows should return to their pre-Start frames, and Stagehand should remain paused until Start. Close one window or quit its app before relaunch; recovery must leave unrelated and replacement windows alone. Repeat with Accessibility revoked; no recovery move should occur until permission returns.
- Quit an unrelated app during ribbon motion. Stagehand should cancel the stale motion and reconcile without pausing or sending buffered input to the terminated process.
- Open two same-size windows from one app, close one, and immediately create a replacement at the same frame. The survivor and replacement must keep distinct identities and memberships.
- Change native macOS Desktop. Stagehand should stay enabled but suspend input and layout work, without pulling windows into the new Desktop. Return and verify automatic resume with order and widths preserved. The system stage of `run-acceptance.sh` automates this with the keyboard shortcuts; repeat it by hand with the four-finger swipe.
- Repeat Desktop switching during window navigation. No buffered typing should be replayed on the away Desktop.

## Ribbon sizing and overlap

- Scrolling: active window fits; adjacent sliver remains visible with 95% width.
- Shrink and grow several windows independently; respect app minimum-size constraints.
- Inactive windows use 95% of available height and stay centered. Focus requests 100%. Apps with fixed/minimum/maximum heights stay centered at their actual accepted size.
- Navigate across both ends; there is no wrap.
- Reorder a window and verify focus stays with it.
- Grow a window from the 95% default to 100%, then shrink it and verify its individual width is retained.
- With the default presets, press Control + Option + 0 on a 95% window: it becomes 100%, then 50%, then 75%. Previous width preset (Control + Option + Shift + 0 once turned on in Settings > Controls; off by default) reverses the order. Set the presets to "40, 60" in Settings > Layout, confirm the field shows "40, 60" after Return, and confirm the shortcut now alternates between those two widths. Type "abc" and press Return: the previous presets return.
- Park an app that keeps its windows on screen (one that fails with `window_parking_failed`). Add it under Settings > Layout > Parked edge and navigate away from it again. The window stays at the side with at most the configured strip visible, behind the active window, and Stagehand does not pause. Pause: the window returns to its original frame. Remove the app from the list and confirm the next navigation pauses again.
- System Settings: the displayed percentage reflects its constrained width; focusing the last window leaves no unused space to its right.
- Apply a negative gap. Windows overlap horizontally with the active one above its neighbors. A full-width active window covers the available area.
- Drag a title bar, hold it still, then release. Reorder only on release; the window rejoins the ribbon instead of remaining detached.
- Drag a title bar and, still holding it, swipe with three fingers and press a navigation shortcut. The swipe does nothing (`gesture_ignored_for_pointer`); the shortcut switches, and its slide yields to the drag (`ribbon_motion_yielded_to_pointer`) until release.
- Carry a file to another window: in Finder, press and hold a file with one finger, move it a little so the drag starts, then land two other fingers and swipe (press first; fingers already resting when the click comes are not left out) to a window two or three windows away, and drop it there. Each swipe slides the ribbon fully, the pointer and the item keep following the held finger between swipes, and the drop lands in the destination window. Held finger plus two swiping are three contacts, so macOS's four-finger Space swipe must never start beside the drag: `syntheticPointerEvents` and `dockControlEventsWithheld` stay 0 on `drag_and_drop_ended`. Three fingers beside a carried drop do nothing, and two-finger scrolling is Stagehand's while the drop is carried. A plain four-finger swipe still switches Spaces, and a plain three-finger swipe still switches windows. Repeat with a navigation shortcut instead of the swipe, and with an external mouse holding the file (then three fingers swipe, as without a drag). Then drop and immediately drag a title bar: the ribbon must not lay out under that drag, and two-finger scrolling while a click selects text still scrolls.
- Drag-resize a scrolling window, including immediately after navigation. Its new width should be remembered within the allowed range.
- Drag the top edge of a centered half-height window to the top of the available screen. On release, it should fill the available height in one drag.
- Open a new window while Stagehand is running. Its first layout should keep its original width within the allowed range.

## Tiles

Use ordinary apps with Diagnostic logging on and the Tile gap at your usual value (for example −140). A refused tile change logs `tile_change_refused` with `decided` (`before_change` when known minimum sizes already rule it out, `after_layout` when the tile's own layout found it too big and undid it), `reason` (`tile_does_not_fit` with `requiredWidth` and `requiredHeight`, or `not_enough_windows`); neither may log `automatic_pause`.

- With four lone windows, press Control + Option + G on the first: the four become one 2×2 tile. Rows and columns are flush, the Pane gap shows between panes, neighbouring tiles overlap the tile by the negative Tile gap, and panes never overlap each other.
- Put GitHub Desktop (or another app with a minimum width) in the grid: its row takes the height it needs (660 pt for GitHub Desktop) and the other row the rest, and both rows stay aligned.
- Walk the grid with Control + Option + Left/Right/Up/Down, and hold Left/Right (Up/Down steps once per press). Focus moves pane by pane, the ribbon does not slide inside the tile, it slides when focus enters the next tile, and going back returns to the pane you left. The focus border outlines only the focused pane. Type immediately after each step and while holding; each string lands in the pane that was focused when it was typed.
- Control + Option + Command + Left/Right swaps with the pane on that side, leaves the tile at its edge as its own tile, and from a lone window joins the neighbouring tile at its facing edge. Each snaps without a slide and keeps focus.
- Control + Option + Command + Up/Down swaps the window with the pane above or below; at the tile's top or bottom edge it moves the window up or down a space. Control + Option + Command + Shift + Left/Right moves the whole tile along the ribbon.
- Control + Option + S, T and W from lone windows build side by side, stacked and one wide over two. With fewer windows than the layout needs, the app bar shows "Not arranged: this space needs N windows for that layout." and nothing moves.
- Arrange a window that has a minimum size, such as System Settings, until the tile cannot fit. The windows stay where they were (or snap back after one layout), the app bar shows a short note for about two seconds without taking focus, Stagehand keeps running, and typing after the note goes to the focused window. A second attempt is refused at once.
- Close one window of the grid: the remaining panes grow into its space and focus moves to the pane that took it.
- Control + Option + U breaks the tile apart into one tile per window, in the same order.
- Drag a pane's title bar onto another pane of its tile, then out to the side: on a pane, the two swap; outside, it becomes its own tile at the drop position. A lone window dropped onto a tile never joins it.
- Drag the edge between two panes: the pair trades space and the other panes keep theirs. Drag the tile's side edge: the whole tile takes that width. Drag the tile's own top or bottom edge: the window returns to the screen's edge.
- Change the Pane gap in Settings > Layout, including to 0: the panes move apart or touch; negative values are not accepted.
- Quit and relaunch an app with a window in a tile; pause and resume; switch spaces and back. The tile comes back whole. A window that returns after you resized the tile keeps your width plus its own share.
- Open a sheet or confirmation dialog on a pane's window. An ordinary attached sheet gets its own edge-light outline directly on the sheet's edges, and the window's outline dims and stops where the sheet begins; the dialog does not get a tile and keeps focus when its window is active.
- With Arrow shortcut swipes on, hold Control + Option + Command and swipe with three fingers: left/right moves the window (swap, leave or join a tile), up/down moves it within its tile or up or down a space.
- Run `BENCHMARK_MODES="busy busy-tiles" ./scripts/run-benchmark.sh` (hands off) and compare the switch lines: switches that reveal a multi-pane tile write each pane's frame once.

## Spaces and shared windows

- Move a window to an empty space without following. The outgoing space remains active.
- Move and follow. The moved window receives focus.
- With two windows from one app in a space, use Command + Control + Option + Up/Down. Only the focused window moves one space and remains focused. Up on space 1 does nothing. Down with only one window in the source space does nothing; repeat after moving from space 1 to 2 and confirm space 1 stays occupied.
- Close every window in space 2 while space 3 remains occupied. Space 3's windows move to space 2 with their order and widths. Minimize the only window in space 2 instead, then restore it; its original membership and space numbers return. Repeat with a temporarily unavailable window in space 3 while space 2 closes.
- Add the same window to two spaces; reorder and resize independently. Content is shared.
- Navigate away from a window that clamps fully offscreen moves, then return to it. Its parking and ribbon motion stay horizontal. An already visible shared window with unchanged geometry stays in place.
- Close a shared window. It disappears from both spaces.
- Remove one shared membership without closing the real window.
- Switch to an empty space from another app, by shortcut and by swipe, with nothing visible appearing. Stagehand becomes the active app: typing, ⌘V, ⌘W and ⌘Q reach no app. Open and dismiss Spotlight and Raycast there; typing in them works, and afterwards still reaches no app. Open an app from Spotlight: its window lands on the empty space. No `empty_space_focus_failed` or `automatic_pause`.
- Create a new window. It is inserted after the current window and receives focus.
- On a single display, swipe and press ⌃⌥ → at the last window, then repeat with ← at the first. The focused window stays in place. With Linked ribbons enabled, other ribbons can still advance to their own ends.
- Navigate down from the last occupied space. The empty desktop shows its space card. Open a window there and confirm it stays on that space, takes focus, and replaces the card.
- Swipe down (and press ⌃⌥ ↓) from the last occupied space: an empty space below opens, as above. Swiping down again does nothing; swiping up returns, and the empty space leaves the app bar.
- Quit an app whose window sits between two others (in a space of its own, too) and reopen it, or let it relaunch for an update, while another window is focused. Its windows return to their old spaces, order, widths, and heights; a space it left empty reopens in its old place. The log shows `relaunch_places_remembered` and `relaunched_window_placed`. Reopened while an empty space is active, it lands on that space instead and the log shows `relaunch_places_forgotten`.

## File explorer

- With Require notch hover off, press ⌃ Space away from the notch. The black panel expands around the camera into a Desktop list. The path and search controls sit clear of the camera. On an external display without a notch, it opens below the menu bar. Click the up chevron to collapse. With Reduce Motion on, opening and closing are immediate.
- With Require notch hover on, press the shortcut away from the notch. The explorer stays closed. Hover the notch and press the shortcut. The list replaces the app bar. Move away and press the shortcut again to close. Repeat with a different shortcut in Controls, then reset it.
- Open a long folder and drag the bottom edge to set a height limit. Scroll to the last file. Filter down to one result, drag a side to change width, then clear the filter. The list should shrink to fit and grow back to the chosen limit. Check that the top stays centered, short folders fit without empty space below the rows, and each display's width and height limit survive reopening and relaunch.
- With the bottom-left hot corner enabled, hold ⌃⌥ and move to that corner. Repeat with the pointer there first. The explorer opens at the notch immediately in both cases, regardless of the shortcut's hover requirement. Crossing the corner while carrying a drag or dropping there must leave it closed.
- Browse into a folder and back, type part of a filename, then select with the arrow keys. Escape clears the filter. A second Escape returns keyboard input to the destination app.
- Drag a file onto the app underneath. The explorer should disappear immediately and the original file should stay in place. Repeat with a folder and while swiping to a different window. Check that clicking outside dismisses the panel.

## Multiple displays

With only the built-in display, everything above behaves as before, the app bar sits under the notch, Quick Controls under its menu icon, and the shortcut hints at the bottom right. These checks need an external display.

1. Connect the display beside the MacBook (one side free on each). The new display gets the lowest empty space (`display_arrangement` logs it under `anchored`), and nothing moves on the built-in display.
2. With a shortcut set for Move space to the display on the right / left (no default), it moves the current space to the external display; focus and typing follow. The left one brings it back.
3. ⌃⌥ N to a space on the other display focuses that display. Swipes and ⌃⌥ ←/→/↑/↓ act only on the focused display, and ⌃⌥ ↑/↓ outside a stacked tile cycles only that display's spaces. ⌃⌥ ←/→ at the end of a ribbon crosses to the neighboring display and enters its space at the facing edge; a three-finger swipe at the end of a ribbon does not cross.
4. Click a window on the other display: focus moves there, with no layout on the first display and no `desktop_suspended`.
5. Parking: navigate on each display. No window ever shows on the neighboring display, at rest or mid-slide (`shared_edge_motion_snapped` counts the snaps). Windows park at the free edge, with no `window_parking_failed`.
6. Arrange the external display between two others: Stagehand keeps managing the built-in display alone and logs `display_arrangement_unsupported`, with no warning. Arrange the MacBook between two displays: Stagehand pauses, and Start refuses until it is fixed.
7. Unplug the external display: its spaces show on the built-in display, nothing is lost, and `automatic_pause` stays at 0. Replug it: the spaces return to it, with the same shown space.
8. Close the lid with the external display attached (clamshell): every space is on the external display, and there is no pause. Open the lid: anchored spaces return.
9. Share a window into the shown spaces of both displays. The real window is on the pointer's display and a placeholder on the other. Move the pointer across: the window follows, unless it is focused, without the app bar appearing; the log shows a `contestedWindowsFollowPointer` change, not a `refresh`. Type in the focused shared window while moving the pointer across: it never moves mid-typing. Click the placeholder: the window moves there and takes focus. Check the `contested_window_holder` triggers.
10. Switch the native Desktop on one display only: Stagehand suspends on every display and resumes on return.
11. Turn "Displays have separate Spaces" off (this needs a log-out) and repeat checks 1, 4, 5 and 10. Compare `native_space_readings`.
12. Use displays with different scaling and refresh rates: slides on each display run at its own rate, and the app bar sits under the right menu bar. Hover under each display's top center: the bar shows that display's space; clicking an app there focuses it on that display.
13. Drag a window by its title bar onto the other display: it joins that display's shown space at the drop position.
14. Run the whole procedure above, plus the Tiles checks, with the external display as the focused one. Then run the benchmark with the external display attached.

## Input and gestures

- Turn individual shortcuts off and confirm that they pass through without acting. Record replacements, including a Caps Lock chord, restart Stagehand, and confirm they persist. Reset each row and confirm the original enabled binding returns.
- Start recording a shortcut, then close Settings or switch to another app. Recording must cancel and the existing global shortcuts must resume. Starting a second recorder must cancel the first.
- Focus different apps with shortcuts, then immediately type unique text into disposable fields. Verify every character's destination.
- Repeat with two windows of the same app. Include rapid consecutive switches, held keys, key repeats, and modifiers held across a switch.
- Navigate away until Cursor is parked, then back repeatedly. No Dock animation, minimized state, or false focus failure should occur. Repeat with an app whose position is clamped by macOS.
- Repeat with the navigation overlay visible. App menus and input remain with the active real app.
- Open a confirmation dialog on a managed window. Switch away and back: the dialog stays with its owning window, does not get a tile, and keeps keyboard focus when that window is active. Repeat with two windows from the same app to check that the dialog follows the one that opened it.
- Open a dialog from an app with no other window, such as an app-modal alert or Xcode's component installer. It joins the ribbon and can be focused like a window. To reproduce one, run `scripts/build-probe.sh Discovery`, then `open -n dist/DiscoveryProbe.app --args --standalone-dialog`.
- Exercise a modal dialog: failed focus must pause/restore and visibly report withheld input. Exercise an app that stops answering (spinning cursor): after about 1.5 s Stagehand sets its windows aside with a notice, keeps managing the others, discards input aimed at it, and brings its windows back to their places without taking focus once it answers. Start succeeds while it is still hung.
- Minimize a ribbon window with Command-M, then immediately navigate onto and past its place in the ribbon. Stagehand must skip it without pausing (`window_unavailable` or `window_unavailable_detected` in the log, no `automatic_pause`) and return it to its membership when restored.
- Switch to a slow-activating app such as an Electron editor while the gesture or ribbon is moving. Focus may take longer, but the ribbon, app bar, and typing must not freeze while it activates.
- Revoke Accessibility while Stagehand is running, then trigger navigation. It must stop moving windows and report the unavailable protection instead of assuming permission remains valid.
- Check Setup when Secure Input is active. Do not assume interception remains available.
- Keep macOS navigation gestures set to four fingers, then enable Stagehand's three-finger gestures. Test every direction, fast/slow swipes, diagonal starts, and staggered finger landing/lifting.
- Enable Arrow shortcut swipes with Gesture navigation off. With Reverse shortcut swipe direction on, check Control + Option swipes in all four directions, then Command + Control + Option swipes left and right to move the current window (swap, leave or join a tile) and up and down to move it within its tile or a space. Each swipe should act like the opposite arrow. Turn Reverse shortcut swipe direction off and repeat; each swipe should act like the matching arrow. Record a custom arrow binding and confirm both direction modes use it; disable it and confirm the swipe no longer triggers it. Check plain swipes, Ctrl-only swipes, pressing modifiers after three fingers land, and releasing a modifier mid-swipe. Repeat with both switches on and confirm the arrow keys still perform the same actions.
- macOS four-finger navigation and ordinary two-finger scrolling must remain intact.
- With System Settings > Trackpad > Swipe between pages on two fingers, three-finger swipe fast and slow, with fingers landing a moment apart, over Chrome and T3 Code with back history, and rapidly alternate between them. Neither may go back or forward or keep a history arrow on screen. `appInputPassed` (on `gesture_motion_started`/`gesture_motion_resolved`, cumulative; a swipe's trailing events show up in the next snapshot) counts by time, not by sequence: `afterLift` includes any later scroll or mouse wheel, and `momentumAfterLift` any flick within 2 s. Read the split fields instead: `afterLiftKinds` (scroll phase `sN`, CG event type `gN`), `madeBeforeLift` (passed events made before the lift: the lifted sequence's own input, a leak), `tailEnds` (what ended each tail), and `lagMs`.
- Keep System Settings > Trackpad > More Gestures at four fingers for Mission Control, App Expose, and full-screen apps, and set Swipe between pages to two fingers or off. Stagehand's Setup warns about each three-finger binding it can read.
- Three-finger navigation must not also trigger native Desktop changes, content scrolling, clicks, dragging, or an app's own swipe. Swipe over a Chrome and a Safari page with history in both directions, over a Finder column view, and over a document in Preview: no page navigation or scrolling may occur, including from the momentum after a fast flick. Then lift one finger mid-swipe and keep the other two moving: the app must not start scrolling until all fingers lift.
- While Stagehand gestures are enabled, three fingers on the trackpad belong to Stagehand for the whole sequence, from the frame the third contact lands until every contact lifts. This includes a resting thumb or a palm edge the hardware accepted during a two-finger scroll, which holds that scroll until the lift; two-finger scrolling resumes immediately after. The lifted sequence's trailing scroll and touch events, which macOS delivers up to about half a second after the lift, are withheld until new fingers land or a new scroll begins (at most 1 s). The swipe's momentum stays withheld until it ends, even after the next fingers touch; only a two-finger scroll that actually starts moving leaves its own momentum to the app. The exception is a finger holding a click (pressed before any swipe, with fewer fingers than a swipe down): it is left out until it lifts, so three other fingers can swipe beside a window drag, or two beside a carried drag-and-drop (whose two-finger scroll is then Stagehand's); otherwise a two-finger scroll beside it reaches the app. With only Arrow shortcut swipes on, a three-finger sequence landing without a bound modifier belongs to the app for the whole sequence.
- Enable `--trace-gestures` and watch the cursor, Notification Center, and an authorization dialog while swiping. The input tap also filters gesture events, and must not interfere with them.
- Repeat on battery and after sleep/wake; check idle CPU and gesture availability.

## Interface

- The temporary app bar appears beneath the notch and disappears after navigation stops.
- A tile's apps share one backing in the app bar. Click each one: each focuses directly.
- Navigate repeatedly while the bar is entering, visible, and exiting. It stays present during successive changes, moves its active indicator, and dismisses only after the latest change. An old dismissal must never hide a refreshed bar.
- Enable Reduce Motion. The bar uses a fade without drop/scale movement; indicator changes do not travel between icons.
- Focus a dark window and a light one. The focus border is light on the window's edge, in the space color: a bright 1pt line and a glow that fades about 16pt into the window, stronger at the top than the bottom. Nothing is drawn outside the window. On each focus change it fades in from nothing in about 0.16 s, also while a navigation key is held.
- Resize the active window continuously. The border follows its actual frame without easing behind it, and its corners match the target window.
- Place a Google Meet picture-in-picture window across the active window's edge. The focus border stays above the active window and behind the picture-in-picture window.
- Switch from a managed window to another app and back, then focus another managed window with a click and with Stagehand navigation. The border remains visible above the focused window after each switch.
- Adjust the gap with the slider, typed values, Up/Down, and Shift+Up/Down while running. Input focus remains in the number field; no keys reach another app. Invalid values restore the previous value and out-of-range values clamp.
- Click outside the gap field onto empty settings background. The edit commits, the field loses focus, and the original click still reaches its target.
- Open the menu bar quick actions. The borderless panel appears immediately without an arrow to the menu bar icon. Neither the tile-gap field nor the space-color field receives focus until clicked.
- In menu bar quick actions, change the active space color with both the color picker and a typed hex value. The picker stays in front, the focus border and app bar update, and the value remains after reopening quick actions.
- With only one active or occupied space, open Settings and assign different colors to empty spaces. Close and reopen Settings and confirm the values remain. Move a window into each configured space and switch to it; the saved color appears on the focus border and app bar.
- Neither bar nor border shifts or resizes any window.
- In the App Store, click Get on a free app (or open Apple Pay in Safari). The sheet offers Touch ID with Stagehand running; cancel instead of buying. With Diagnostic logging, `/usr/bin/log show --last 2m --predicate 'process CONTAINS "PaymentAuthorization"' | grep occluded` ends in `occluded: false`.
- While a payment sheet is open, check a second app's ordinary sheet when possible. If WindowServer identifies a separate payment window elsewhere, the ordinary sheet keeps its outline. A payment sheet with no separate window stays protected. Cancel without buying.
- Open an attached sheet (such as an Xcode alert sheet or the Xcode Settings Apple Account sign-in sheet) and a standalone alert (`open -n dist/DiscoveryProbe.app --args --standalone-dialog`). The edge-light border hugs the sheet's or dialog's corners directly without floating outside, while the App Store Get Touch ID check above remains `occluded: false`.
- The current application owns the macOS menu bar, except while Stagehand settings are open or an empty space is active.
- Open Settings and confirm Stagehand appears in the Dock. Close Settings and confirm its Dock icon disappears while the menu bar item remains.
- Settings stay usable at the built-in display's current scaling.
- Change display scaling, Dock position, and menu-bar visibility while Stagehand is running. The ribbon and parking bounds must use the new visible frame without restarting. The system stage of `run-acceptance.sh` automates the scaling change; Dock position, menu-bar visibility, and connecting or disconnecting an external display (see Multiple displays) stay manual.
- Stagehand settings joins the ribbon, can be reordered, and regains focus through the same navigation controls.
- Swipe to a native fullscreen Space. The focus border must not follow or flash over the destination; it returns on the home Desktop.
- Resize settings to its minimum size and enlarge it. Content should adapt and scroll without clipping controls.
- Turn Launch at login on, quit Stagehand, then log out and back in. Stagehand should start automatically. Turn it off and repeat; Stagehand should stay closed.
- Disable Stagehand in System Settings > General > Login Items, return to Stagehand, and confirm the toggle is off with approval guidance below it.
- All nine spaces appear in Settings so their colors can be configured. Only occupied spaces and the current space appear in the menu. Numbered shortcuts can still reach unused spaces.
