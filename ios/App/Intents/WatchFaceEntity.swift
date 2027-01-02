import AppIntents
import WireKit

/// A face on the watch, as last read: a stock face by its dial id, or a figOS face by the words that show it.
struct WatchFaceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Watch Face")
    static let defaultQuery = WatchFaceQuery()

    /// "dial:<id>" for a stock face, "figos:<id>" for a figOS one.
    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct WatchFaceQuery: EntityStringQuery {
    @MainActor private func faces() -> [WatchFaceEntity] {
        let watch = Watch.shared
        if watch.runsFigos {
            return (watch.listedLoader?.figosFaces ?? []).map { WatchFaceEntity(id: "figos:\($0.id)", title: $0.name) }
        }
        return watch.faces.faces.enumerated().map { i, id in
            WatchFaceEntity(id: "dial:\(id)", title: DialSlot(id: id, index: i).label)
        }
    }

    func entities(for identifiers: [String]) async throws -> [WatchFaceEntity] {
        await faces().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [WatchFaceEntity] {
        await faces().filter { $0.title.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [WatchFaceEntity] { await faces() }
}
