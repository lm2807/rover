import SwiftUI

@main
struct RoverApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        Window("Rover", id: "main") {
            MainView()
                .environment(app)
                .environment(app.store)
                .environment(app.ui)
                .textScaleRoot(app.ui.textScale)
                .background(WindowAccessor(controller: app.window))
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    app.becameActive()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    app.store.flush()
                }
        }
        .defaultSize(WindowController.portraitSize)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unifiedCompact)
        .commands { RoverCommands(app: app) }

        Settings {
            SettingsView()
                .environment(app)
                .environment(app.store)
                .textScaleRoot(app.ui.textScale)
        }
    }
}
