# Native Update for iOS

`NativeUpdateSDK` delivers signed over-the-air **asset** updates and enforces the update floor in native Swift apps.
It uses the same Native Update account and licence as the Capacitor plugin.

An asset bundle is a ZIP of files your app reads, such as images, JSON config and copy. It never contains code. App
Store Review Guideline 2.5.2 doesn't allow a native app to download code, so the server never offers an iOS app a code
bundle.

| | |
|---|---|
| Version | `1.4.0` (reported as `X-Sdk-Version`), tag `1.4.0` of `aoneahsan/native-update-ios` |
| iOS | 16.0, Swift 5.9 |
| Dependencies | [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) 0.9. CryptoKit, Security and URLSession come with the system. |
| Protocol | [`docs/protocol/CLIENT-PROTOCOL.md`](../../docs/protocol/CLIENT-PROTOCOL.md) |

## Install

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/aoneahsan/native-update-ios` and pick the
`NativeUpdateSDK` library. In a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/aoneahsan/native-update-ios", from: "1.4.0"),
],
targets: [
    .target(name: "App", dependencies: [.product(name: "NativeUpdateSDK", package: "native-update-ios")]),
]
```

## Use

```swift
import NativeUpdateSDK

@main
struct MyApp: App {
    init() {
        let config = try! NativeUpdateConfig.Builder(
            serverUrl: "https://nativeupdatebe.aoneahsan.com/api",
            apiKey: Secrets.nativeUpdateKey,         // the app's nu_app_ key
            publicKey: Secrets.nativeUpdatePublicKey // verifies every bundle
        ).build()
        try? NativeUpdate.initialize(config)
        NativeUpdate.notifyAppReady() // call once the app has started cleanly
    }
    var body: some Scene { WindowGroup { ContentView() } }
}

// Later, off the first screen:
Task {
    if case .available(let info) = try await NativeUpdate.checkForUpdate() {
        try await NativeUpdate.download(info) // staged; it becomes active on the next cold start
    }
}

// Read a file from the active bundle, or fall back to the copy built into the app:
let flags = NativeUpdate.file("config/flags.json") ?? Bundle.main.url(forResource: "flags", withExtension: "json")
```

`initialize` can be called again with the same configuration. A different configuration throws until `reset()` is
called. `download(info, activation: .now)` switches to the new bundle immediately, so only use it when nothing has
read the old files yet.

## What it guarantees

- **Integrity:** a bundle is used only after its SHA-256 matches and its RSA-SHA256 signature verifies with your
  public key. Both are checked again on every cold start. Signatures can be switched off only in a debuggable build
  (the Simulator, or a development-signed app).
- **Safety:** unpacking refuses links, absolute paths, any entry that escapes its folder (Zip-Slip), and anything
  over the size limits.
- **Delta updates:** when the server offers a `NUDELTA/1` patch from the running bundle, the SDK rebuilds the target
  from it and checks it against the signed checksum. Any mismatch falls back to the full bundle.
- **Rollback:** a new bundle that hasn't reached `notifyAppReady()` within two cold starts is rolled back, and that
  device is never offered it again.
- **New binary:** an App Store or TestFlight update retires bundles made for the older binary
  (`CFBundleVersion:CFBundleShortVersionString`).
- **Disk:** bundles live in Application Support and are excluded from backup. After a healthy start, only the active
  bundle, its rollback target and a staged download are kept.

## Update floor

Set a minimum version for the app in Native Update. A device running anything older first stages a signed bundle,
then shows its user a notice. In block mode it stops at a full-screen block. The app reads the floor once the first
screen of a cold start is drawn, and again on every resume. Nothing runs on a timer.

```swift
.task { await readFloor(.coldStart) }
.onChange(of: scenePhase) { _, phase in if phase == .active { Task { await readFloor(.resume) } } }

func readFloor(_ trigger: FloorTrigger) async {
    let floor = await UpdateFloor.check(trigger)
    switch floor.verdict {
    case .notice where !floor.noticeDismissed: showUpdateNotice(startsLeft: floor.startsLeft)
    case .block: showUpdateBlock() // its one button calls `await UpdateFloor.updateNow()`
    default: break
    }
}
```

The SDK draws nothing and has no words of its own, so the notice and the block are yours to draw. `updateNow()` opens
the floor's store link, or this app's App Store page found by its bundle id. A device that reaches the floor sends
one recovered ping. At its last grace start it sends one stuck report holding its update log, with the device model
and OS version and nothing personal.

## Sample app

`Example/NativeUpdateExample.xcodeproj` is a SwiftUI app on this package. It shows the active bundle's version and
`message.txt`, checks for an update, downloads it for the next start or for use now, and draws the floor's notice and
block. It reads its settings from the launch environment, so no key is ever written into the project:

| Variable | Value |
|---|---|
| `NU_API_KEY` | the app's `nu_app_` key |
| `NU_PUBLIC_KEY` | its public key (PEM) |
| `NU_CHANNEL` | optional, default `production` |
| `NU_SERVER_URL` | optional, default the hosted service |
| `NU_AUTO_DOWNLOAD` | optional, `next-start` or `now`: downloads without a tap, for scripted runs |

In Xcode, set them under **Product → Scheme → Edit Scheme → Run → Arguments**. On the Simulator they can come
from the shell as `SIMCTL_CHILD_NU_API_KEY=… xcrun simctl launch <device> com.aoneahsan.nativeupdate.example.native`.
Publish an asset bundle for it with `npx native-update deploy <folder> --payload-type assets`.

## Build and test

```bash
xcodebuild test -scheme native-update-ios -destination 'platform=iOS Simulator,name=iPhone 17'
```

The sample app builds against this checkout: open `Example/NativeUpdateExample.xcodeproj`.

## Where releases come from

This package is the Swift SDK of [Native Update](https://nativeupdate.aoneahsan.com), which also ships the Capacitor
plugin and the Flutter and React Native SDKs on the same core. Each release is copied here from the product's own
repository and tagged with the SDK version (`1.4.0`). A pull request accepted here is applied there and comes back
with the next release.

## Support

- Bugs and questions: [open an issue](https://github.com/aoneahsan/native-update-ios/issues).
- Docs: [nativeupdate-docs.aoneahsan.com/frameworks/native-ios](https://nativeupdate-docs.aoneahsan.com/frameworks/native-ios).
- Security problems: email aoneahsan@gmail.com instead of opening an issue.
- To support the work: [aoneahsan.com/payment](https://aoneahsan.com/payment).

## Contributing

`main` is protected: only the maintainer pushes to it, and it can't be force-pushed or deleted. Everyone else
contributes through pull requests from a fork. Read [CONTRIBUTING.md](CONTRIBUTING.md) first.

## Licence

[Native Update License](LICENSE). Free to use in apps that receive updates from the Native Update service or from a
server you run that follows the documented update contract.
