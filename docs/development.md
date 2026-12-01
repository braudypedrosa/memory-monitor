# Developing Memory Monitor

## Build a local copy

Use an Apple Silicon Mac with the Xcode Command Line Tools and a valid Apple Development signing identity available to the current user. If the command-line tools are missing, install them with `xcode-select --install`. From the repository root, run

```sh
./build.sh
open 'dist/Memory Monitor.app'
```

The [build script](../build.sh) compiles the Swift sources with optimizations, Swift 5 language mode, and the target `arm64-apple-macosx13.0`. It creates the app bundle, copies the app icon, the menu bar glyph, and their [license notice](../Resources/Icons/LICENSE.md), signs the bundle, and verifies the signature. The build is for local use and does not perform notarization.

### Signing and permission troubleshooting

The script automatically selects the identity when it finds exactly one valid Apple Development match. If it finds none, make a valid identity available first. If it finds several, select one explicitly. List identities locally, then substitute the chosen identity’s hash for the placeholder.

```sh
security find-identity -v -p codesigning
MEMORY_MONITOR_SIGN_IDENTITY='<identity hash>' ./build.sh
```

The build requires certificate-backed signing and rejects the ad hoc identity `-`. Use the same signing identity across rebuilds so macOS can recognize the app for Accessibility. If Chrome tab refresh still requests permission, check the entry for the copy you are running in **System Settings > Privacy & Security > Accessibility**. [Chrome setup and data handling](usage.md#inspect-chrome-tabs)

## Verify changes

Run the full suite from the repository root in a logged-in macOS session. The process fixtures launch disposable local apps and helpers. Use a toolchain with Swift 6 support for the process-exit fixture.

```sh
./Tests/run-all.sh
```

To isolate app-quit or process-exit behavior, run the corresponding fixture directly.

```sh
./Tests/run-quit-test.sh
./Tests/run-process-exit-test.sh
```

The [quit fixture](../Tests/run-quit-test.sh) exercises normal application quit and rejection of stale or mismatched targets. The [process-exit fixture](../Tests/run-process-exit-test.sh) exercises individual helper termination, including a helper that ignores the signal. The sampler and parser tests in [Tests](../Tests) cover memory accounting, temperature decoding, and interpretation of Chrome Task Manager rows.

To verify an existing local bundle’s signature, run

```sh
codesign --verify --deep --strict 'dist/Memory Monitor.app'
```

## Report a problem

Include your macOS version, chip model, the view you opened and what you expected to see. For a ranking issue, note how long the app had been sampling. Remove personal tab titles, document names and local paths from screenshots before sharing them. [GitHub issues](https://github.com/braudypedrosa/memory-monitor/issues)

[Back to the project overview](../README.md)
