import SwiftUI

@main
struct WaypointApp: App {
    @StateObject private var spoofer = Spoofer()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView().environmentObject(spoofer)
        }
        .onChange(of: phase) { _, new in
            if new == .active {
                Storage.importDroppedFile()
                spoofer.wake()
            }
        }
    }
}
