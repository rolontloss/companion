import ActivityKit
import Foundation

/// The Live Activity of an install on the watch: an app from the store or a file, or a firmware update.
struct InstallActivityAttributes: ActivityAttributes {
    /// What changes while it runs.
    struct ContentState: Codable, Hashable {
        /// 0...1; nil while the step has no measure (connecting, waiting for the restart).
        var progress: Double?
        /// The step, in a few words: "Sending", "Restarting".
        var step: String
        var finished: Bool
        var failed: Bool
    }

    /// What is being installed: the app's name, or the firmware's.
    var title: String
    var isFirmware: Bool
}
