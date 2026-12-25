# Building, testing and installing Seemless for iOS

## Requirements

- macOS 14 or later with Xcode 16 or later (CI uses the `macos-latest` runner image; the last
  successful build used the iOS 26 SDK). Deployment target: iOS 16.0.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). The Xcode project is
  generated from `project.yml` and is not committed, so it never drifts.
- For the shared engine package alone: any Swift 5.10 toolchain (macOS or Linux).

## Generate and open the project

```sh
cd ios
xcodegen generate
open Seemless.xcodeproj
```

## Tests

| Suite | Where it runs | Command |
|---|---|---|
| SeemlessCore (engine, logic, Kotlin parity) | Linux and macOS (CI: both) | `cd ios/Packages/SeemlessCore && swift test` |
| App tests (codecs, import, the real audio engine rendered offline, library features) | iOS Simulator (CI) | `xcodebuild test -project Seemless.xcodeproj -scheme Seemless -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO` |
| Android reference (`core`, `loopengine`) | JVM | `./gradlew :loopengine:test :core:test` (repository root) |
| UI tests (album identity, grid, theme/accent keep navigation and persist, mini-player clear of the tab bar at default and largest text and with the keyboard, search landing) on a seeded test library | iOS Simulator (CI; screenshots on the `ci-results-ios` branch) | part of the `xcodebuild test` command above |
| Device checks (background audio, lock screen, interruptions, Bluetooth, SideStore install) | a physical iPhone | manual; see IOS_MIGRATION_REPORT.md §8 |

### Regenerating the Kotlin parity goldens

The parity tests compare Swift results with values produced by the Kotlin code on the same input
(`Tests/SeemlessCoreTests/Fixtures/*goldens*.json`, `history.json`, `android_export.zip`). After a
deliberate change to the Kotlin reference:

```sh
KC=<kotlinc wrapper: outdir classpath sources...> KOTLIN_STDLIB=<kotlin-stdlib.jar> ios/scripts/make_history_goldens.sh
```

(`ios/scripts/kotlin_goldens/Goldens.kt` produces the loop-detector goldens in the same way.)

## Unsigned IPA (for SideStore)

```sh
cd ios
xcodebuild -project Seemless.xcodeproj -scheme Seemless -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir -p build/ipa/Payload && cp -R build/dd/Build/Products/Release-iphoneos/Seemless.app build/ipa/Payload/
(cd build/ipa && zip -qry ../Seemless-iOS-1.2.1-unsigned.ipa Payload)
shasum -a 256 build/Seemless-iOS-1.2.1-unsigned.ipa
```

The workflow `.github/workflows/ios.yml` does the same on every push to `ios/**` after all tests
pass, verifies the bundle (identifier, version, minimum iOS, arm64, background audio), writes
`SHA256SUMS.txt`, uploads them as a workflow artifact and copies them with the logs to the
`ci-results-ios` branch.

## Signing

Nothing secret is in the repository: `DEVELOPMENT_TEAM` in `project.yml` is empty and no
certificate, profile or key is committed (`.gitignore` excludes them).

- **SideStore** re-signs the unsigned IPA with your own Apple Account when it installs it; you sign nothing.
- **Running from Xcode**: Seemless target › Signing & Capabilities › choose your team (a free Apple
  Account works for 7-day installs) and, if needed, change the bundle identifier. Do not commit that change.

## Install with SideStore

1. Download `Seemless-iOS-1.2.1-unsigned.ipa` and `SHA256SUMS.txt` (from the GitHub release `ios-v1.2.1`
   once it is published, or from the `ci-results-ios` branch / the workflow artifact), and check the
   checksum (`shasum -a 256 -c SHA256SUMS.txt`).
2. Put the IPA on the iPhone (AirDrop, Files or Safari).
3. SideStore › My Apps › **+** › choose the IPA. Refresh it in SideStore within 7 days (free accounts).

Seemless needs no extra entitlements beyond background audio, so tools such as Cyanide are not needed.

## Credentials

Last.fm (your own API key, secret and session) and ListenBrainz (your token) are entered in the app
and stored only in the iOS Keychain on the device. They are never written to the library files, logs
or the repository.
