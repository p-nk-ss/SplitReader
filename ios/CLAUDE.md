# Mirrolit iOS (native Swift / SwiftUI port)

Lives in `ios/`, beside the untouched Android app in `app/`. Design spec: `docs/superpowers/specs/2026-11-28-ios-port-design.md`. The root `CLAUDE.md` describes the Android app; its "Important Patterns" list is the behavioural reference the port must match.

## Commands (run from the repo root)

| Purpose | Command |
|---------|---------|
| Generate the Xcode project | `ios/tools/gen.sh` |
| Core tests | `swift test --package-path ios/Packages/MirrolitCore` |
| Data tests | `swift test --package-path ios/Packages/MirrolitData` |
| App build | `xcodebuild -project ios/Mirrolit.xcodeproj -scheme Mirrolit -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build build` |

Default simulator: **iPhone 17** (iOS 26.5). Any installed iOS 26.5 simulator works (`xcrun simctl list devices available`); "iPad Pro 11-inch (M5)" is the iPad check.

## Constraints that outlive the skeleton phase

- Minimum deployment target **iOS 26.0**, universal (iPhone + iPad). Bundle id `io.mirrolit.app.dev`. Packages declare `.iOS(.v26), .macOS(.v15)`, swift-tools 6.2 (`.v26` needs PackageDescription 6.2), Swift 6 language mode.
- **`MirrolitCore` imports Foundation only** — never UIKit/SwiftUI. It has no dependencies. `MirrolitData` depends on `MirrolitCore`; never the reverse. The app target depends on both.
- Tests use **Swift Testing** (`import Testing`, `@Test`, `#expect`), not XCTest. A new assertion must be seen failing once before it is trusted.
- The Xcode project is generated from `ios/project.yml` (XcodeGen, `App` is a synced folder). Run `ios/tools/gen.sh` after adding a target or package. **Never commit `Mirrolit.xcodeproj`**; build output goes to `ios/build` (`-derivedDataPath`), both gitignored.
