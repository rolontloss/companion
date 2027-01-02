import Observation
import SwiftUI

/// Where the app is: the selected tab and each tab's navigation path. A problem's fix, a notification or a link moves
/// it; the tabs bind their stacks to it.
@MainActor @Observable final class Router {
    /// The four tabs, by what you do there.
    enum Tab: Hashable { case watch, apps, faces, settings }

    /// Pages the Watch tab pushes.
    enum WatchRoute: Hashable { case widgets, pages }
    /// Pages the Settings tab pushes.
    enum SettingsRoute: Hashable { case firmware, ringtone, notificationIcons, rescue, developer, wakeProbe, signIn }

    var tab: Tab
    var watchPath: [WatchRoute] = []
    /// App names and the Apps tab's other string routes ("store:<name>", "settings:<name>", "directions").
    var appsPath: [String] = []
    /// fmc.tools face ids, or figOS face app names on a watch that runs figOS.
    var facesPath: [String] = []
    var settingsPath: [SettingsRoute] = []

    init() {
        // DEBUG screenshots: `-watch`, `-widgets <device>`, `-pages` open the Watch tab; `-firmware <state>` and
        // `-signin` Settings; `-apps`, `-installed`, `-app <name>` Apps; `-directions` Vela Nav's Directions
        let a = CommandLine.arguments
        if a.contains("-widgets") { tab = .watch; watchPath = [.widgets] }
        else if a.contains("-pages") { tab = .watch; watchPath = [.pages] }
        else if a.contains("-firmware") { tab = .settings; settingsPath = [.firmware] }
        else if a.contains("-signin") { tab = .settings; settingsPath = [.signIn] }
        else if a.contains("-settings") { tab = .settings }
        else if let i = a.firstIndex(of: "-app"), i + 1 < a.count { tab = .apps; appsPath = [a[i + 1]] }
        else if a.contains("-installed") { tab = .apps; appsPath = ["installed"] }
        else if a.contains("-apps") { tab = .apps }
        else if a.contains("-directions") { tab = .apps; appsPath = [Navigator.package, "directions"] }
        else if a.contains("-faces") { tab = .faces }
        else { tab = .watch }
    }

    /// Runs a problem's fix: a navigation, or the work itself.
    func run(_ fix: Problem.Fix, _ watch: Watch) async {
        switch fix {
        case .connect: await watch.refresh()
        case .updateFirmware:
            tab = .settings
            settingsPath = [.firmware]
        case .updateApps(let names):
            if names.count == 1 { await AppUpdates.shared.update(names[0], watch) }
            else { await AppUpdates.shared.updateAll(names, watch) }
        case .openApp(let name):
            tab = .apps
            appsPath = [name]
        case .manageApps:
            tab = .apps
            appsPath = ["installed"]
        }
    }

    /// Vela Nav's Directions page, from the start notification of a drive.
    func showDirections() {
        tab = .apps
        appsPath = [Navigator.package, "directions"]
    }
}
