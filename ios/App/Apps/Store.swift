import SwiftUI
import WireKit

// The Store segment of the Apps tab: every app in one list, narrowed in place by the category chips, the search and the
// sort menu; before any of that, updates and what's new on top. Categories and companion kinds are the Apps shelf's on
// fmc.tools (WireKit AppCatalog, docs/apps.md).

extension EnvironmentValues {
    /// Opens a page of the Apps tab's stack. A NavigationLink in a List row gets the row's chevron and takes the
    /// whole row's tap: a button inside a row pushes instead.
    @Entry var push: (String) -> Void = { _ in }
}

/// Rows of the tab's List with no background, so the tab keeps one List (search, refresh, the picker).
struct StoreHome: View {
    /// The store's apps for this watch, as WatchApp.store has them.
    let apps: [WatchApp]
    let query: String
    @Binding var filter: StoreFilter

    var body: some View {
        let listed = apps.filter { StoreApps.shared.listing($0.name) != nil }
        // the chips count what the search and the menu leave, so they say where the matches are
        let found = { var f = filter; f.category = nil; return f.apply(listed, query: query) }()
        let shown = filter.category == nil ? found : found.filter { category($0) == filter.category }
        bare { chips(listed, found) }
        if filter == StoreFilter(), query.isEmpty {
            let updates = listed.filter { $0.update != nil }.count
            if updates > 0 { bare { UpdatesBanner(count: updates) { filter.show = .updates } } }
            bare { StoreShelf(title: String(localized: "New"), apps: StoreFilter(sort: .newest).apply(listed)) { filter.sort = .newest } }
        }
        bare { header }
        if shown.isEmpty {
            bare {
                ContentUnavailableView {
                    Label("No apps match", systemImage: "magnifyingglass")
                } actions: {
                    if filter != StoreFilter() { Button("Clear Filters") { filter = StoreFilter() } }
                }
                .padding(.top, 40)
            }
        } else {
            Section {
                ForEach(shown) { StoreRow(app: $0) }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
                    .navigationLinkIndicatorVisibility(.hidden)
                Color.clear
                    .frame(height: 80)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }

    private func category(_ app: WatchApp) -> AppCategory? { StoreApps.shared.listing(app.name)?.catalog.category }

    /// All, then the categories the store has apps in, the biggest first; the order doesn't move with a search.
    private func chips(_ listed: [WatchApp], _ found: [WatchApp]) -> some View {
        let sizes = Dictionary(grouping: listed, by: category).mapValues(\.count)
        let counts = Dictionary(grouping: found, by: category).mapValues(\.count)
        let all = filter.category == nil && filter.show == .all && filter.companion == nil
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), count: found.count, on: all) { filter = StoreFilter() }
                ForEach(AppCategory.allCases.filter { sizes[$0] != nil }.sorted { sizes[$0]! > sizes[$1]! }, id: \.self) { c in
                    chip(c.title, symbol: c.symbol, color: c.color, count: counts[c] ?? 0, on: filter.category == c) {
                        filter.category = filter.category == c ? nil : c
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.vertical, 12)
    }

    private func chip(_ title: String, symbol: String? = nil, color: Color = .primary, count: Int, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.caption.weight(.bold)).foregroundStyle(on ? Color.fmcOnAccent : color) }
                Text(title).font(.subheadline.weight(.medium))
                Text("\(count)").font(.subheadline).monospacedDigit().opacity(0.6)
            }
            .lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 36)
            .foregroundStyle(on ? Color.fmcOnAccent : .primary)
            .background(on ? Color.fmcAccent : Color(.secondarySystemGroupedBackground), in: .capsule)
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// What the list is of (the chips say how many), and the menu: sort, what's on the watch, companion.
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title2.weight(.bold)).lineLimit(2).layoutPriority(1)
            Spacer(minLength: 8)
            Menu {
                Picker("Sort", selection: $filter.sort) {
                    ForEach(StoreFilter.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Show", selection: $filter.show) {
                    ForEach(StoreFilter.Show.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("Companion", selection: $filter.companion) {
                    Text("Any").tag(AppCompanion?.none)
                    ForEach(AppCompanion.allCases, id: \.self) { Text($0.title).tag(AppCompanion?.some($0)) }
                }
                .pickerStyle(.menu)
            } label: {
                HStack(spacing: 4) {
                    Text(filter.sort.title).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.medium))
            }
            .tint(Color(.secondaryLabel))
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
    }

    private var title: String {
        let parts = [filter.category?.title, filter.show == .all ? nil : filter.show.title, filter.companion?.title].compactMap { $0 }
        return parts.isEmpty ? String(localized: "All Apps") : parts.joined(separator: " · ")
    }

    private func bare(@ViewBuilder _ content: () -> some View) -> some View {
        Section { content() }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Updates for the apps on the watch, above everything: they matter more than anything new.
private struct UpdatesBanner: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.title).foregroundStyle(Color.fmcAccent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(count) updates available").font(.headline)
                    Text("For the apps on your watch").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 20)
        }
        .buttonStyle(.plain)
    }
}

/// A row of the App Store's shelves: a title, See All, and columns of three apps that page sideways.
private struct StoreShelf: View {
    let title: String
    let apps: [WatchApp]
    let seeAll: () -> Void

    var body: some View {
        if !apps.isEmpty {
            let shown = Array(apps.prefix(12))
            let columns = stride(from: 0, to: shown.count, by: 3).map { Array(shown[$0..<min($0 + 3, shown.count)]) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title2.weight(.bold))
                    Spacer()
                    Button("See All", action: seeAll).font(.body.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.borderless)
                }
                .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(columns.indices, id: \.self) { c in
                            VStack(spacing: 0) {
                                ForEach(columns[c].indices, id: \.self) { r in
                                    StoreRow(app: columns[c][r], compact: true)
                                    if r < columns[c].count - 1 { Divider().padding(.leading, 60) }
                                }
                            }
                            .containerRelativeFrame(.horizontal) { w, _ in w - 64 }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 20)
                }
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.top, 16)
        }
    }
}

/// One app in a shelf or a list: icon, name, summary, Get. Its page on a tap.
struct StoreRow: View {
    let app: WatchApp
    /// In a shelf: tighter rows.
    var compact = false

    var body: some View {
        let listing = StoreApps.shared.listing(app.name)
        NavigationLink(value: "store:\(app.name)") {
            HStack(spacing: 12) {
                AppIcon(name: app.name, side: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title).font(.body.weight(.medium)).lineLimit(1)
                    Text(listing.map { $0.summary.isEmpty ? $0.catalog.category.title : $0.summary } ?? app.detail)
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                if app.update != nil || (app.slot == nil && listing?.package != nil) {
                    GetButton(app: app)
                } else if app.slot != nil {
                    Text("Installed").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, compact ? 7 : 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The Watch faces tab on a watch with figOS: the store's figOS apps that draw the face, as the catalog shows faces.
struct FigosFacesView: View {
    @Environment(Watch.self) private var watch

    var body: some View {
        let faces = StoreFilter(sort: .newest).apply(WatchApp.figosFaces(watch.listedLoader))
        ScrollView {
            if faces.isEmpty {
                ContentUnavailableView(StoreApps.shared.loaded ? "No watch faces yet" : "Loading…", systemImage: "square.grid.2x2")
                    .padding(.top, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(faces) { app in
                        NavigationLink(value: "store:\(app.name)") { cell(app) }.buttonStyle(.plain)
                    }
                }
                .padding()
                Text("To switch faces, hold the watch face on the watch.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding([.horizontal, .bottom])
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Watch faces")
        .task { await StoreApps.shared.load() }
        .task { if watch.phase == .idle { await watch.refresh() } }
        .refreshable {
            async let store: () = StoreApps.shared.load(force: true)
            await watch.refresh()
            await store
        }
    }

    private func cell(_ app: WatchApp) -> some View {
        let l = StoreApps.shared.listing(app.name)
        return VStack(alignment: .leading, spacing: 8) {
            FacePreview(url: l?.screenshots.first ?? l?.icon).padding(.bottom, 2)
            Text(app.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(l?.author ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            GetButton(app: app)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18, style: .continuous))
    }
}

extension AppCategory {
    var symbol: String {
        switch self {
        case .healthFitness: "heart.fill"
        case .mediaAudio: "music.note"
        case .navigationTransit: "location.north.fill"
        case .communicationAssistants: "bubble.left.and.bubble.right.fill"
        case .productivityUtilities: "wrench.and.screwdriver.fill"
        case .games: "gamecontroller.fill"
        case .watchFaces: "clock.fill"
        }
    }

    var color: Color {
        switch self {
        case .healthFitness: .pink
        case .mediaAudio: .purple
        case .navigationTransit: .blue
        case .communicationAssistants: .green
        case .productivityUtilities: .orange
        case .games: .indigo
        case .watchFaces: .teal
        }
    }
}
