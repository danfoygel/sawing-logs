import SwiftUI

@main
struct SawingLogsApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                #if DEBUG
                .modifier(BugReportsRoot(model: model))
                #endif
        }
    }
}
