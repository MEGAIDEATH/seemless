# Seemless for iOS

A native SwiftUI + AVAudioEngine port of the Android app. The loop detector and loop renderer are
line-by-line Swift ports of the Kotlin `loopengine` module, checked against it (same loops, same
scores) by the tests. See [IOS_MIGRATION_REPORT.md](IOS_MIGRATION_REPORT.md) and
[FEATURE_PARITY.md](FEATURE_PARITY.md).

```
ios/
  project.yml                 XcodeGen spec (the .xcodeproj is generated, not committed)
  Packages/SeemlessCore/      platform-independent Swift package (also tested on Linux)
    Sources/SeemlessCore/
      LoopDetection/          Features (FFT, chroma, bands), BeatTracker, LoopAnalyzer, manual-loop tools
      Audio/                  LoopRenderer, Crossfade, lock-free ring buffer, WAV + Ogg Vorbis sources
      Metadata/               FLAC / Vorbis-comment tags
      Persistence/            models, JSON library store, loop resolution
    Sources/CStbVorbis/       stb_vorbis 1.25 (MIT / public domain) for Ogg Vorbis
    Tests/                    parity with Kotlin goldens, renderer audio tests, persistence, decoding
  Seemless/                   the app
    Core/AudioEngine/         AVAudioFile source, PlaybackEngine (AVAudioEngine), audio session + lock screen
    Services/                 library import, analysis queue, player controller
    Features/                 Library, Now Playing, Loop Candidates, Loop Editor, Saved Loops, Settings
  SeemlessTests/              app tests on the iOS Simulator (codecs, import, real engine rendered offline)
  scripts/                    test-audio generator and the Kotlin golden generator
```

## Build on a Mac

Requirements: macOS 14 or later, Xcode 16 (iOS 18 SDK), Homebrew.

```sh
brew install xcodegen
cd ios
xcodegen generate
open Seemless.xcodeproj
```

Tests: `swift test` in `Packages/SeemlessCore`, and in Xcode Product › Test (or
`xcodebuild test -project Seemless.xcodeproj -scheme Seemless -destination 'platform=iOS Simulator,name=iPhone 16'`).

## Signing and the IPA

Nothing secret is in the repository: `DEVELOPMENT_TEAM` in `project.yml` is empty.

**For SideStore** you do not need to sign anything yourself. SideStore re-signs every IPA with your
own Apple Account when it installs it. Build an unsigned IPA:

```sh
cd ios
xcodebuild -project Seemless.xcodeproj -scheme Seemless -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir -p build/ipa/Payload && cp -R build/dd/Build/Products/Release-iphoneos/Seemless.app build/ipa/Payload/
(cd build/ipa && zip -qry ../Seemless-unsigned.ipa Payload)
```

The GitHub workflow `.github/workflows/ios.yml` does exactly this on a macOS runner after the tests
pass, and publishes the IPA with the test logs on the `ci-results-ios` branch.

**Signing it yourself in Xcode** (to run from Xcode on your iPhone): select the Seemless target ›
Signing & Capabilities › Team, choose your team (a free Apple Account works for 7-day installs), and
change the bundle identifier if Xcode reports it is taken. Never commit the team change, certificates
or provisioning profiles.

## Install with SideStore (iPhone 12 Pro Max)

1. Get `Seemless-1.2.1-unsigned.ipa` onto the iPhone (AirDrop, Files, or download in Safari).
2. Open SideStore › My Apps › **+**, choose the IPA. SideStore signs it with your Apple Account and installs it.
3. As with every SideStore app on a free account, refresh it in SideStore within 7 days.

Cyanide is not needed: Seemless uses only public iOS APIs and no special entitlements beyond background audio.
