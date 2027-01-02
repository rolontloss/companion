import ActivityKit
import SwiftUI
import WidgetKit

/// An install on the watch, on the Lock Screen and in the Dynamic Island.
struct InstallLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: InstallActivityAttributes.self) { context in
            InstallLockScreenView(attributes: context.attributes, state: context.state)
                .padding(16)
                .activityBackgroundTint(Color(.systemBackground).opacity(0.85))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.attributes.isFirmware ? "cpu" : "applewatch").font(.title2).foregroundStyle(Color.fmcAccent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StatusSymbol(state: context.state).font(.title2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.title).font(.headline).lineLimit(1)
                        InstallProgress(state: context.state)
                    }
                }
            } compactLeading: {
                Image(systemName: context.attributes.isFirmware ? "cpu" : "applewatch").foregroundStyle(Color.fmcAccent)
            } compactTrailing: {
                if let p = context.state.progress, !context.state.finished, !context.state.failed {
                    Text(p, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                } else {
                    StatusSymbol(state: context.state)
                }
            } minimal: {
                StatusSymbol(state: context.state)
            }
        }
    }
}

private struct InstallLockScreenView: View {
    let attributes: InstallActivityAttributes
    let state: InstallActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: attributes.isFirmware ? "cpu" : "applewatch")
                .font(.title).foregroundStyle(Color.fmcAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(attributes.title).font(.headline).lineLimit(1)
                    Spacer()
                    StatusSymbol(state: state)
                }
                InstallProgress(state: state)
            }
        }
    }
}

/// The step in words and its bar; no bar while the step has no measure.
private struct InstallProgress: View {
    let state: InstallActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = state.progress, !state.failed {
                ProgressView(value: p).tint(Color.fmcAccent)
            }
            Text(state.step).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// Done, failed or running, as a symbol: never by color alone.
private struct StatusSymbol: View {
    let state: InstallActivityAttributes.ContentState

    var body: some View {
        if state.finished {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Installed")
        } else if state.failed {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Not installed")
        } else {
            Image(systemName: "arrow.down.circle").foregroundStyle(Color.fmcAccent).accessibilityLabel("Installing")
        }
    }
}
