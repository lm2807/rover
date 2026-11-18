import SwiftUI

/// Rover on iPhone: the same sources, store and sync as the Mac, in a phone layout.
@main
struct RoverPhoneApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            PhoneRootView()
                .environment(app)
                .environment(app.store)
                .environment(app.ui)
                .textScaleRoot(1)
                .tint(Theme.signal)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active: app.becameActive()
                    case .background: app.wentToBackground()
                    default: break
                    }
                }
        }
    }
}
