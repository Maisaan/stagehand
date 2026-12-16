import os

/// Diagnostic lines go to the unified log. Nothing here carries window titles
/// or other user content, so every value is marked public to stay readable.
let windowSystemLogger = Logger(subsystem: "app.stagehand.Stagehand", category: "window-system")
