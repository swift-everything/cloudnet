# Kumone on iOS and iPadOS

[简体中文](ios-zh.md) · [cloudnet for macOS](../README_EN.md)

The [iOS project](../ios) keeps the upstream name Kumone. The cloudnet DMG contains only the Mac app.

## Install and update

For iOS 16 and later, use the `Kumone-iOS-x.y.z.ipa` file from an [upstream release](https://github.com/missuo/kumone/releases). Sign the unsigned IPA with your own Apple ID using [AltStore](https://altstore.io), [SideStore](https://sidestore.io), [Sideloadly](https://sideloadly.io), or Xcode.

Open **Settings → About → Check for Updates**. If an update is available, install the new IPA with the same tool to keep the current sign-in and settings. AltStore and SideStore can track updates through [Kumone’s source](https://github.com/missuo/kumone/releases/latest/download/altstore.json). On devices using [TrollStore](https://github.com/opa334/TrollStore), the app can hand the downloaded IPA to TrollStore to install.

## CarPlay

The [CarPlay implementation](../Sources/Kumone/Core/CarPlay) is off by default. The default build omits the CarPlay scene and entitlement. To enable it for device builds, obtain the [CarPlay audio entitlement](https://developer.apple.com/contact/carplay/), enable CarPlay Audio for your [App ID](https://developer.apple.com/account/resources/identifiers/list), and regenerate the provisioning profile.

Run `make configure-carplay` at the project root. Clean the build folder with `⌘ ⇧ K` and rebuild. The script generates local copies of the plist and entitlements under `ios/Config/Generated/` and selects them through `ios/Config/CarPlay.local.xcconfig`. Use `make configure` to restore the default build.

For a simulated display, launch Simulator from Xcode and choose **I/O → External Displays → CarPlay**.

## TestFlight

The [TestFlight configuration](../ios/Config/TestFlight.xcconfig) sets `KumoneDistribution` to `testflight` and hides the in-app updater. Debug and Release retain the sideload update flow.

```bash
export KUMONE_TEAM_ID=XXXXXXXXXX
make testflight                          # archive and export locally
make testflight UPLOAD=1                 # upload to App Store Connect
make testflight UPLOAD=1 CARPLAY=1       # upload with approved CarPlay support
```

The local export is `.build/testflight/export/KumoneIOS.ipa`. You can also set `DEVELOPMENT_TEAM` in `ios/Config/TestFlight.local.xcconfig`. The [export script](../Scripts/testflight.sh) derives the version from the latest `v*` tag and build number from the commit count. Use `--version` and `--build` to override them.

For unattended provisioning and upload, set `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY_PATH`. Otherwise the script uses the account signed in to Xcode. Keep signing keys and local overrides out of Git.
