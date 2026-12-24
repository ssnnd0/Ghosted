# Ghosted

[![Build iOS app](https://github.com/ssnnd0/Ghosted/actions/workflows/build-ipa-native.yml/badge.svg)](https://github.com/ssnnd0/Ghosted/actions/workflows/build-ipa-native.yml)
[![Build Windows setup](https://github.com/ssnnd0/Ghosted/actions/workflows/windows-setup.yml/badge.svg)](https://github.com/ssnnd0/Ghosted/actions/workflows/windows-setup.yml)

Ghosted is an iPhone app that sets a simulated GPS location on the device itself, with no cable once it is set up. You can teleport, walk, fly or drive a route, and it plans routes that avoid known ALPR cameras.

> [!WARNING]
> For educational and authorized testing only. You are responsible for following the laws where you live. See [LICENSE](LICENSE).

## Download

| What | Link |
| --- | --- |
| **Windows setup tool** (installs the app on your iPhone) | [ghosted-setup.exe](https://github.com/ssnnd0/Ghosted/releases/tag/windows-setup-latest) |
| **Mac setup tool** (Apple silicon and Intel) | [ghosted-setup-mac.zip](https://github.com/ssnnd0/Ghosted/releases/tag/mac-setup-latest) |
| **Linux setup tool** | [ghosted-setup-linux.tar.gz](https://github.com/ssnnd0/Ghosted/releases/tag/linux-setup-latest) |
| **iPhone app** (unsigned IPA, latest build) | [Ghosted-native-unsigned.ipa](https://github.com/ssnnd0/Ghosted/releases/tag/native-latest) |
| Tagged versions | [All releases](https://github.com/ssnnd0/Ghosted/releases) |

Use the `windows-setup-latest` and `native-latest` links above. The older `v2026.12.*` releases hold an outdated build that cannot spoof location.

## Install

1. Windows: install iTunes or Apple Devices and plug in your iPhone once. Mac: nothing to install. Linux: install and start `usbmuxd`.
2. Download and run the setup tool for your computer: [Windows](https://github.com/ssnnd0/Ghosted/releases/tag/windows-setup-latest), [Mac](https://github.com/ssnnd0/Ghosted/releases/tag/mac-setup-latest) (not notarized, so try to open it, then go to System Settings > Privacy & Security and click Open Anyway) or [Linux](https://github.com/ssnnd0/Ghosted/releases/tag/linux-setup-latest). It signs the app with your Apple ID and installs it, and it copies the pairing file to the phone.
3. Turn on Developer Mode on the iPhone (Settings, Privacy & Security).
4. Keep the iPhone on Wi-Fi (any network, internet or not). iOS refuses the connection when Wi-Fi is off and mobile data is on. To connect on mobile data only, make two Shortcuts: "Ghosted Data Off" (Set Mobile Data to Off, then Open App Ghosted) and "Ghosted Data On" (Set Mobile Data to On, then Open App Ghosted). With Wi-Fi off, Connect runs the first, connects while data is off, then runs the second. This is untested on a phone.
5. Turn on the WireGuard loopback tunnel, then open Ghosted and tap **Start session**. The app names whichever step is blocking you.

No computer to run it? Sign the [IPA](https://github.com/ssnnd0/Ghosted/releases/tag/native-latest) yourself with Sideloadly or xtool (see [xtool_instructions.md](xtool_instructions.md)). You will still need a pairing file from a computer.

Requires iOS 17.4 or newer.

## Modes

Teleport, walk, fly and drive, with your real and simulated positions shown together, plus saved pins and favourite paths. Details in [docs/LOCATION-MODES.md](docs/LOCATION-MODES.md).

## Build from source

```bash
swift test                        # portable core library tests
Tools/IOSTypeCheck/check.sh 6     # type-check the iOS-only sources
```

For Xcode, see [XCODE.md](XCODE.md). To build with xtool, run `xtool dev`.

## More docs

- [ARCHITECTURE.md](ARCHITECTURE.md): how the code is split
- [AUDIT.md](AUDIT.md): what is and is not verified
- [COMPARISON.md](COMPARISON.md): how Ghosted compares to similar apps
- [Windows/README.md](Windows/README.md): the setup tool
- [SECURITY.md](SECURITY.md)

## License

Modified MIT License with extra liability disclaimers. See [LICENSE](LICENSE). By using this software you accept all risk and responsibility for how you use it.
