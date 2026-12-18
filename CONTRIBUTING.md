# Contributing to Native Update for iOS

Thanks for looking. This file says how changes get into the package and what a good pull request carries.

## How `main` is protected

- A ruleset guards `main`: no force-push and no deletion. The maintainer (aoneahsan) pushes to it directly; that is
  the only bypass, and it belongs to the repository admin role.
- Everyone else, collaborators included, changes `main` through a pull request.
- Releases are tags named after the SDK version (`1.4.0`). A tag is never moved.

## How to become a contributor

1. **Fork and open a pull request.** Anyone can, with no access needed. This is the usual way.
2. **Ask for collaborator access** with the "Contributor access request" issue template, or by email to
   aoneahsan@gmail.com. Access is given at the maintainer's discretion. Write access still goes through pull requests.

## Where the code comes from

This repository is the published copy of `sdk/ios` in Native Update's own repository, which also builds the Flutter
and React Native SDKs from the same Swift files. A pull request accepted here is applied there first, then comes back
here with the next tagged release, so the three SDKs never drift apart. Your commit keeps your name.

## Before you open a pull request

1. Build and test on the Simulator:

   ```bash
   xcodebuild test -scheme native-update-ios -destination 'platform=iOS Simulator,name=iPhone 17'
   ```

2. Build the sample: open `Example/NativeUpdateExample.xcodeproj` and run it once.
3. Keep the rules the code already follows:
   - iOS 16 and Swift 5.9; no new dependency beyond ZIPFoundation without an issue first.
   - Every downloaded bundle is checked (SHA-256 and RSA-SHA256) before use. Never add a path around that.
   - Error messages name the problem, never a file path or a key.
   - No `print`: log through `os.Logger` as the existing files do.
   - Files stay under 500 lines.
4. Add or change a test when you change behaviour in `Sources/NativeUpdateSDK/Internal` or `Floor`.

## Commit messages

Say what changed and why, in plain sentences. One change per commit.

```text
Refuse a bundle whose manifest lists a file twice

Two entries with one path let the second overwrite the first after the checksum passed.
```

## Reporting a bug

Open an issue with the iOS version, the device or Simulator, the SDK version, what you did, what you expected and
what happened. Logs from Console.app filtered by `native-update` help most.

**Security problems:** email aoneahsan@gmail.com, not an issue.

## Support

Paid support and thanks go through [aoneahsan.com/payment](https://aoneahsan.com/payment) only.

## Licence

By contributing you agree that your contribution is licensed under the [Native Update License](LICENSE).

## Conduct

Be respectful and stay on the code. Harassment gets a contributor blocked. Report it to aoneahsan@gmail.com.
