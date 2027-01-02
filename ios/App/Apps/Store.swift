import SwiftUI
import WireKit

// The Apps tab is the Store, as the App Store and the Watch app lay it out: the watch's own apps on a shelf at the top,
// then a featured app, updates, what's new and a shelf per category, then every app. A search, a category or the menu
// narrow it to one list in place. Categories and companion kinds are the Apps shelf's on fmc.tools (WireKit AppCatalog,
// docs/apps.md).

extension EnvironmentValues {
    /// Opens a page of the Apps tab's stack. A NavigationLink in a List row gets the row's chevron and takes the
    /// whole row's tap: a button inside a row pushes instead.
    @Entry var push: (String) -> Void = { _ in }
    /// The Apps tab's namespace for the zoom from an icon into its page.
    @Entry var zoom: Namespace.ID? = nil
}

extension View {
    /// The page zooms out of the view marked `zoomSource(id)`; a plain push before iOS 18.
    @ViewBuilder func zoomed(from id: String, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18, *), let namespace { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }

    @ViewBuilder func zoomSource(_ id: String, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18, *), let namespace { matchedTransitionSource(id: id, in: namespace) } else { self }
    }
}

/// The Apps tab's first page: the Store, with the watch's apps on top.
struct AppsView: View {
    @Environment(Watch.self) private var watch
    private var perms = Permissions.shared
    @State private var query = ""
    @State private var filter = StoreFilter()
    @State private var topOriginY: CGFloat?
    @State private var showBackToTop = false

    var body: some View {
        let store = StoreApps.shared
        let all = WatchApp.store(watch.listedLoader, perms)
        let loading = all.isEmpty && !store.loaded
        let browsing = query.isEmpty && filter == StoreFilter()
        GeometryReader { outer in
            ScrollViewReader { proxy in
                List {
                    Section {
                        if browsing { OnYourWatch(store: all) } else { Color.clear.frame(height: 1) }
                    }
                    .id("top")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .background {
                        GeometryReader { geo in
                            let minY = geo.frame(in: .named("store")).minY
                            Color.clear
                                .onAppear { if topOriginY == nil { topOriginY = minY } }
                                .onChange(of: minY) { _, newY in
                                    if topOriginY == nil { topOriginY = newY }
                                    if let origin = topOriginY { showBackToTop = (origin - newY) > outer.size.height }
                                }
                        }
                    }
                    if store.offline, let fetched = store.fetched {
                        Section {
                            Label("Offline. The Store as of \(fetched, format: .relative(presentation: .named)).", systemImage: "wifi.slash")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal, 20).padding(.vertical, 6)
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    if loading {
                        placeholders
                    } else if !all.isEmpty {
                        StoreHome(apps: all, query: query, filter: $filter)
                    }
                }
                .listStyle(.plain)
                .coordinateSpace(name: "store")
                .scrollContentBackground(.hidden)
                .background(Color(.systemGroupedBackground))
                .overlay {
                    if all.isEmpty, !loading {
                        ContentUnavailableView {
                            Label("Couldn't load the Store", systemImage: "wifi.slash")
                        } description: {
                            Text("Check the connection, then try again.")
                        } actions: {
                            Button("Try Again") { Task { await store.load(force: true) } }
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showBackToTop {
                        Button {
                            withAnimation { proxy.scrollTo("top", anchor: .top) }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(Color.fmcAccent)
                                .frame(width: 53, height: 53)
                                .background(.regularMaterial, in: .circle)
                                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                        }
                        .accessibilityLabel("Back to top")
                        .padding(.trailing, 20)
                        .padding(.bottom, 16)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: showBackToTop)
                .animation(.snappy, value: browsing)
            }
        }
        .navigationTitle("Apps")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Apps and categories"))
        .task { await StoreApps.shared.load() }
        // the watch's apps fill the top shelf: read them here too, not only from Connect on the Watch tab
        .task { if watch.phase == .idle { await watch.refresh() } }
        .refreshable {
            async let store: () = StoreApps.shared.load(force: true)
            await watch.refresh()
            await store
        }
    }

    /// The shelves' shape while the store loads the first time.
    private var placeholders: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)).frame(height: 200)
                ForEach(0..<5, id: \.self) { _ in
                    HStack(spacing: 12) {
                        Circle().fill(Color(.systemGray5)).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "Placeholder name")
                            Text(verbatim: "A summary of the app").font(.footnote)
                        }
                    }
                    .redacted(reason: .placeholder)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// The top of the Store: the watch's apps, in the watch's order, with what needs doing about them. See All opens the
/// full list (order, delete, requests); a new install shows up here with its ring while it sends.
struct OnYourWatch: View {
    @Environment(Watch.self) private var watch
    @Environment(\.push) private var push
    @Environment(\.zoom) private var zoom
    /// The store's apps, for the ones being installed that aren't on the watch yet.
    let store: [WatchApp]
    private var perms = Permissions.shared

    init(store: [WatchApp]) { self.store = store }

    var body: some View {
        let loader = watch.listedLoader
        let on = loader == nil ? [] : AppOrder.shared.sorted(WatchApp.all(loader, perms).filter { $0.slot != nil })
        let arriving = store.filter { $0.slot == nil && AppUpdates.shared.progress[$0.name] != nil }
        let apps = on + arriving
        let updates = on.filter { $0.update != nil }
        let asks = perms.asks(watch).count
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On Your Watch").font(.title2.weight(.bold))
                    Text(subtitle(loader, on)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if loader != nil {
                    Button("See All") { push("installed") }
                        .font(.body.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.borderless)
                } else if case .checked(nil) = watch.phase {
                    Button("Firmware") { push("firmware") }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small).fontWeight(.bold)
                } else {
                    Button { Task { await watch.refresh() } } label: {
                        if watch.isChecking { ProgressView() } else { Text("Connect").fontWeight(.bold) }
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                    .disabled(watch.isChecking)
                }
            }
            .padding(.horizontal, 20)
            if !apps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(apps) { app in
                            Button { push(app.slot == nil ? "store:\(app.name)" : app.name) } label: { tile(app) }
                                .buttonStyle(.plain)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .animation(.snappy, value: apps.map(\.name))
            }
            if !updates.isEmpty || asks > 0 {
                HStack(spacing: 10) {
                    if !updates.isEmpty {
                        Button {
                            Task { await AppUpdates.shared.updateAll(updates.map(\.name), watch) }
                        } label: {
                            Label(updates.count == 1 ? String(localized: "Update 1 App") : String(localized: "Update \(updates.count) Apps"),
                                  systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!AppUpdates.shared.queued.isEmpty || !AppUpdates.shared.progress.isEmpty)
                    }
                    if asks > 0 {
                        Button { push("installed") } label: {
                            Label(asks == 1 ? String(localized: "1 Request") : String(localized: "\(asks) Requests"), systemImage: "hand.raised.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .buttonBorderShape(.capsule).controlSize(.small).fontWeight(.semibold)
                .padding(.horizontal, 20)
            }
        }
        .padding(.vertical, 16)
        // a new app landing on the watch
        .sensoryFeedback(trigger: on.count) { old, new in new > old ? .success : nil }
    }

    private func tile(_ app: WatchApp) -> some View {
        let progress = AppUpdates.shared.progress[app.name] ?? (AppUpdates.shared.queued.contains(app.name) ? 0 : nil)
        return VStack(spacing: 6) {
            AppIcon(name: app.name, side: 60)
                .opacity(progress == nil ? 1 : 0.45)
                .overlay { if let progress { ProgressRing(value: progress, lineWidth: 4).frame(width: 34, height: 34) } }
                .overlay(alignment: .topTrailing) {
                    if progress == nil, app.update != nil {
                        Image(systemName: "arrow.down.circle.fill").font(.body).foregroundStyle(Color.fmcOnAccent, Color.fmcAccent)
                            .background(Circle().fill(Color(.systemGroupedBackground)).padding(-2))
                    } else if perms.pendingCount(app.name) > 0 {
                        CountBadge(count: perms.pendingCount(app.name))
                    }
                }
                .zoomSource(app.slot == nil ? "store:\(app.name)" : app.name, in: zoom)
            Text(app.title).font(.caption).lineLimit(1).frame(width: 68)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(progress != nil ? Text("Installing") : app.update != nil ? Text("Update available") : Text(""))
    }

    private func subtitle(_ loader: LoaderState?, _ apps: [WatchApp]) -> String {
        if watch.isChecking, loader == nil { return String(localized: "Connecting") }
        if case .checked(nil) = watch.phase { return String(localized: "Apps need the patched firmware") }
        guard let loader else { return String(localized: "Connect to see your apps") }
        if loader.figos { return String(localized: "\(apps.count) figOS apps") }
        if apps.isEmpty { return String(localized: "No apps yet. \(loader.slots) slots free") }
        let free = loader.slots - loader.apps.count
        return free == 0 ? String(localized: "\(apps.count) apps, no slots free") : String(localized: "\(apps.count) apps, \(free) slots free")
    }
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
        let browsing = filter == StoreFilter() && query.isEmpty
        if browsing {
            if let featured = featured(listed) { bare { FeaturedCard(app: featured) } }
            let updates = listed.filter { $0.update != nil }.count
            if updates > 0 { bare { UpdatesBanner(count: updates) { filter.show = .updates } } }
            bare { StoreShelf(title: String(localized: "New"), apps: StoreFilter(sort: .newest).apply(listed)) { filter.sort = .newest } }
            // a shelf per category that has a few apps, the biggest first
            let byCategory = Dictionary(grouping: listed, by: category)
            ForEach(AppCategory.allCases.filter { (byCategory[$0]?.count ?? 0) >= 3 }
                        .sorted { byCategory[$0]!.count > byCategory[$1]!.count }, id: \.self) { c in
                bare { StoreShelf(title: c.title, apps: StoreFilter().apply(byCategory[c] ?? [])) { filter.category = c } }
            }
        } else {
            bare { chips(listed, found) }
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

    /// One app to lead with: not on the watch yet, with screenshots, among the newest; it changes each day.
    private func featured(_ listed: [WatchApp]) -> WatchApp? {
        let pool = StoreFilter(sort: .newest).apply(listed)
            .filter { $0.slot == nil && StoreApps.shared.listing($0.name)?.screenshots.isEmpty == false }
            .prefix(7)
        guard !pool.isEmpty else { return nil }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? 0
        return pool[pool.startIndex + day % pool.count]
    }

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

/// The Store's lead: one app large, its screenshot on a watch, as the App Store's Today cards do.
private struct FeaturedCard: View {
    @Environment(\.zoom) private var zoom
    let app: WatchApp

    var body: some View {
        let listing = StoreApps.shared.listing(app.name)
        let c = listing?.catalog.category
        NavigationLink(value: "store:\(app.name)") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(c.map { String(localized: "New in \($0.title)") } ?? String(localized: "New"))
                            .font(.caption.weight(.bold)).textCase(.uppercase).foregroundStyle(c?.color ?? .secondary)
                        Text(app.title).font(.title.weight(.bold)).lineLimit(2).minimumScaleFactor(0.8)
                        if let summary = listing?.summary, !summary.isEmpty {
                            Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let shot = listing?.screenshots.first {
                        WatchFrame(side: 64) {
                            AsyncImage(url: shot) { $0.resizable().scaledToFill() } placeholder: { Color.black }
                        }
                        .accessibilityHidden(true)
                    }
                }
                .padding(20)
                Divider().padding(.horizontal, 20)
                HStack(spacing: 12) {
                    AppIcon(name: app.name, side: 40).zoomSource("store:\(app.name)", in: zoom)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(c?.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    GetButton(app: app)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
            .contentShape(.rect(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 8)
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
    @Environment(\.zoom) private var zoom
    let app: WatchApp
    /// In a shelf: tighter rows.
    var compact = false

    var body: some View {
        let listing = StoreApps.shared.listing(app.name)
        NavigationLink(value: "store:\(app.name)") {
            HStack(spacing: 12) {
                AppIcon(name: app.name, side: 48).zoomSource("store:\(app.name)", in: zoom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title).font(.body.weight(.medium)).lineLimit(1)
                    Text(listing.map { $0.summary.isEmpty ? $0.catalog.category.title : $0.summary } ?? app.detail)
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                if app.update != nil || (app.slot == nil && listing?.package != nil) {
                    GetButton(app: app)
                } else if app.slot != nil {
                    GetButton(app: app)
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
