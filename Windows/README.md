# Ghosted Setup (Windows, Mac and Linux)

One program that takes a Windows, Mac or Linux computer, a USB cable and a free Apple ID to a working Ghosted install.

## What it does
1. Finds your iPhone over USB.
2. Downloads the newest Ghosted IPA from this repo's GitHub Releases (the `native-latest` build, which has the on-device backend; falls back to the newest normal release).
3. Signs it with your Apple ID and installs it (built on [isideload](https://github.com/nab138/isideload), MIT).
4. Makes the pairing file and copies it into Ghosted's Documents folder as `pairing.plist` (house arrest). Ghosted imports it into the Keychain the next time it opens.

Run it again whenever you like. It remembers when it last installed and re-signs when the 7-day free-account signature is about to run out. `ghosted-setup.exe --pairing-only` redoes just step 4.

## Before you run it
- Install **iTunes** or the **Apple Devices** app from the Microsoft Store and open it once. That provides Apple Mobile Device Service, which the tool talks to.
- Plug the iPhone in, unlock it, tap **Trust**.
- iPhone: Settings > Privacy & Security > **Developer Mode** on.
- After the first install: Settings > General > VPN & Device Management > trust your Apple ID.

## Mac and Linux
The same code builds for all three. **Mac**: nothing to install, since macOS already runs the USB service; download `mac-setup-latest` (universal, ad-hoc signed, not notarized: try to open it, then go to System Settings > Privacy & Security and click Open Anyway). **Linux**: install and start `usbmuxd` (`sudo apt install usbmuxd`), download `linux-setup-latest`, and extract it (`tar xzf ghosted-setup-linux.tar.gz`) before running `ghosted-setup-linux`. The Mac and Linux builds are built by the "Build Mac and Linux setup apps" workflow and have not been run on real hardware.

## Download
Latest build: the `windows-setup-latest` release of this repo, or the `ghosted-setup-windows` artifact of the "Build Windows setup app" workflow.

## Build
`cd Windows/ghosted-setup && cargo build --release` on Windows (MSVC toolchain), macOS or Linux.

## Notes
- Your Apple password is typed into the console, sent to Apple only, and never saved. The signing certificate and session are kept in `%LOCALAPPDATA%\GhostedSetup`.
- The disk image (DDI) is not handled here; the iPhone app fetches it itself.
- Status: compiles and its unit test passes on Linux; the Windows build runs in CI. It has **not** been run against a real iPhone or Apple account.
