# Stower development guide

Stower is one SwiftUI application for iOS, iPadOS, and macOS 27. It compiles in Swift 6 mode with Xcode 27 and shares its implementation through `StowerPackage`.

## Architecture

- `StowerFeature` (sources in `StowerPackage/Sources/StowerFeatureV2`) contains the TCA app domain, SwiftUI screens, reader, ingestion clients, Foundation Models integration, and App Intents.
- `StowerData` contains SQLiteData tables, migrations, repositories, CloudKit sync, and shared ingestion payloads.
- `Stower/StowerApp.swift` is the thin application entry point.
- `StowerShare` writes imports into the shared SQLite ingestion queue.
- `StowerSafari` and `BrowserExtension` are the Safari web extension; it hands URLs to the app through `stower://save`.
- `StowerFeatureV2Tests` uses Swift Testing and TCA `TestStore`.

Open `Stower.xcworkspace` and use the unified `Stower` scheme for both iOS and macOS. There is no `StowerMac` project/package and no SwiftData stack.

## Implementation rules

- Put shared product work in `StowerPackage`; change the app shell only for lifecycle, commands, assets, entitlements, or target wiring.
- Use modern TCA reducer composition, `EffectOf`, presentation state, and dependency injection.
- Use SQLiteData/StructuredQueries for persistence and database-backed observation for UI-visible data.
- Add schema changes as new non-destructive `DatabaseMigrator` migrations. Never alter an already shipped migration.
- Inject clocks, UUIDs, and coordination boundaries. Use actors for shared mutable background state and `@MainActor` only for UI/session state.
- Do not use `@unchecked Sendable` in application code or blanket module-wide main-actor isolation.
- Keep WebKit as the offline reader. Use native PDF presentation for original PDFs.
- Keep Foundation Models on-device. Work that a reader panel started is cancelled when the panel closes. Briefs and topics for saved articles are made one at a time by `BriefQueueFeature`, which is cancelled when the app goes to the background and carries on from what the database says is left.
- What the model writes is checked in plain code before it is saved, and nothing it guesses is shown as a fact about the reader.
- Add Swift Testing coverage for reducer behavior and persistence changes.

## Commands

`Scripts/run-tests.sh` runs everything a pull request needs: lint, package tests, both builds, and every simulator test on an iPhone and an iPad simulator at once. Each step has a time limit and the first failure stops the run. `Scripts/run-tests.sh simulator` runs only the simulator tests. No article has to be saved first. The single steps:

```bash
cd StowerPackage && swift test
swiftlint lint --config .swiftlint.yml --strict
xcodebuild build -workspace Stower.xcworkspace -scheme Stower -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO
xcodebuild build -workspace Stower.xcworkspace -scheme Stower -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

OS 27 simulator tests use `platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0`. For pull requests, GitHub (`.github/workflows/ci.yml`) runs SwiftLint on Linux. Xcode Cloud's "Pull request tests" workflow, which is set up in App Store Connect, runs the package tests through the `StowerFeature` scheme and the macOS and iOS builds. Its test machine has only the `ci_scripts` folder, so `ci_scripts/ci_pre_xcodebuild.sh` copies in any repository files that tests read. UI tests are run locally before a PR. Merges to `main` ship to TestFlight.

UI tests wait with `appears(within:)` and `disappears(within:)` from `UITestSupport.swift`, which look at once; XCTest's own waits first look after a second. Wait for the thing the next step needs, never for a fixed time. Do not use `-parallel-testing-enabled`: it makes new simulators for every run, and starting those overloads the Mac.

## Key paths

- App reducer: `StowerPackage/Sources/StowerFeatureV2/App/AppFeature.swift`
- Root navigation: `StowerPackage/Sources/StowerFeatureV2/ContentView.swift`
- Reader: `StowerPackage/Sources/StowerFeatureV2/Features/Reader/`
- Repository: `StowerPackage/Sources/StowerData/Data/StowerRepository*.swift`
- Tables and migrations: `StowerPackage/Sources/StowerData/Data/Tables.swift`, `Bootstrap.swift`
- Tests: `StowerPackage/Tests/StowerFeatureV2Tests/`
