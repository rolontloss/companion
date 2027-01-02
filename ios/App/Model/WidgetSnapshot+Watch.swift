import Foundation
import WidgetKit

extension WidgetSnapshot {
    /// The watch as the Watch tab shows it now.
    @MainActor init(_ watch: Watch) {
        let state = watch.listedLoader
        let face: String? = if watch.runsFigos {
            state?.figosFaces?.first(where: \.active)?.name
        } else {
            watch.faces.active.map { id in DialSlot(id: id, index: watch.faces.faces.firstIndex(of: id) ?? 0).label }
        }
        let problems = watch.problems
        self.init(connected: watch.isConnected, watchName: watch.name, lastRead: watch.lastRead, faceName: face,
                  appsUsed: state.map { $0.figos ? ($0.figosApps?.count ?? 0) : $0.apps.count },
                  appSlots: state.flatMap { $0.figos ? nil : $0.slots }, problem: problems.first?.title,
                  problemCount: problems.count, stub: state?.stub.version)
    }

    /// Writes the watch's snapshot and redraws the widgets when it changed.
    @MainActor static func save(from watch: Watch) {
        let snapshot = WidgetSnapshot(watch)
        guard snapshot != load(), snapshot.write() else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
