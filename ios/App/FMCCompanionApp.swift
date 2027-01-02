import SwiftData
import SwiftUI
import WireKit

/// The app: builds the models every screen reads and puts them in the environment.
@main
struct FMCCompanionApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var account = Account()
    @State private var watch = Watch.shared
    @State private var catalog = Catalog()
    @State private var router = Router()

    init() {
        Analytics.start()
        // the catalog's pictures: fmc.tools sends them with max-age 30 days, so one seen is read from disk after
        URLCache.shared = URLCache(memoryCapacity: 50 << 20, diskCapacity: 300 << 20)
        #if DEBUG
        FirmwareModel.shared.startDemo(Watch.shared)
        AppsDemo.start(Watch.shared)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(account)
                .environment(watch)
                .environment(catalog)
                .environment(router)
                .modelContainer(WatchCache.shared.container)
                .tint(.fmcAccent)
                .task { await account.restore() }
                #if DEBUG
                // `-check` reads the watch on launch
                .task { if CommandLine.arguments.contains("-check") { await watch.refresh() } }
                #endif
        }
    }
}
