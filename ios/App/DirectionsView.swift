import MapKit
import SwiftUI
import WireKit

/// The Directions tab: search a place, start, and the turns go to Vela Nav on the watch.
struct DirectionsTab: View {
    @State private var nav = Navigator.shared
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                WatchSection(link: nav.watch)
                if let p = nav.locationProblem {
                    LocationSection(problem: p, settings: nav.settingsFix)
                }
                if nav.active {
                    DriveSection(nav: nav)
                } else {
                    Section {
                        Picker("Mode", selection: $nav.mode) {
                            ForEach(Navigator.Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if query.isEmpty {
                        SavedSection(nav: nav)
                    }
                    if let s = nav.status {
                        Section { Text(s).foregroundStyle(.secondary) }
                    }
                    ResultsSection(nav: nav)
                }
            }
            .navigationTitle("Directions")
            .searchable(text: $query, prompt: "Search for a place")
            .onSubmit(of: .search) { Task { await nav.search(query) } }
            .onChange(of: query) { if $1.isEmpty { Task { await nav.search("") } } }
            .overlay { if nav.searching { ProgressView() } }
            .onAppear { nav.prepareLocation() }
        }
    }
}

/// Whether the watch gets what this screen shows, and what to do when it doesn't.
private struct WatchSection: View {
    let link: Navigator.WatchLink

    var body: some View {
        Section {
            switch link {
            case .receiving:
                Label("Vela Nav is open on the watch", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .notConnected:
                Label("The watch isn't connected. Keep it near the phone with Nothing X running.",
                      systemImage: "applewatch.slash")
                    .foregroundStyle(.orange)
            case .notInstalled:
                Label("Vela Nav isn't on the watch.", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                Button("Get Vela Nav") { Permissions.shared.open = "store:\(Navigator.package)" }
            case .notOpen, .unknown:
                Label("Open Vela Nav on the watch to get the turns there.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            case .busy:
                Label("A call or an alert covers Vela Nav on the watch. The turns go again when it closes.",
                      systemImage: "pause.circle")
                    .foregroundStyle(.orange)
            }
        } footer: {
            Text("Vela Nav shows each turn, and the watch buzzes before it.")
        }
    }
}

/// Why there is no position: location off, approximate, or a weak fix.
private struct LocationSection: View {
    let problem: String
    let settings: Bool

    var body: some View {
        Section {
            Label(problem, systemImage: "location.slash").foregroundStyle(.orange)
            if settings, let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Open Settings", destination: url)
            }
        }
    }
}

private struct DriveSection: View {
    let nav: Navigator

    var body: some View {
        Section {
            if let s = nav.current {
                HStack(spacing: 16) {
                    Image(systemName: Self.symbol(s.maneuver))
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(Color.fmcAccent)
                        .frame(width: 60)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Self.distance(s.distM, imperial: s.flags.contains(.imperial)))
                            .font(.title.bold())
                        Text(nav.road.isEmpty ? Self.label(s.maneuver) : nav.road)
                            .font(.headline)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                LabeledContent("Left", value: "\(Self.distance(s.remainingM, imperial: s.flags.contains(.imperial))), "
                    + Duration.seconds(s.remainingS).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
            } else if nav.locationProblem == nil {
                HStack {
                    ProgressView()
                    Text("Waiting for your location\u{2026}").foregroundStyle(.secondary)
                }
            }
            if let s = nav.status {
                Text(s).foregroundStyle(.secondary)
            }
        } header: {
            Text("To \(nav.destinationName)")
        }
        Section {
            Button("End", role: .destructive) { nav.stop() }
        } footer: {
            Text("Location stays on while the drive runs, also with the phone locked. The watch gets the turns, road names, "
                + "distances and the route's shape in meters from where you started. It never gets latitude and longitude "
                + "or the destination's name. Anyone nearby with a Bluetooth receiver could read the same.")
        }
    }

    static func symbol(_ m: Maneuver) -> String {
        switch m {
        case .left, .sharpLeft: "arrow.turn.up.left"
        case .right, .sharpRight: "arrow.turn.up.right"
        case .slightLeft, .keepLeft: "arrow.up.left"
        case .slightRight, .keepRight: "arrow.up.right"
        case .uTurn: "arrow.uturn.down"
        case .roundabout: "arrow.triangle.2.circlepath"
        case .arrive: "mappin.and.ellipse"
        case .offRoute: "exclamationmark.triangle"
        case .straight, .none: "arrow.up"
        }
    }

    static func label(_ m: Maneuver) -> String {
        switch m {
        case .left: "Turn left"
        case .sharpLeft: "Sharp left"
        case .right: "Turn right"
        case .sharpRight: "Sharp right"
        case .slightLeft: "Slight left"
        case .slightRight: "Slight right"
        case .keepLeft: "Keep left"
        case .keepRight: "Keep right"
        case .uTurn: "Make a U-turn"
        case .roundabout: "Roundabout"
        case .arrive: "Arrive"
        case .offRoute: "Off the route"
        case .straight, .none: "Continue"
        }
    }

    static func distance(_ m: Int, imperial: Bool) -> String {
        if imperial {
            let ft = Double(m) * 3.28084
            return ft < 1000 ? "\(Int((ft / 10).rounded()) * 10) ft" : String(format: "%.1f mi", Double(m) / 1609.34)
        }
        return m < 1000 ? "\(m / 10 * 10) m" : String(format: "%.1f km", Double(m) / 1000)
    }
}

private struct SavedSection: View {
    let nav: Navigator
    @State private var picking: Shortcut?

    enum Shortcut: String, Identifiable {
        case home = "Home", work = "Work"
        var id: String { rawValue }
        var icon: String { self == .home ? "house.fill" : "briefcase.fill" }
    }

    var body: some View {
        Section {
            row(.home, nav.home)
            row(.work, nav.work)
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("Vela Nav's Home and Work buttons on the watch start these.")
        }
        .sheet(item: $picking) { s in
            PlacePicker(nav: nav, title: s.rawValue) { set(s, $0) }
        }
    }

    private func set(_ s: Shortcut, _ p: SavedPlace?) {
        if s == .home { nav.home = p } else { nav.work = p }
    }

    @ViewBuilder private func row(_ s: Shortcut, _ p: SavedPlace?) -> some View {
        if let p {
            HStack {
                Button { Task { await nav.start(to: p.item) } } label: {
                    Label { VStack(alignment: .leading) { Text(s.rawValue); Text(p.name).font(.caption).foregroundStyle(.secondary) } }
                        icon: { Image(systemName: s.icon) }
                }
                Spacer()
                Menu {
                    Button("Change \(s.rawValue)", systemImage: "pencil") { picking = s }
                    Button("Clear \(s.rawValue)", systemImage: "trash", role: .destructive) { set(s, nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").imageScale(.large)
                }
                .accessibilityLabel("\(s.rawValue) options")
                .buttonStyle(.borderless)
            }
        } else {
            Button { picking = s } label: {
                Label { Text("Set \(s.rawValue)") } icon: { Image(systemName: s.icon) }
            }
        }
    }
}

/// Search for a place and keep it as Home or Work.
private struct PlacePicker: View {
    let nav: Navigator
    let title: String
    let pick: (SavedPlace) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searching = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                if let problem {
                    Text(problem).foregroundStyle(.secondary)
                }
                ForEach(Array(results.enumerated()), id: \.offset) { _, item in
                    Button {
                        pick(nav.place(item))
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "Place").foregroundStyle(.primary)
                            Text(Navigator.subtitle(item)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Set \(title)")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search for an address or place")
            .task(id: query) { await find() }
            .overlay { if searching { ProgressView() } }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    /// Searches as the text changes, after a short pause so each keystroke doesn't start a search.
    private func find() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; problem = nil; return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await nav.lookup(q)
            guard !Task.isCancelled else { return }
            results = found
            problem = found.isEmpty ? String(localized: "Nothing found") : nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            problem = String(localized: "Search failed: \(error.localizedDescription)")
        }
    }
}

private struct ResultsSection: View {
    let nav: Navigator

    var body: some View {
        if !nav.results.isEmpty {
            Section("Places") {
                ForEach(Array(nav.results.enumerated()), id: \.offset) { _, item in
                    HStack {
                        Button { Task { await nav.start(to: item) } } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Place").foregroundStyle(.primary)
                                Text(Navigator.subtitle(item)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Menu {
                            Button("Set as Home", systemImage: "house") { nav.home = nav.place(item) }
                            Button("Set as Work", systemImage: "briefcase") { nav.work = nav.place(item) }
                        } label: {
                            Image(systemName: "ellipsis.circle").imageScale(.large)
                        }
                        .accessibilityLabel("Set as Home or Work")
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}
