import Foundation
import WireKit

/// Something on the watch that needs the user, with the one action that fixes it.
struct Problem: Identifiable, Equatable {
    /// The action behind a problem's button.
    enum Fix: Equatable {
        /// Read the watch again.
        case connect
        /// Open the Firmware page, where the update is.
        case updateFirmware
        /// Update these watch apps from the store.
        case updateApps([String])
        /// Open this watch app's page, where its permission question waits.
        case openApp(String)
        /// Open the Apps tab to remove an app.
        case manageApps
    }

    let id: String
    /// What is wrong, in a few words.
    let title: String
    /// What it means, and what the fix does.
    let detail: String
    /// The button's words.
    let action: String
    /// SF Symbol of the row.
    let symbol: String
    let fix: Fix
}

extension Watch {
    /// What needs fixing on the watch now, most urgent first; each has one fix the Watch tab runs with a tap.
    var problems: [Problem] {
        var out: [Problem] = []
        if case .failed(let message) = phase {
            out.append(Problem(id: "connect", title: String(localized: "Couldn't connect"),
                               detail: String(localized: "\(message) Keep the watch connected in Nothing X and close to the phone."),
                               action: String(localized: "Try Again"), symbol: "antenna.radiowaves.left.and.right.slash", fix: .connect))
        }
        guard isConnected else { return out }
        let state = loader
        switch build.match(state) {
        case .watchOlder:
            out.append(Problem(id: "kit", title: String(localized: "Firmware older than this app"),
                               detail: String(localized: "This FMC Nightly was built for the nightly kit of \(build.kit?.date ?? ""). The watch runs stub \(state?.stub.version ?? 0); update it to stub \(build.kit?.stub ?? 0)."),
                               action: String(localized: "Update"), symbol: "arrow.triangle.2.circlepath", fix: .updateFirmware))
        case .otherBuild:
            out.append(Problem(id: "kit", title: String(localized: "Firmware from another build"),
                               detail: String(localized: "The watch runs SDK build \(state?.capabilities.build.map { String($0.prefix(7)) } ?? ""), and this FMC Nightly was built for \(BuildInfo.short(build.kit?.sdkCommit) ?? ""). Install this night's firmware to match."),
                               action: String(localized: "Update"), symbol: "arrow.triangle.2.circlepath", fix: .updateFirmware))
        case .same, .watchNewer, .unknown:
            break
        }
        if FirmwareModel.shared.updates(state) > 0, !out.contains(where: { $0.fix == .updateFirmware }) {
            out.append(Problem(id: "firmware", title: String(localized: "Firmware update"),
                               detail: FirmwareModel.shared.firmwareUpdate(state)
                                   ? String(localized: "A newer firmware is ready for the watch.")
                                   : String(localized: "A newer App Loader is ready for the watch."),
                               action: String(localized: "Update"), symbol: "cpu", fix: .updateFirmware))
        }
        let updates = WatchApp.onWatch(state).filter { $0.update != nil }.map(\.name)
        if !updates.isEmpty {
            out.append(Problem(id: "apps", title: updates.count == 1 ? String(localized: "1 app update") : String(localized: "\(updates.count) app updates"),
                               detail: String(localized: "Newer versions are in the store."),
                               action: updates.count == 1 ? String(localized: "Update") : String(localized: "Update All"),
                               symbol: "arrow.down.circle", fix: .updateApps(updates)))
        }
        for ask in Permissions.shared.asks(self).prefix(3) {
            let title = StoreApps.shared.listing(ask.package)?.name ?? ask.package
            out.append(Problem(id: "ask-\(ask.package)-\(ask.cap)", title: String(localized: "\(title) is waiting"),
                               detail: String(localized: "It asked for something on the phone. Answer it on the app's page."),
                               action: String(localized: "Open"), symbol: "hand.raised", fix: .openApp(ask.package)))
        }
        if let state, !state.figos, state.apps.count >= state.slots {
            out.append(Problem(id: "full", title: String(localized: "The watch is full"),
                               detail: String(localized: "All \(state.slots) app slots are in use. Remove an app to install another."),
                               action: String(localized: "Manage"), symbol: "square.stack.3d.up.slash", fix: .manageApps))
        }
        return out
    }
}
