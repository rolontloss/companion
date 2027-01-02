import AppIntents
import WireKit

/// A watch app, for Shortcuts and Siri: its package name and the store's name for it.
struct WatchAppEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Watch App")
    static let defaultQuery = WatchAppQuery()

    /// The package name, as the watch and the store know it.
    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

/// The store's apps for the watch last read, and the ones on it. Read from the cache and the store, so Shortcuts can
/// offer them while the watch is away.
struct WatchAppQuery: EntityStringQuery {
    @MainActor private func apps() async -> [WatchAppEntity] {
        await StoreApps.shared.load()
        return WatchApp.store(Watch.shared.listedLoader, Permissions.shared).map { WatchAppEntity(id: $0.name, title: $0.title) }
    }

    func entities(for identifiers: [String]) async throws -> [WatchAppEntity] {
        await apps().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [WatchAppEntity] {
        await apps().filter { $0.title.localizedStandardContains(string) || $0.id.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [WatchAppEntity] { await apps() }
}

/// An app on the watch now, as last read: what Remove app offers.
struct InstalledAppEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Installed Watch App")
    static let defaultQuery = InstalledAppQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct InstalledAppQuery: EntityStringQuery {
    @MainActor private func apps() -> [InstalledAppEntity] {
        WatchApp.onWatch(Watch.shared.listedLoader).map { InstalledAppEntity(id: $0.name, title: $0.title) }
    }

    func entities(for identifiers: [String]) async throws -> [InstalledAppEntity] {
        await apps().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [InstalledAppEntity] {
        await apps().filter { $0.title.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [InstalledAppEntity] { await apps() }
}
