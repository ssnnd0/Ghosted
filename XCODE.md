# Xcode Setup for Ghosted

## Repository

The Ghosted project is hosted at: https://github.com/ssnnd0/Ghosted

## Project Structure

`Ghosted.xcodeproj` defines exactly **two** targets and **one** shared scheme. There is
no test target in the Xcode project — the unit tests are a SwiftPM concern (see below).

### Targets

1. **GhostedCore** (`com.apple.product-type.framework`)
   - Cross-platform Swift library for geodesy, routing, and movement simulation
   - Imports only `Foundation` — no UIKit/AVFoundation, so it builds on macOS, Linux and Windows
   - Location: `Sources/GhostedCore/` (9 files)
   - No framework dependencies. Its *Frameworks* build phase is deliberately empty:
     a framework that links itself fails at link time.

2. **Ghosted** (`com.apple.product-type.application`)
   - iOS-only app shell that composes the on-device spoofing stack
   - Depends on the GhostedCore framework
   - Sources: `Sources/Ghosted/` (entry point, composition root, 1 Hz clock),
     `Sources/Spoofing/` (lifecycle state machine, native bridge, keep-alive),
     `Sources/Alerts/` (proximity warnings)
   - The Xcode target and SwiftPM `Ghosted` library product both compile
     `Sources/Ghosted/`, `Sources/Spoofing/`, and `Sources/Alerts/`.
     `Tools/IOSTypeCheck/check.sh` also type-checks the iOS code against stub SDK modules.
   - `xtool.yml` selects the `Ghosted` library product and supplies its app bundle ID,
     plist overlay, and icon. The same `@main` app entry point is shared by both build systems.

### Scheme

Only `Ghosted.xcscheme` is shared. Its Test action has **no testables** — the 157
`GhostedCore` tests live in `Tests/GhostedTests/` and run through SwiftPM
(`swift test`), not `xcodebuild test`.

## Linking the real device backend

`Sources/Spoofing/IdeviceNativeBackend.swift` talks to the device through
[jkcoxson/idevice](https://github.com/jkcoxson/idevice) (MIT, the library StikDebug is built
on). It is wrapped in `#if canImport(IDevice)`, so it does nothing until that module exists.

**What has been checked:** the file type-checks against the library's real generated header
(`Tools/idevice-abi/typecheck-backend.sh`), and the C error behaviour it relies on was observed
against the real library (`Tools/idevice-abi/check.sh`). **What has not:** building for iOS,
linking, and running on a device.

### Easiest: the CI workflow

Actions -> **Build iOS App with native backend (experimental)** -> Run workflow. It builds
idevice for iOS, links it into the app with build settings passed on the command line (the
Xcode project itself is unchanged), checks that `IdeviceNativeBackend` is in the binary, and
uploads `Ghosted-native-unsigned.ipa`. It has never been run; if a step fails, the
`Ghosted-native-build-log` artifact has the compiler or linker output.

### By hand, on a Mac

1. Build the device library (this is the library's own recipe):
   `cd ffi && BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)" IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --release --target aarch64-apple-ios --features obfuscate`
2. Put `ffi/idevice.h`, `swift/include/module.modulemap` and `libidevice_ffi.a` somewhere, then
   build with `SWIFT_INCLUDE_PATHS` (the header and module map), `LIBRARY_SEARCH_PATHS` (the
   `.a`) and `OTHER_LDFLAGS="$(inherited) -lidevice_ffi <flags>"`. The extra flags are whatever
   `cargo rustc ... -- --print=native-static-libs` reports; the workflow shows how.
3. The library's default features (`full` + `aws-lc`) already include everything the backend
   needs, including `tss`, which the disk-image mount uses to contact Apple's signing servers.
   Do not turn features off.

### What to check on a real iPhone, in order

- `LocalSpoofingManager.Config.loopbackHost` defaults to `10.7.0.1`, but idevice's own heartbeat
  example uses `10.7.0.2`. Use whichever address your loopback VPN app gives the device.
- `ddiMounted()` treats a non-empty `image_mounter_copy_devices` list as "mounted".
- idevice has a 5 second global timeout by default (`idevice_set_global_timeout`). A large
  disk-image upload may need it raised.

## Build Configuration

### iOS App Target

- **Product Name:** Ghosted
- **Bundle Identifier:** com.ssnn.Ghosted
- **Deployment Target:** iOS 17.4 (set once at project level, inherited by both targets)
- **SDK:** iphoneos
- **Device Family:** iPhone only (`TARGETED_DEVICE_FAMILY = 1`)
- **Swift Language Version:** 6.0 (matches `Package.swift`; no `SWIFT_LANGUAGE_MODE` override)
- **Main Interface:** `LaunchScreen` (`UILaunchStoryboardName`); Xcode-only, since xtool
  does not compile storyboards
- **Signing:** `CODE_SIGN_STYLE = Automatic`, `DEVELOPMENT_TEAM = ""` — set your Personal
  Team in Xcode for local device builds. CI bypasses signing on the command line only,
  so nothing in the project disables it.

### Framework Target

- **Product Name:** GhostedCore
- **Bundle Identifier:** com.ssnn.GhostedCore
- **Build Library for Distribution:** YES
- **Swift Language Version:** 6.0 (matches the app target and `Package.swift`)
- **Info.plist:** generated by the build (`GENERATE_INFOPLIST_FILE = YES`); there is no
  `Sources/GhostedCore/Info.plist`

> SwiftPM builds this same code in `swiftLanguageModes: [.v6]`, and both Xcode
> targets set `SWIFT_VERSION = 6.0`. The two toolchains apply the same concurrency
> rules to `GhostedCore`, so there is no weaker-checked path any more.

## App Resources

- **Launch Screen:** `Ghosted/LaunchScreen.storyboard`
- **App Configuration:** `Ghosted/Info.plist`
- **Assets Catalog:** `Ghosted/Assets.xcassets/`
  - `AppIcon.appiconset/` — iOS icons only; the macOS/watchOS entries are unreferenced
  - `AccentColor.colorset/`

`Config/Ghosted.entitlements` is wired in via `CODE_SIGN_ENTITLEMENTS` on the app
target. It is **empty by design** — this design needs no private entitlements, which is
what keeps the build installable through AltStore/SideStore. Keeping the setting pointed
at the file (rather than leaving it orphaned) means an entitlement can be added in one
place instead of requiring new signing configuration.

`Ghosted/Info.plist` is the Xcode app's Info.plist. xtool uses
`Config/Ghosted-xtool-Info.plist` as an overlay containing the runtime keys the app needs.
Both declare `UIBackgroundModes = [audio, location]`, which `BackgroundKeepAlive` requires:
setting `allowsBackgroundLocationUpdates = true` without the `location` mode raises
an Objective-C exception and crashes the app. File sharing is enabled so the pairing
file, the DDI folder and `cameras.geojson` can be dropped into Documents.
The xtool overlay also sets `MinimumOSVersion` to 17.4, matching the app's runtime requirement
even though the package's major-version platform declaration is iOS 17.

xtool does not compile `LaunchScreen.storyboard` or the asset catalog. Its app bundle
uses the 1024px PNG referenced by `iconPath`; the launch-screen name is omitted from the
xtool plist overlay. The app creates its window and interface programmatically (`SceneDelegate`, declared in the plist's scene manifest).

`ExportOptions.plist` at the repo root is **not** used by CI — CI has no signing identity
and zips an unsigned `.app` into an IPA by hand. It is used locally, for a signed archive:

```bash
xcodebuild -scheme Ghosted -configuration Release -archivePath build/Ghosted.xcarchive \
           -destination 'generic/platform=iOS' archive
xcodebuild -exportArchive -archivePath build/Ghosted.xcarchive \
           -exportPath build/export -exportOptionsPlist ExportOptions.plist
```

Requires a signing identity; it fails with `No signing certificate "Mac App Distribution"`
or similar otherwise.

## Key Build Phases

### iOS App Target (`Ghosted`)

| Order | Phase | Contents |
|---|---|---|
| 1 | Sources | App shell, route planner/streamer, spoofing backend and manager, background keep-alive, and proximity alerts |
| 2 | Resources | `LaunchScreen.storyboard`, `Assets.xcassets` |
| 3 | Frameworks | `UIKit.framework` (SDKROOT), `GhostedCore.framework` |
| 4 | Embed Frameworks | `GhostedCore.framework` (`CodeSignOnCopy`, `RemoveHeadersOnCopy`) |

Notes:
- `Info.plist` is **not** in Copy Bundle Resources. It is referenced only by
  `INFOPLIST_FILE`; copying it produces a `duplicate output file` error.
- `GhostedCore.framework` must be both linked *and* embedded, or the app builds
  cleanly and then crashes at launch with a missing-framework dyld error.
- A `PBXBuildFile` entry may belong to exactly one phase. Sharing one ID across the
  app's and the framework's Frameworks phases makes the framework link itself.
- `AVFoundation`, `CoreLocation`, `Network` and `Security` are **not** listed in the
  Frameworks phase. Swift emits autolink flags from each `import`, so explicit entries
  would be redundant.

### GhostedCore Framework

- Sources: all 9 `.swift` files in `Sources/GhostedCore/`
- Frameworks: empty (by design)
- Public interfaces exposed via module definition

## SwiftPM and xtool

```
swift build
swift build --target GhostedCore
swift test
```

`Package.swift` declares `platforms: [.iOS(.v17), .macOS(.v13)]`, a `Ghosted`
library product for xtool, and the `GhostedCore`, `Ghosted`, and `GhostedTests` targets.
On a non-iOS host the iOS implementation is excluded by platform guards and
`GhostedApp.swift` supplies a stub entry point. On iOS, `xtool dev` packages, signs,
and installs the `Ghosted` product using the configuration above.
`.github/workflows/swift.yml` runs `swift build` and `swift test` on macOS.

The 157 tests cover `GhostedCore` only. `swift test` does not exercise iOS app behavior.
The iOS sources are also type-checked by the stub-SDK harness, and the real Xcode build
checks them against Apple's SDK:

```bash
Tools/IOSTypeCheck/check.sh        # type-check the iOS layer against stub SDK modules
python3 Tools/validate-pbxproj.py  # structural check of this project file
```

Both run in CI — the first in `app-typecheck.yml`, the second (via the same job) for the
project file. The real Xcode build in `build-ipa.yml` remains the only check that
validates `@objc`/`#selector` and Apple's real SDK annotations.

## Opening in Xcode

1. Clone the repository
2. Open `Ghosted.xcodeproj`
3. Select the **Ghosted** scheme and an iOS device or simulator
4. For a physical device: set your Personal Team under Signing & Capabilities, and
   install the app's provisioning profile on the phone (Settings → General → VPN &
   Device Management → trust the developer)

## Using the app

The shell has a **Start session** button that runs the real bring-up sequence —
loopback probe, pairing load, Developer Mode check, DDI mount, channel open, then
background privileges. **On a simulator or a phone without Developer Mode, Developer
VPN and a DDI folder in `Documents/DDI/`, it will fail**, and the status line shows
which step blocked. That is the intended behaviour: `SpoofError` distinguishes
"retry later" from "the user must fix something first".

Drop these into the app's `Documents` folder (file sharing is on):
- `cameras.geojson` — camera export; without it proximity alerts are inert
- `DDI/` — containing `BuildManifest.plist`, `Image.dmg`, `Image.dmg.trustcache`

## Deployment Requirements

The iOS app requires:

- iOS 17.4 or newer
- Developer Mode enabled on device
- Fresh pairing file for DDI management
- Loopback VPN active and connected to Wi-Fi
- Matching DDI mounted for the installed iOS build
- CoreDevice/RSD location channel opened and heartbeat maintained
- Background audio + location execution — **enabled** in `Ghosted/Info.plist` and
  armed by `BackgroundKeepAlive` once the session is up. Silent-audio keep-alive
  violates App Store guidelines, so this build is sideload-only.

See ARCHITECTURE.md and AUDIT.md for the runtime contract and current state.
