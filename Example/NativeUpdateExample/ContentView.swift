import NativeUpdateSDK
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: UpdateModel

    var body: some View {
        ZStack {
            NavigationStack {
                List {
                    Section("Active bundle") {
                        LabeledContent("Version", value: model.version)
                        Text(model.message).font(.body.monospaced())
                    }
                    if let floor = model.floor, floor.verdict == .notice, !floor.noticeDismissed {
                        Section {
                            Text(noticeText(floor))
                            Button("Update now") { Task { await model.updateNow() } }
                            Button("Later", role: .cancel) { model.dismissNotice() }
                        } header: { Text("Update required soon") }
                    }
                    Section("Over-the-air") {
                        Text(model.state)
                        Button("Check again") { Task { await model.check() } }
                            .disabled(!model.configured)
                        if model.pending != nil {
                            Button("Download for the next start") { Task { await model.download(now: false) } }
                            Button("Download and use now") { Task { await model.download(now: true) } }
                        }
                    }
                    if let floor = model.floor {
                        Section("Update floor") {
                            LabeledContent("Verdict", value: floor.verdict.rawValue)
                            LabeledContent("Reason", value: floor.reason.rawValue)
                            LabeledContent("Minimum", value: floor.minVersion ?? "none")
                        }
                    }
                }
                .navigationTitle("Native Update")
            }
            if let floor = model.floor, floor.verdict == .block {
                BlockView(minimum: floor.minVersion) { Task { await model.updateNow() } }
            }
        }
    }

    private func noticeText(_ floor: UpdateFloorStatus) -> String {
        let minimum = floor.minVersion.map { "Version \($0)" } ?? "A newer version"
        if let starts = floor.startsLeft { return "\(minimum) is required. This app opens \(starts) more times before it stops." }
        if let days = floor.daysLeft { return "\(minimum) is required. This app works for \(days) more days." }
        return "\(minimum) is required."
    }
}

/// Covers the whole app while the installed version is below the floor in block mode. It can't be dismissed.
private struct BlockView: View {
    let minimum: String?
    let update: () -> Void

    private var target: String { minimum.map { "version \($0)" } ?? "the latest version" }

    var body: some View {
        VStack(spacing: 16) {
            Text("Please update").font(.title.bold())
            Text("This version no longer works. Install \(target) from the App Store to keep using the app.")
                .multilineTextAlignment(.center)
            Button("Open the App Store", action: update).buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
