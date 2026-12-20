import SwiftUI

@main
struct OpenEZSheetWatchApp: App {
    @StateObject private var model = WatchAppModel()

    var body: some Scene {
        WindowGroup {
            WatchSubjectsView()
                .environmentObject(model)
                .preferredColorScheme(model.readingSettings.theme.colorScheme)
        }
    }
}
