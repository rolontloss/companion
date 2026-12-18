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
                if nav.active {
                    DriveSection(nav: nav)
                } else {
                    Section {
                        Picker("Mode", selection: $nav.mode) {
                            ForEach(Navigator.Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text("Open Vela Nav on the watch. It shows each turn, and the watch buzzes before it.")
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
            } else {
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
            Text("Location stays on while the drive runs, also with the phone locked. The watch gets the turns, road names "
                + "and distances, never where you are or where you go.")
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

    var body: some View {
        Section {
            row("Home", "house.fill", nav.home)
            row("Work", "briefcase.fill", nav.work)
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("Vela Nav's Home and Work buttons start these. Set them from a search result: swipe it left.")
        }
    }

    @ViewBuilder private func row(_ title: String, _ icon: String, _ p: SavedPlace?) -> some View {
        if let p {
            Button { Task { await nav.start(to: p.item) } } label: {
                Label { VStack(alignment: .leading) { Text(title); Text(p.name).font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: icon) }
            }
            .swipeActions {
                Button("Clear", role: .destructive) { if title == "Home" { nav.home = nil } else { nav.work = nil } }
            }
        } else {
            Label("\(title) not set", systemImage: icon).foregroundStyle(.secondary)
        }
    }
}

private struct ResultsSection: View {
    let nav: Navigator

    var body: some View {
        if !nav.results.isEmpty {
            Section("Places") {
                ForEach(Array(nav.results.enumerated()), id: \.offset) { _, item in
                    Button { Task { await nav.start(to: item) } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "Place").foregroundStyle(.primary)
                            Text(Navigator.subtitle(item)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Home") { nav.home = nav.place(item) }.tint(.blue)
                        Button("Work") { nav.work = nav.place(item) }.tint(.indigo)
                    }
                }
            }
        }
    }
}
