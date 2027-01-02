import Foundation
import WireKit
import Testing
@testable import FMC_Companion

/// Same case as android StoreAppsTest.kt.
struct StoreAppsTests {
    @Test func aFigosAppDoesNotTakeAnothersName() {
        let watch = StoreApps.Listing(id: "a", slug: "calendar", name: "Calendar", icon: nil, package: nil)
        let figos = StoreApps.Listing(id: "b", slug: "agenda", name: "Calendar", icon: nil, package: nil, device: "figos")
        for all in [[watch, figos], [figos, watch]] {
            let m = StoreApps.index(all)
            #expect(m["calendar"]?.id == "a")
            #expect(m["agenda"]?.id == "b")
        }
    }
}

@MainActor @Test func bundledPageLifetime() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("first", forKey: "watch")
    let h = PackageHeader(kind: 0, name: "timer", version: 1, crc: 10)
    let store = StoreApps(defaults: defaults, saved: nil)
    store.savePage("page", for: h.name, header: h)
    #expect(store.storePageNames([h.name]).isEmpty)
    let reopened = StoreApps(defaults: defaults, saved: nil)
    #expect(reopened.page(h.name) == "page")
    reopened.selectWatch("second")
    #expect(reopened.page(h.name) == nil)
    reopened.savePage("other", for: h.name, header: h)
    reopened.savePage("updated", for: h.name, header: h, watchID: "first")
    #expect(reopened.page(h.name) == "other")
    reopened.selectWatch("first")
    reopened.savePage(nil, for: h.name, watchID: "second")
    reopened.reconcilePages([h])
    #expect(reopened.page(h.name) == "updated")
    reopened.selectWatch("second")
    #expect(reopened.page(h.name) == nil)
    reopened.selectWatch("first")
    reopened.savePage(nil, for: h.name)
    #expect(reopened.storePageNames([h.name]) == [h.name])
    for installed in [[PackageHeader(kind: 0, name: h.name, version: 1, crc: 11)], []] {
        reopened.savePage("page", for: h.name, header: h)
        reopened.reconcilePages(installed)
        #expect(StoreApps(defaults: defaults, saved: nil).page(h.name) == nil)
    }
}

@MainActor @Test func pickedFileSizeLimit() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let limit = 1 << 20
    try Data(repeating: 0, count: limit).write(to: file)
    #expect(AppUpdates.shared.readFile(file)?.count == limit)
    try Data(repeating: 0, count: limit + 1).write(to: file)
    #expect(AppUpdates.shared.readFile(file) == nil)
}

struct AppRemovalTests {
    let watch = UUID()
    let stub = Stub(version: 14, abiMinor: 4)
    let app = PackageHeader(kind: 0, name: "clock", version: 1, crc: 42)

    @Test func nativeRemovalRequiresTheSameWatchAndBuildInTheSameSlot() throws {
        var state = LoaderState(stub: stub, loader: nil, apps: [1: app])
        let row = try #require(WatchApp.onWatch(state).first)
        let target = AppRemoval(app: row, watchID: watch)
        #expect(target.matches(watch, state))
        #expect(!target.matches(UUID(), state))
        #expect(!target.matches(nil, state))
        #expect(!AppRemoval(app: row, watchID: nil).matches(nil, state))
        #expect(!target.matches(watch, nil))
        state.apps[1]?.crc = 43
        #expect(!target.matches(watch, state))
        state.apps = [0: app, 1: PackageHeader(kind: 0, name: "other", version: 1)]
        #expect(!target.matches(watch, state))
        state.apps[1] = nil
        #expect(!target.matches(watch, state))
        state.apps[1] = app
        state.figos = true
        #expect(!target.matches(watch, state))
    }

    @MainActor @Test func figosRefreshNeverTreatsTheListIndexAsANativeSlot() throws {
        let clock = FigosApp(id: "clock", name: "Clock", bytes: 50, version: 1)
        var state = LoaderState(stub: stub, loader: nil, apps: [:], figos: true, figosApps: [clock])
        let model = Watch.isolated()
        model.didRead(state, from: watch)
        model.phase = .checking
        #expect(model.loader == nil)
        let row = try #require(WatchApp.onWatch(model.listedLoader).first)
        let target = AppRemoval(app: row, watchID: model.listedWatchID)
        state.figosApps = nil
        #expect(!target.matches(watch, state))
        state.figosApps = [FigosApp(id: "other", name: "Other", bytes: 50, version: 1)]
        #expect(!target.matches(watch, state))
        state.figosApps?.append(clock)
        #expect(target.matches(watch, state))
        #expect(!target.matches(UUID(), state))
        state.figosApps?[1].version = 2
        #expect(!target.matches(watch, state))
        #expect(!target.matches(watch, LoaderState(stub: stub, loader: nil, apps: [0: app])))
    }
}
