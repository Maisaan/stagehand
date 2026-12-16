# macOS behavior: input

What macOS does with keyboard, trackpad and event-tap input that Stagehand's input code depends on, with the evidence.

## Hidden preferences and launch arguments

- `GestureMonitor.disablePreferenceKey`: `defaults write app.stagehand.Stagehand StagehandDisableTrackpadGestures -bool YES` keeps the private MultitouchSupport framework from loading at all, as a recovery switch after a macOS update. Keyboard shortcuts still work.
