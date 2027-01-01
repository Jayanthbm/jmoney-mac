import SwiftUI

@main
struct JmoneyApp: App {
    /// UI shell state (navigation, sheets, search requests, status bar).
    @State private var appState = AppState()
    /// Local SQLite store (WAL) + migrations. Cheap to construct; the pool
    /// opens and migrates on first `prepare()`.
    @State private var database = DatabaseService()
    /// Appearance override (the RN app's `app_theme`). Shared with the Settings
    /// scene so ⌘, and the sidebar agree.
    @State private var appearance = AppearanceStore()
    @State private var privacy = PrivacyStore()

    /// Auth + sync, resolved once from build configuration.
    ///
    /// Resolving here rather than per-view means an unconfigured build is decided
    /// at launch: the services become honest stubs and the auth gate says why.
    private let cloud: CloudServices
    @State private var sessionStore: SessionStore

    init() {
        let cloud = CloudFactory.make()
        self.cloud = cloud
        _sessionStore = State(
            initialValue: SessionStore(
                auth: cloud.auth,
                configurationMessage: cloud.unavailable?.message
            )
        )
    }

    var body: some Scene {
        WindowGroup("Jmoney") {
            RootView()
                .environment(appState)
                .environment(sessionStore)
                .environment(database)
                .environment(appearance)
                .environment(privacy)
                .environment(cloud.sync)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands {
            AppCommands(appState: appState)
        }

        Settings {
            SettingsSceneView()
                .environment(appState)
                .environment(sessionStore)
                .environment(database)
                .environment(appearance)
                .environment(privacy)
                .environment(cloud.sync)
        }

        MenuBarExtra("Jmoney", systemImage: "indianrupeesign.circle") {
            MenuBarQuickView()
                .environment(appState)
                .environment(privacy)
        }
    }
}

/// Compact macOS menu bar quick actions — lets you jump to New Transaction,
/// Quick Transaction template, Sync, or Privacy Mode without hunting for the window.
private struct MenuBarQuickView: View {
    @Environment(AppState.self) private var appState
    @Environment(PrivacyStore.self) private var privacy
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Transaction") {
            NSApp.activate(ignoringOtherApps: true)
            appState.beginNewTransaction()
        }
        .keyboardShortcut("n", modifiers: [.option, .command])

        Button("Quick Transaction…") {
            NSApp.activate(ignoringOtherApps: true)
            appState.showQuickTransactionPicker = true
        }

        Divider()

        Button("Sync Now") {
            appState.requestSync()
        }
        .disabled(appState.isSyncing)

        Button(privacy.isEnabled ? "Show Amounts" : "Hide Amounts (Privacy)") {
            privacy.toggle()
        }

        Divider()

        Button("Open Jmoney") {
            NSApp.activate(ignoringOtherApps: true)
        }

        Button("Quit Jmoney") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
