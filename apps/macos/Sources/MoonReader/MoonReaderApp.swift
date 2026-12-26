import SwiftUI

@main
struct MoonReaderApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .commands {
            SidebarCommands()
        }
    }
}
