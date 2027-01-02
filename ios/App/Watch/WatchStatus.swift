import SwiftUI
import WireKit

/// The watch tile from workout-companion's WatchView, with Zeron's capsule button under it.
struct WatchStatus: View {
    @Environment(Watch.self) private var watch

    /// The face on screen as last read.
    private var active: DialSlot? {
        guard let id = watch.faces.active else { return nil }
        return DialSlot(id: id, index: watch.faces.faces.firstIndex(of: id) ?? 0)
    }

    var body: some View {
        // the bezel is the layout: the same gap above it and to the button; case and strap get cut by both
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                WatchFrame(side: 76) {
                    // the face on screen once connected; till then what the app is doing
                    switch watch.phase {
                    case .checking: ProgressView().tint(.white)
                    // the watch still names a stock face, but figOS is on its screen
                    case .checked where watch.runsFigos:
                        if let face = watch.loader?.figosFaces?.first(where: \.active) { FigosFacePicture(face: face) } else {
                            Text(verbatim: "figOS").font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(.white)
                        }
                    case .checked: if let active { DialPicture(slot: active) } else { Color.black }
                    case .idle, .failed:
                        Image(systemName: "antenna.radiowaves.left.and.right.slash")
                            .font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                // the bezel lines up with the button's left edge; the case hangs out past it
                .padding(.trailing, 16)
                VStack(alignment: .leading, spacing: 2) {
                    // one line each: a taller row would move the watch
                    Text(title).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    Text(detail).font(.subheadline).foregroundStyle(detailColor).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            // one element for VoiceOver: "Connected, App Loader found"
            .accessibilityElement(children: .combine)
            Button {
                Task { await watch.refresh() }
            } label: {
                Label(watch.phase == .idle ? "Connect" : "Check again",
                      systemImage: watch.phase == .idle ? "dot.radiowaves.left.and.right" : "arrow.clockwise")
            }
            .buttonStyle(.primary)
            .disabled(watch.phase == .checking)
            // opaque while disabled: the strap runs under it
            .background(Color(.secondarySystemGroupedBackground), in: .capsule)
        }
    }

    private var connected: Bool { if case .checked = watch.phase { true } else { false } }

    private var title: LocalizedStringKey {
        if watch.installing { return "Updating" }
        return switch watch.phase {
        case .idle: "Not connected"
        case .checking: "Connecting…"
        case .checked: "Connected"
        case .failed: "Couldn't connect"
        }
    }

    private var detail: String {
        if watch.installing { return String(localized: "The watch is installing the update…") }
        return switch watch.phase {
        case .idle: watch.lastRead.map { String(localized: "Last read \($0.formatted(.relative(presentation: .named)))") }
            ?? String(localized: "Tap Connect to read it")
        case .checking: String(localized: "This takes a few seconds")
        case .checked(let state): state == nil ? String(localized: "Ready for watch faces")
            : state?.figos == true ? String(localized: "figOS found") : String(localized: "App Loader found")
        case .failed(let message): message
        }
    }

    private var detailColor: Color {
        if watch.installing { return .secondary }
        return switch watch.phase {
        case .checked: .fmcSuccess
        case .failed: .fmcWarning
        default: .secondary
        }
    }
}

