import SwiftUI
import WidgetKit

/// One moment of the watch widget: the snapshot the app wrote after its last read.
struct WatchEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

/// Reads the App Group's snapshot; the app asks for a new timeline after each read of the watch, so none is planned.
struct WatchProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchEntry { WatchEntry(date: .now, snapshot: .placeholder) }

    func getSnapshot(in context: Context, completion: @escaping (WatchEntry) -> Void) {
        completion(WatchEntry(date: .now, snapshot: context.isPreview ? WidgetSnapshot.load() ?? .placeholder : WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchEntry>) -> Void) {
        completion(Timeline(entries: [WatchEntry(date: .now, snapshot: WidgetSnapshot.load())], policy: .never))
    }
}

/// The watch at a glance: connected or not, the face, apps against slots, and the first thing that needs fixing.
struct WatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "watch", provider: WatchProvider()) { entry in
            WatchWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Watch")
        .description("Your watch as the app last read it, and anything that needs fixing.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct WatchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchEntry

    var body: some View {
        if let s = entry.snapshot {
            switch family {
            case .accessoryInline:
                Label(s.problem ?? apps(s) ?? String(localized: "Watch"), systemImage: s.problem == nil ? "applewatch" : "exclamationmark.triangle")
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Label(s.watchName ?? String(localized: "Watch"), systemImage: "applewatch").font(.headline).widgetAccentable()
                    if let face = s.faceName { Text(face).lineLimit(1) }
                    if let problem = s.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").lineLimit(1)
                    } else if let apps = apps(s) {
                        Text(apps).lineLimit(1)
                    }
                }
            case .systemMedium:
                HStack(alignment: .top, spacing: 16) {
                    summary(s)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 6) {
                        if let apps = apps(s) { Text(apps).font(.subheadline.weight(.semibold)) }
                        if let stub = s.stub { Text("Stub \(stub)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            default:
                summary(s)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "applewatch").font(.title2).foregroundStyle(Color.fmcAccent)
                Text("Open the app to read your watch.").font(.subheadline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The status, the face and the first problem; a state is never told by color alone.
    private func summary(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "applewatch").font(.title2).foregroundStyle(Color.fmcAccent)
            Text(s.watchName ?? String(localized: "Watch")).font(.headline).lineLimit(1)
            if let face = s.faceName { Text(face).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 0)
            if let problem = s.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange).lineLimit(2)
            } else if let read = s.lastRead {
                Label {
                    Text(read, style: .relative) + Text(verbatim: " ") + Text("ago")
                } icon: {
                    Image(systemName: s.connected ? "checkmark.circle.fill" : "clock")
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func apps(_ s: WidgetSnapshot) -> String? {
        guard let used = s.appsUsed else { return nil }
        if let slots = s.appSlots { return String(localized: "\(used) of \(slots) apps") }
        return String(localized: "\(used) apps")
    }
}
