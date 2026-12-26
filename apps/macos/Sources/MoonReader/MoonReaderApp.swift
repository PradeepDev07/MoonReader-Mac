import SwiftUI

@main
struct MoonReaderApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(
                    minWidth: MoonReaderMetrics.mainWindowMinWidth,
                    minHeight: MoonReaderMetrics.mainWindowMinHeight
                )
        }
        .commands {
            SidebarCommands()
        }
    }
}
