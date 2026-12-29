# Building, testing and installing Seemless for iOS

## Requirements

- macOS 14 or later with Xcode 16 or later (CI uses the `macos-latest` runner image; the last
  successful build used the iOS 26 SDK). Deployment target: iOS 16.0 for the app, iOS 17.0 for the
  widget extension (`SeemlessWidgets`, embedded in the app; widgets simply do not appear on iOS 16).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). The Xcode project is
  generated from `project.yml` and is not committed, so it never drifts.
- For the shared engine package alone: any Swift 5.10 toolchain (macOS or Linux).

## Targets

| Target | What | Sources |
|---|---|---|
| `Seemless` | the app | `Seemless/`, `WidgetShared/` |
| `SeemlessWidgets` | WidgetKit extension: widgets, Live Activity, Control Center controls | `SeemlessWidgets/`, `WidgetShared/` |
| `SeemlessTests`, `SeemlessUITests` | app and UI tests | |

`WidgetShared/` holds what both sides need (the widget snapshot model, the App Intents, the Live
Activity attributes). The app and the extension share data through the App Group
`group.io.github.megaideath.seemless`; XcodeGen writes both entitlements files
(`Seemless/Resources/Seemless.entitlements`, `SeemlessWidgets/SeemlessWidgets.entitlements`) from
`project.yml`. When signing with your own team, enable that App Group (or your own, changed in
`project.yml` and `WidgetShared/WidgetSnapshot.swift`) for both bundle identifiers. ShazamKit catalog
matching additionally needs the **ShazamKit App Service** enabled on the app's App ID.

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
| UI tests (album identity, grid, theme/accent keep navigation and persist, mini-player clear of the tab bar at default and largest text and with the keyboard, search landing) on a seeded test library | iOS Simulator (CI; screenshots on the CI results (`refs/ci-results/ios`)) | part of the `xcodebuild test` command above |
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
P=build/ipa/Payload/Seemless.app
codesign --force --sign - --entitlements SeemlessWidgets/SeemlessWidgets.entitlements "$P/PlugIns/SeemlessWidgets.appex"
codesign --force --sign - --entitlements Seemless/Resources/Seemless.entitlements "$P"
(cd build/ipa && zip -qry ../Seemless-iOS-1.2.2-unsigned.ipa Payload)
shasum -a 256 build/Seemless-iOS-1.2.2-unsigned.ipa
```

The two `codesign --sign -` lines add an **ad-hoc** signature (no certificate, no identity): its only
purpose is to carry the App Group entitlement so SideStore/AltStore know to provide it when they sign
the app with your account. The IPA is still "unsigned" in the sense that matters: it must be signed by
the installer.

The workflow `.github/workflows/ios.yml` does the same on every push to `ios/**` after all tests
pass, verifies the bundle (identifier, version, minimum iOS, arm64, background audio, embedded widget
extension and its minimum iOS, Live Activities key, entitlements), writes
`SHA256SUMS.txt`, uploads them as a workflow artifact and copies them with the logs to the
CI results (`refs/ci-results/ios`).

## Signing

Nothing secret is in the repository: `DEVELOPMENT_TEAM` in `project.yml` is empty and no
certificate, profile or key is committed (`.gitignore` excludes them).

- **SideStore** re-signs the unsigned IPA with your own Apple Account when it installs it; you sign nothing.
- **Running from Xcode**: Seemless target › Signing & Capabilities › choose your team (a free Apple
  Account works for 7-day installs) and, if needed, change the bundle identifier. Do not commit that change.

## Install with SideStore

1. Download `Seemless-iOS-1.2.2-unsigned.ipa` and `SHA256SUMS.txt` (from the CI results (`refs/ci-results/ios`) or
   the workflow artifact; GitHub releases for iOS have not been published), and check the
   checksum (`shasum -a 256 -c SHA256SUMS.txt`).
2. Put the IPA on the iPhone (AirDrop, Files or Safari).
3. SideStore › My Apps › **+** › choose the IPA. Refresh it in SideStore within 7 days (free accounts).

Seemless needs background audio and, for widgets, an App Group. With a **free** Apple Account note:

- The widget extension is a second App ID; free accounts can register only a few App IDs per week.
- If the installed copy has no working App Group, Settings › Widgets › Widget data shows "Not
  available" and widgets ask you to open Seemless; the app itself works normally.
- Identify Song needs the ShazamKit App Service, which SideStore-created App IDs do not have; the app
  then explains that recognition is unavailable. (See RECOGNITION_AND_METADATA.md.)

None of this has been verified on a physical iPhone yet.

## Credentials

Last.fm (your own API key, secret and session) and ListenBrainz (your token) are entered in the app
and stored only in the iOS Keychain on the device. They are never written to the library files, logs
or the repository.
