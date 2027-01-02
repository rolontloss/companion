import ActivityKit
import Foundation

/// Shows an install on the watch as a Live Activity on the Lock Screen and in the Dynamic Island, from its start to
/// its end. Nothing shows when the user turned Live Activities off for the app.
@MainActor final class InstallActivity {
    private let activity: Activity<InstallActivityAttributes>
    private var last: InstallActivityAttributes.ContentState

    private init(_ activity: Activity<InstallActivityAttributes>, _ state: InstallActivityAttributes.ContentState) {
        (self.activity, last) = (activity, state)
    }

    /// Starts one for `title`; nil when Live Activities are off or the system refused.
    static func start(title: String, firmware: Bool, step: String) -> InstallActivity? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        let state = InstallActivityAttributes.ContentState(progress: nil, step: step, finished: false, failed: false)
        do {
            let activity = try Activity.request(attributes: InstallActivityAttributes(title: title, isFirmware: firmware),
                                                content: .init(state: state, staleDate: nil))
            return InstallActivity(activity, state)
        } catch {
            DevLog.shared.log("Live Activity not started: \(error.localizedDescription)")
            return nil
        }
    }

    /// The step and its progress. Updates closer than 5 percent apart are skipped: the system limits how often an
    /// activity redraws.
    func update(_ progress: Double?, step: String) {
        let state = InstallActivityAttributes.ContentState(progress: progress, step: step, finished: false, failed: false)
        if state.step == last.step, let p = progress, let q = last.progress, abs(p - q) < 0.05 { return }
        last = state
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    /// Ends it, leaving the outcome on the Lock Screen for a few minutes.
    func end(_ success: Bool, step: String) {
        let state = InstallActivityAttributes.ContentState(progress: success ? 1 : last.progress, step: step,
                                                           finished: success, failed: !success)
        Task { await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now + 240)) }
    }
}
