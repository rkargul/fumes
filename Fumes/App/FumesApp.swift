import SwiftUI

@main
struct FumesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The app deliberately has no scene of its own. Everything lives in the
        // status item and its popover, which AppDelegate owns. Declaring a
        // window here would open one on launch, which this app must never do.
        Settings {
            EmptyView()
        }
    }
}
