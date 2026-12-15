# App name and icon

## What can change, and where
| | Inside the app | Home Screen label |
|---|---|---|
| Name | **Settings → Appearance → App name.** Saved on the phone, used in Settings, onboarding, the End-drive card and error cards. Empty restores the default. | **Fixed at install** by `CFBundleDisplayName` in `Ghosted/Info.plist`. iOS has no API to change it afterwards. |
| Icon | **Settings → Appearance → App icon**, which uses `setAlternateIconName`. iOS shows its own notice. | Changes immediately. |

So the in-app name and the Home Screen label can differ. To change the label, set it before the
IPA is signed: edit `CFBundleDisplayName` in `Info.plist` and rebuild, or, with a signing tool that
exposes an app-name field, set it there and reinstall. Reinstalling with the same bundle id keeps
saved places and settings.

## Icons
The alternate icons in `Ghosted/AlternateIcons` are the artwork the app's owner chose: Atlas,
Grid, Route, Prism, Roads, Folded and Sky. Real Google Maps, Apple Maps or Waze logos are not
bundled; they are those companies' trademarks.
Icons added by a build other than the Xcode project aren't included (xtool builds don't bundle them).
