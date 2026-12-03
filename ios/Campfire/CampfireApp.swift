import SwiftUI

@main
struct CampfireApp: App {
    @State private var model: AppModel = {
        let model = AppModel(
            store: ServerStore(defaults: .standard),
            clearer: SafariWebsiteDataClearer()
        )
        model.launch()
        return model
    }()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
