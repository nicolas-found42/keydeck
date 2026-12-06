import AppKit
import SwiftUI

@main
struct KeyDeckApp: App {
    private let store = AppStore()

    init() {
        if CommandLine.arguments.contains("--import-service-keys") {
            store.importServiceKeysFromEnvironment()
        }
        if CommandLine.arguments.contains("--import-muse-allowance-from-stdin") {
            store.importMuseAllowanceFromStdin()
        }
    }

    var body: some Scene {
        Window("KeyDeck", id: "manager") {
            ManagerWindowView(store: store)
                .frame(minWidth: 780, minHeight: 540)
                .task {
                    store.startBackgroundRefresh()
                }
        }
        .defaultSize(width: 920, height: 640)

        MenuBarExtra("KeyDeck", systemImage: menuBarIconName) {
            MenuBarPopoverView(store: store)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarIconName: String {
        if let go = store.manifest.providers.first(where: { $0.kind == .opencodeGo }),
           let active = go.activeAccount,
           let snap = store.snapshots[active.id],
           snap.isExhausted(thresholdPercent: go.autoSwapThresholdPercent) {
            return "exclamationmark.triangle.fill"
        }
        return "key.horizontal.fill"
    }
}
