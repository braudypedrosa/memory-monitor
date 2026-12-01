# Memory Monitor

Click **RAM** in the menu bar to see how your Mac is handling memory and which apps have the largest footprints. Memory Monitor is a native SwiftUI and AppKit app for Apple Silicon. It refreshes every five seconds and keeps a five-minute chart so you can follow a change as it happens.

Choose **Processes** to review quiet processes across your five largest app groups, or select an app name to see its complete measured process list. An optional **Chrome Tabs** view shows tab titles and footprints from the visible rows of Chrome’s Task Manager.

<img src="docs/images/process-review.png" width="390" alt="Example process footprints across five apps, sorted from largest to smallest">

The screenshot uses example apps and readings.

## Build and run

You’ll need an Apple Silicon Mac, the Xcode Command Line Tools, and a local Apple Development code-signing identity. The deployment target is macOS 13. The app has been verified on macOS 26.2.

To build a local copy, run

```sh
git clone https://github.com/braudypedrosa/memory-monitor.git
cd memory-monitor
./build.sh
open 'dist/Memory Monitor.app'
```

Look for **RAM** in the menu bar. The app runs without a Dock icon.

- [Usage guide](docs/usage.md) covers memory readings, process actions, Chrome permissions, and troubleshooting.
- [Development guide](docs/development.md) covers local signing, build output, and test commands.
- The app and menu bar icons include their [third-party license notice](Resources/Icons/LICENSE.md).
