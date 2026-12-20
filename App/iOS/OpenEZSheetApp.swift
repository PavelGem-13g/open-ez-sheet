import SwiftUI

@main
struct OpenEZSheetApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(model)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        model.refresh()
                        model.importPendingFromSharedContainerIfNeeded()
                        model.syncPendingIfPossible()
                    }
                }
        }
    }
}
