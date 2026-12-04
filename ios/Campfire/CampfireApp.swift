import SwiftUI
import UIKit

@main
struct CampfireApp: App {
    @State private var model: AppModel = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let model = AppModel(
            store: ServerStore(defaults: .standard),
            credentials: KeychainCredentialStore(),
            authenticator: SystemWebAuthenticator(),
            http: URLSessionTransport(),
            sockets: URLSessionWebSocketTransport(),
            deviceName: UIDevice.current.name,
            userAgent: "Campfire iOS/\(version) (\(UIDevice.current.model))"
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
