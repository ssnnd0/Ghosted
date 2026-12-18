# Ghosted Updater

A small second iPhone app. One button: it looks up the newest Ghosted build on GitHub (the
`native-latest` release), downloads it, signs it with your free Apple ID and installs it on the same
phone. Ghosted's data, pairing and settings stay (it is an in-place update).

**Status: written, never run on a phone.** CI builds it (`.github/workflows/build-updater.yml`); the
IPA lands on the rolling `updater-latest` pre-release.

## How it works
- `Updater/ffi` (Rust): `isideload` signs and installs, `idevice` talks to the phone's installation
  service over TCP at 10.7.0.1. It is the Windows tool's sign-and-install path with a TCP provider.
- `Updater/App` (SwiftUI): GitHub lookup and download, pairing file import, Apple ID form, Apple
  verification code prompt.
- The tunnel is the same one Ghosted uses: this app runs the WireGuard responder
  (`WireGuardResponder`, `LoopbackTunnelEndpoint`, shared with Ghosted) and you import *its* config
  into the WireGuard app as a second tunnel. Only one of the two tunnels can be on at a time.

## Using it
1. Install the Updater IPA once with Sideloadly (or Ghosted Setup's signing).
2. Open it, choose the same `pairing.plist` Ghosted uses.
3. Share its WireGuard config into the WireGuard app, turn that tunnel on, return to the Updater.
4. Enter your Apple ID and password, tap **Install latest Ghosted**, type the Apple code if asked.

## Limits
- Same as Ghosted's own connection: Wi-Fi joined (or mobile data off), and iOS 27.3 may refuse the
  phone's lockdown service even through the tunnel (see docs on the loopback VPN).
- Free Apple IDs: apps last 7 days and at most 3 apps at once; Ghosted + Updater is 2.
- The Updater itself expires after 7 days too; reinstall it with Sideloadly (it can't update itself).
