import SwiftUI

@main
struct SawingLogsApp: App {
    @State private var model: AppModel

    init() {
        Night.removeTemporaryCopies()
        #if DEBUG
        SampleNight.prepare()
        #endif
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            Group {
                if let screen = SampleNight.screen { SampleView(model: model, screen: screen) } else { ContentView(model: model) }
            }
            .modifier(BugReportsRoot(model: model))
            #else
            ContentView(model: model)
            #endif
        }
    }
}
