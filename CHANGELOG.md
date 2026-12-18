# Changelog

## 1.4.0 - 2026-12-18

First release from this repository.

- Signed asset updates for native iOS apps: SHA-256 and RSA-SHA256 checked before use and again on every cold start.
- Download for the next start or for use now; `NUDELTA/1` delta patches with a full-download fallback.
- Rollback after two cold starts without `notifyAppReady()`; a new App Store build retires older bundles; pruning
  keeps the active bundle, its rollback target and one staged download.
- The update floor: the lowest version you allow on iOS, read on cold start and resume, with notice and block modes.
- Privacy manifest (`UserDefaults`, `CA92.1`). iOS 16, Swift 5.9, ZIPFoundation 0.9.
- Tested on the iOS 26 Simulator against the live service; 64 unit tests.
