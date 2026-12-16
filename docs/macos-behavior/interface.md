# macOS behaviour behind the interface

What macOS does that shaped Stagehand's overlays, panels, Settings and onboarding, with the symbol that depends on it.

## Window ordering, WindowServer cost and Spaces

- `NavigationHUDGeometry.panelFrame`: resizing a panel is a synchronous WindowServer round trip. Under load it took 150 to 900 ms (2026-10-26). The panel stays at the widest bar's frame and only its content changes.
- `FocusBorderPanels.panel(at:)`: the border sits at level normal + 1. That is above a clicked normal window and below floating windows such as picture-in-picture.
- `FocusBorderPanels.update`: each `setFrame` is a WindowServer round trip and queues behind a slow window-list call. It stays synchronous, also during a native live resize.
- `FocusBorderPanels.update`: relative ordering does not reliably raise a panel above another app's window. `orderFrontRegardless` is used, and it stays within the panel's level.
- `OverlayPanel`: a panel that joins all Spaces, or is a full-screen auxiliary, follows the native Space swipe animation. Overlay panels avoid both.
- `NavigationOverlays.hide`: panels bind to the Desktop they were created on. They are recreated on the next presentation so a Start on another Desktop binds them there.
- `NavigationOverlays.suspend`: a new HUD panel lays out and draws on its first presentation. After unlock that was a 60 to 260 ms main-thread stall, so suspend keeps the panels.
- `ContestedWindowPlaceholders.show`: placeholders are ordered back. With a negative gap a placeholder in front would cover the focused window and take its clicks.
- `DesktopCards`: the cards sit at desktop-icon level + 1, so every window covers them.

## Pointer and clicks

- `NavigationOverlays.installMouseMonitors`: after a release, no `mouseMoved` arrives until the pointer moves. Mouse-up is monitored too.
- `NavigationOverlays.hudIgnoresPointer`: a panel that accepts mouse events also catches clicks in its transparent padding (2026-10-27). The HUD ignores the pointer outside its content.
- `NavigationOverlays.hudPanel` and `HUDContainerView`: the local monitor sees moves over the panel only if it has `acceptsMouseMovedEvents` and a tracking area.
- `NavigationOverlays.pointerMoved`: while a button is pressed, `ignoresMouseEvents` stays as it is. Changing it would take over the release and drags.
- `NavigationOverlays.pointerMoved`: a mouse-up that ends a file drop must not open the file explorer.
- `FirstMouseHostingView`: takes the first click while the managed app stays key.
- `FileExplorerPanel.draggingSession(_:willBeginAt:)`: the whole drop target is released at once when a drag begins.
- `FileDragSource`: a folder opens on mouse-up, so the same press can still drag it out.
- `ShortcutHintsRibbon.installMouseMonitors`: the ribbon's panel ignores the pointer, so a monitor watches the pointer while it is visible.

## SwiftUI hosting and Core Animation

- `HUDContainerView`: `sizingOptions` is empty because the hosting view is laid out by frame.
- `HUDContainerView`: `masksToBounds` stops content from travelling over the menu bar at the notch.
- `HUDContainerView`: Liquid Glass casts its own shadow, so the layer shadow is turned off under it to avoid a double shadow.
- `HUDContainerView.hiddenTransform` and `SettingsPanelWindow.hiddenTransform`: AppKit resets a backing layer's anchor point at commit. The transform compensates for it.
- `NavigationOverlays.presentHUD`: the enter transform needs the final bounds. A content-only change can wait for the next layout pass.
- `NavigationOverlays.updateNavigation`: publishing to `NavigationHUDModel` re-renders its SwiftUI content synchronously.
- `ShortcutHintsRibbon.makePanel`: `.intrinsicContentSize` is needed for `fittingSize`, but it does not resize the panel.
- `FileExplorerSurface.layout`: when loading ends during the expansion, the animation clock is kept and both endpoints are redrawn.

## Corners and the edge light

- `WindowCornerRadius.cornerRadius(windowNumber:)`: WindowServer reads 0 for a window with a clear background.
- `WindowCornerRadius.cornerRadius(windowNumber:)`: SkyLight's `SLSWindowIteratorGetCornerRadii` returns four radii in a private order. The array's ownership is undocumented, so it is taken unretained, as JankyBorders does.
- `WindowCornerRadius`: values over 64 come from the app, not the system.
- `WindowCornerRadius`: 0 means a square window, not "unknown". Stagehand does not guess a radius for it. `FocusBorderController` logs `window_corner_radius_zero` once per ordinary window that reads 0.
- `WindowCornerRadius.cornerRadius(windowNumber:)`: Stagehand's own windows never come from WindowServer. They report AppKit's private `_cornerRadius` through `NSWindow.contentCornerRadius`, validated and nil if it goes away.
- `NSWindow.contentCornerRadius`: AppKit draws a titled window's frame at the native corner even with a clear background. That was 16 pt on macOS 27.2.
- Settings once drew its own 26 pt panel and told the border 26 (2edbdfb, 2026-09-17). Two outlines met at each corner and the border followed the wrong one. It was replaced by following macOS's radius (770da11, 2026-12-16, owner decision).
- `WindowCornerRadius.displayedRadius`: on macOS 26 and later, `NSAlert` sheets draw with `NSGlassContentFrameView` in a clear window. They read 0 but show 26 pt (059ad1c, 2026-12-07).
- `CachedCorner`: the window's corner retries an unresolved read on every shape refresh. A sheet's retries only once it has a window number (059ad1c).
- `EdgeLightMask`: a continuous corner bends over about 1.53 radii along each edge.
- `EdgeLightMask`: Core Graphics draws a shadow only together with its shape, hence the offset trick. Shadow offset and blur are in pixels, not points.
- `FocusOutlineGeometry`: PassKit withholds Touch ID while any foreign window overlaps its sheet (2026-11-14). The border is drawn as edge strips that never cover a window (ba29dd7).

## Settings, onboarding and panels

- `NSWindow.configureAsStagehandWindow`: dark appearance is pinned, so Light Mode cannot wash out the white dividers and fills.
- `NSWindow.configureAsStagehandWindow`: `[.auxiliary, .fullScreenNone]` keeps the window a Stage Manager utility that never joins a full-screen Space.
- `SettingsPanelWindow`: a display change can leave the frame off every screen.
- `SettingsPanelWindow` and `QuickControlsPanel`: a hidden hosting view still re-renders on every model change. `DormantContentView` detaches it while hidden.
- `SettingsPanelWindow.constrainFrameRect`: it must not nudge the frame during an animation.
- `FileExplorerPanel.constrainFrameRect`: the header sits in the menu bar around the camera housing.
- `OnboardingPanelWindow`: closing a sheet directly leaves its parent waiting. Esc and Command-W end the sheet instead.
- `AccessibilityOnboardingPage`: a fresh Accessibility grant may reach only a new process. A re-signed build needs the grant again.
- `OnboardingRelaunch`: the single-instance lock means the new copy waits for this process to exit before `open -n`.
- `SettingsView`: Settings stays alive while hidden, so the gap is synced at the root view.
- `ShortcutRecorderButton`: `NSEvent` modifier bits match `CGEventFlags`. Caps Lock must not turn Esc into a shortcut.
- `RGBHexColor.parse`: `UInt32(_:radix:)` accepts a leading sign, so it is rejected first.
- `SpaceColorPicker`: `NSColorPanel` sends a change on every pointer move.
- `SettingsView.windowRow`: reorder indices from the drop handler are tile indices.
- `GapInput.parse`: the locale's decimal comma is accepted. Grouping separators are rejected.
- `PhosphorIconCache.url`: `Bundle.module` traps when the bundle is missing. The installed app keeps the icons in Contents/Resources.
- `AppIconCache`: a cold icon lookup took about 73 ms on the main thread for Chrome.
- `ParkedEdgeCard`: lists running apps, so it works right after an automatic pause.
- `NavigationHUDModel.displayTitle`: VS Code-family editors title windows "file — workspace" with an em dash. `com.todesktop.230313mzl4w4u92` is Cursor.
