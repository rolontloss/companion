import SwiftUI
import WidgetKit

/// The widget extension: the watch widget and the install Live Activity.
@main
struct SystemWidgetsBundle: WidgetBundle {
    var body: some Widget {
        WatchWidget()
        InstallLiveActivity()
    }
}

extension Color {
    /// fmc.tools --color-accent, as the app's Style.swift has it.
    static let fmcAccent = Color(red: 1, green: 0.78, blue: 0)
}
