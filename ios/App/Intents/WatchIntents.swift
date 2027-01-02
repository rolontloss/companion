import AppIntents
import WireKit

/// Why an intent stopped, in the words the user hears.
struct WatchIntentError: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource
}

/// Installs a watch app from the store, or updates it when an older version is on the watch.
struct InstallAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Install App on Watch"
    static let description = IntentDescription("Installs a watch app from the store, or updates it.")
    // the Bluetooth link and the install's progress live in the app
    static let openAppWhenRun = true

    @Parameter(title: "App") var app: WatchAppEntity

    static var parameterSummary: some ParameterSummary { Summary("Install \(\.$app) on the watch") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let watch = Watch.shared
        await StoreApps.shared.load()
        AppUpdates.shared.error = nil
        await AppUpdates.shared.update(app.id, watch)
        if let error = AppUpdates.shared.error {
            AppUpdates.shared.error = nil
            throw WatchIntentError(localizedStringResource: "\(error.title). \(error.message)")
        }
        return .result(dialog: "\(app.title) is on the watch.")
    }
}

/// Takes an app off the watch, after a confirmation.
struct RemoveAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove App from Watch"
    static let description = IntentDescription("Takes an app off the watch. Its data on the phone goes with it.")
    static let openAppWhenRun = true

    @Parameter(title: "App") var app: InstalledAppEntity

    static var parameterSummary: some ParameterSummary { Summary("Remove \(\.$app) from the watch") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let watch = Watch.shared
        guard let installed = WatchApp.onWatch(watch.listedLoader).first(where: { $0.name == app.id }) else {
            throw WatchIntentError(localizedStringResource: "\(app.title) isn't on the watch.")
        }
        try await requestConfirmation(result: .result(dialog: "Remove \(app.title) from the watch?"),
                                      confirmationActionName: .custom(acceptLabel: "Remove", acceptAlternatives: [],
                                                                      denyLabel: "Cancel", denyAlternatives: [], destructive: true))
        AppUpdates.shared.error = nil
        await AppUpdates.shared.remove(AppRemoval(app: installed, watchID: watch.listedWatchID), watch)
        if let error = AppUpdates.shared.error {
            AppUpdates.shared.error = nil
            throw WatchIntentError(localizedStringResource: "\(error.title). \(error.message)")
        }
        return .result(dialog: "\(app.title) is off the watch.")
    }
}

/// Shows a face that is on the watch.
struct ShowFaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Watch Face"
    static let description = IntentDescription("Shows one of the faces on the watch.")
    static let openAppWhenRun = true

    @Parameter(title: "Face") var face: WatchFaceEntity

    static var parameterSummary: some ParameterSummary { Summary("Show \(\.$face) on the watch") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let watch = Watch.shared
        if face.id.hasPrefix("figos:") {
            let id = String(face.id.dropFirst(6))
            if watch.loader == nil { await watch.refresh() }
            guard let figos = watch.loader?.figosFaces?.first(where: { $0.id == id }) else {
                throw WatchIntentError(localizedStringResource: "\(face.title) isn't on the watch.")
            }
            try await watch.show(figos)
        } else if let id = UInt32(face.id.dropFirst(5)) {
            try await watch.showFace(id)
        }
        return .result(dialog: "\(face.title) is on the watch.")
    }
}

/// Reads the watch and says how it is.
struct CheckWatchIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Watch"
    static let description = IntentDescription("Reads the watch and says whether anything needs fixing.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let watch = Watch.shared
        await watch.refresh()
        if case .failed(let message) = watch.phase {
            throw WatchIntentError(localizedStringResource: "Couldn't connect to the watch. \(message)")
        }
        let problems = watch.problems
        guard let first = problems.first else { return .result(dialog: "The watch is connected and up to date.") }
        return .result(dialog: problems.count == 1 ? "\(first.title)." : "\(first.title), and \(problems.count - 1) more.")
    }
}

/// What Siri and Spotlight offer without setup. Every phrase names the app.
struct FMCShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CheckWatchIntent(), phrases: [
            "Check my watch with \(.applicationName)",
            "Is my watch up to date in \(.applicationName)",
        ], shortTitle: "Check Watch", systemImageName: "applewatch")
        AppShortcut(intent: ShowFaceIntent(), phrases: [
            "Show \(\.$face) with \(.applicationName)",
            "Switch my watch face with \(.applicationName)",
        ], shortTitle: "Show Face", systemImageName: "circle.grid.2x2")
        AppShortcut(intent: InstallAppIntent(), phrases: [
            "Install \(\.$app) with \(.applicationName)",
            "Install a watch app with \(.applicationName)",
        ], shortTitle: "Install App", systemImageName: "arrow.down.app")
        AppShortcut(intent: RemoveAppIntent(), phrases: [
            "Remove \(\.$app) with \(.applicationName)",
        ], shortTitle: "Remove App", systemImageName: "trash")
    }
}
