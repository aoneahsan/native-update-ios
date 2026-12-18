import Foundation

/// The update floor: a minimum version per app and platform, set in Native Update (docs/protocol/CLIENT-PROTOCOL.md
/// §6). Below it, the app first updates itself (a signed bundle staged for the next start; iOS has no in-app store
/// update). The first run waits up to the floor's first-run wait; each later cold start shows a notice with the starts
/// left. At the last grace start the device sends one stuck report with its update log, and in block mode the app shows
/// a full-screen block whose one action is Update Now. A device that reaches the floor sends one recovered ping.
///
/// No timers and no polling. Call ``check(_:options:)`` with ``FloorTrigger/coldStart`` once the first screen is drawn
/// and with ``FloorTrigger/resume`` each time the app returns to the foreground. The floor uses the server and key given
/// to ``NativeUpdate/initialize(_:clientSdk:sdkVersion:)``. The SDK draws nothing and has no words: the app draws the
/// notice and the block from the status.
public enum UpdateFloor {
    static let client = FloorClient(host: { NativeUpdate.floorHost() })

    /// Read the floor and decide. Self-update, the stuck report and the recovered ping run after the status returns. A
    /// failed read never blocks by itself: the stored episode stands in, and without one the verdict is `allow`.
    public static func check(_ trigger: FloorTrigger, options: UpdateFloorOptions = UpdateFloorOptions()) async
        -> UpdateFloorStatus {
        await client.check(trigger, options: options)
    }

    /// The latest status, without a request. While the verdict is `wait`, read it again at
    /// ``UpdateFloorStatus/waitUntil`` (or on the next resume) for the notice.
    public static func status() async -> UpdateFloorStatus { await client.status() }

    /// Hide the notice until the next start. The block cannot be dismissed.
    @discardableResult
    public static func dismissNotice() -> UpdateFloorStatus { client.dismissNotice() }

    /// Update Now: the App Store page the floor links to, any other link it holds, or this app's own page.
    public static func updateNow() async -> UpdateFloorActionResult { await client.updateNow() }

    /// Forget the stored episode and any unsent ping; the install id stays. For testing a floor end to end.
    public static func reset() async { await client.reset() }

    /// The app relaunches itself to load a new bundle (React Native's `restart()`): that start is not counted.
    static func markSelfReload() async { await client.markSelfReload() }
}
