![Limit Meter](docs/preview.png)

# Limit Meter

Your Claude Code, Codex and Antigravity usage limits on the macOS desktop: how much of each window you've used, and how long until it resets.

- Bars for Claude (5-hour and weekly), Codex (5-hour and weekly) and Antigravity (Gemini).
- Native widget for the Edit Widgets gallery (macOS 14+), or a floating window on the desktop.
- Small, medium and large sizes. You choose which bars to show.
- The UI follows the system language (English or Czech).

## Install

Requires macOS 13 or later (the native widget needs macOS 14) and Apple's Command Line Tools.

```sh
zsh mac/build.sh
```

This builds a universal `Limit Meter.app` into `dist/` and installs it into `~/Applications`. On another Mac, double-click `dist/Nainstalovat.command` once. After that, the app updates itself whenever a newer build appears in `dist/`.

To feed in Claude Code's limits, choose **Connect Claude Code…** from the widget's menu. It adds a status line that saves the limits for the widget.
