import NativeUpdateSDK
import SwiftUI

/// Native Update in a plain SwiftUI app: signed asset bundles and the update floor, no web view.
@main
struct ExampleApp: App {
    @StateObject private var model = UpdateModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .task { await model.start() }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { Task { await model.resumed() } }
                }
        }
    }
}
