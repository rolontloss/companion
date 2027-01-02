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
                        if browsing {
                            if !loading { CategoryPills(apps: all) }
                            OnYourWatch(store: all)
                        } else { Color.clear.frame(height: 1) }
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
            if loader != nil {
                ShelfHeader(title: String(localized: "On Your Watch"), subtitle: subtitle(loader, on)) { push("installed") }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On Your Watch").font(.title2.weight(.bold))
                        Text(subtitle(loader, on)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if case .checked(nil) = watch.phase {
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
            }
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
            let featured = featured(listed)
            if !featured.isEmpty { bare { FeaturedCarousel(apps: featured) } }
            let updates = listed.filter { $0.update != nil }.count
            if updates > 0 { bare { UpdatesBanner(count: updates) { filter.show = .updates } } }
            bare {
                StoreShelf(title: String(localized: "New"), subtitle: String(localized: "Just added to the store"),
                           apps: StoreFilter(sort: .newest).apply(listed)) { filter.sort = .newest }
            }
            bare {
                StoreShelf(title: String(localized: "Popular"), subtitle: String(localized: "The most installed"),
                           apps: StoreFilter(sort: .downloads).apply(listed)) { filter.sort = .downloads }
            }
            bare { CategoryTiles(apps: listed) }
            // a shelf per category that has a few apps, the biggest first
            let byCategory = Dictionary(grouping: listed, by: category)
            ForEach(AppCategory.allCases.filter { (byCategory[$0]?.count ?? 0) >= 3 }
                        .sorted { byCategory[$0]!.count > byCategory[$1]!.count }, id: \.self) { c in
                bare { CategoryShelf(category: c, apps: StoreFilter().apply(byCategory[c] ?? [])) }
            }
            bare {
                StoreShelf(title: String(localized: "Recently Updated"), subtitle: String(localized: "New versions from their authors"),
                           apps: StoreFilter(sort: .updated).apply(listed)) { filter.sort = .updated }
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

    /// The carousel: up to five apps not on the watch yet that have screenshots, from the newest twelve; the first
    /// changes each day.
    private func featured(_ listed: [WatchApp]) -> [WatchApp] {
        let pool = Array(StoreFilter(sort: .newest).apply(listed)
            .filter { $0.slot == nil && StoreApps.shared.listing($0.name)?.screenshots.isEmpty == false }
            .prefix(12))
        guard !pool.isEmpty else { return [] }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? 0
        let start = day % pool.count
        return Array((pool[start...] + pool[..<start]).prefix(5))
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

/// The Store's lead, as the App Store's: pages of one app each that swipe sideways, a line above each saying why,
/// the app's screenshot on a watch in a card of its category's color, and its row along the bottom.
private struct FeaturedCarousel: View {
    @Environment(\.zoom) private var zoom
    let apps: [WatchApp]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(apps) { page($0).containerRelativeFrame(.horizontal) { w, _ in w - 40 } }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.top, 20)
    }

    private func page(_ app: WatchApp) -> some View {
        let listing = StoreApps.shared.listing(app.name)
        let c = listing?.catalog.category
        let tint = c?.color ?? .fmcAccent
        return NavigationLink(value: "store:\(app.name)") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.map { String(localized: "New in \($0.title)") } ?? String(localized: "New"))
                        .font(.caption.weight(.semibold)).textCase(.uppercase).foregroundStyle(tint)
                    Text(app.title).font(.title2).lineLimit(1)
                    Text(listing?.summary.isEmpty == false ? listing!.summary : (c?.title ?? ""))
                        .font(.title3).foregroundStyle(.secondary).lineLimit(1)
                }
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [tint.opacity(0.9), tint.opacity(0.45), .black.opacity(0.85)], startPoint: .topTrailing, endPoint: .bottomLeading)
                    if let shot = listing?.screenshots.first {
                        WatchFrame(side: 92) {
                            AsyncImage(url: shot) { $0.resizable().scaledToFill() } placeholder: { Color.black }
                        }
                        .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                        .frame(maxHeight: .infinity)
                        .padding(.bottom, 56)
                        .accessibilityHidden(true)
                    }
                    HStack(spacing: 12) {
                        AppIcon(name: app.name, side: 44).zoomSource("store:\(app.name)", in: zoom)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(c?.title ?? "").font(.caption).opacity(0.75).lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        Spacer(minLength: 8)
                        GetButton(app: app, onMedia: true)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(.ultraThinMaterial.opacity(0.9))
                    .environment(\.colorScheme, .dark)
                }
                .aspectRatio(1.55, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Under the title, as the App Store's: a pill per category that opens its page.
struct CategoryPills: View {
    @Environment(\.push) private var push
    let apps: [WatchApp]

    var body: some View {
        let sizes = Dictionary(grouping: apps.compactMap { StoreApps.shared.listing($0.name)?.catalog.category }, by: { $0 }).mapValues(\.count)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(AppCategory.allCases.filter { sizes[$0] != nil }.sorted { sizes[$0]! > sizes[$1]! }, id: \.self) { c in
                    Button { push("category:\(c.rawValue)") } label: {
                        HStack(spacing: 8) {
                            Image(systemName: c.symbol).font(.subheadline.weight(.bold)).foregroundStyle(.white)
                                .frame(width: 28, height: 28).background(c.color.gradient, in: .circle)
                            Text(c.title).font(.body.weight(.medium)).lineLimit(1)
                        }
                        .padding(.leading, 6).padding(.trailing, 16).frame(minHeight: 44)
                        .background(Color(.secondarySystemGroupedBackground), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 8)
    }
}

/// A shelf's title: the name with a chevron that opens everything on it, and a line under it.
struct ShelfHeader: View {
    let title: String
    var subtitle: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.title2.weight(.bold)).foregroundStyle(.primary)
                    Image(systemName: "chevron.right").font(.title3.weight(.bold)).foregroundStyle(.secondary)
                }
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Browse Categories: big tiles in the category's color, two rows that scroll sideways.
private struct CategoryTiles: View {
    @Environment(\.push) private var push
    let apps: [WatchApp]

    var body: some View {
        let sizes = Dictionary(grouping: apps.compactMap { StoreApps.shared.listing($0.name)?.catalog.category }, by: { $0 }).mapValues(\.count)
        let shown = AppCategory.allCases.filter { sizes[$0] != nil }.sorted { sizes[$0]! > sizes[$1]! }
        VStack(alignment: .leading, spacing: 10) {
            ShelfHeader(title: String(localized: "Browse Categories")) { push("categories") }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(104), spacing: 12), GridItem(.fixed(104), spacing: 12)], spacing: 12) {
                    ForEach(shown, id: \.self) { c in
                        Button { push("category:\(c.rawValue)") } label: { CategoryTile(category: c) }
                            .buttonStyle(.plain)
                            .containerRelativeFrame(.horizontal) { w, _ in (w - 52) / 2 }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 20)
            }
            .scrollTargetBehavior(.viewAligned)
        }
        .padding(.top, 28)
    }
}

struct CategoryTile: View {
    let category: AppCategory

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [category.color.opacity(0.75), category.color], startPoint: .top, endPoint: .bottom)
            Image(systemName: category.symbol)
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                .rotationEffect(.degrees(-8))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(14)
            Text(category.title)
                .font(.headline).foregroundStyle(.white).lineLimit(2)
                .padding(14)
        }
        .frame(height: 104)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
    }
}

/// A category's shelf on the Store: its name opens the category's page.
private struct CategoryShelf: View {
    @Environment(\.push) private var push
    let category: AppCategory
    let apps: [WatchApp]

    var body: some View {
        StoreShelf(title: category.title, subtitle: category.blurb, apps: apps) { push("category:\(category.rawValue)") }
    }
}

/// A category's page, as the App Store's: its apps not on the watch in a carousel, then every app in it, with the sort.
struct CategoryView: View {
    @Environment(Watch.self) private var watch
    let category: AppCategory
    @State private var sort = StoreFilter.Sort.downloads

    var body: some View {
        let apps = WatchApp.store(watch.listedLoader, Permissions.shared)
            .filter { StoreApps.shared.listing($0.name)?.catalog.category == category }
        let featured = Array(StoreFilter(sort: .newest).apply(apps)
            .filter { $0.slot == nil && StoreApps.shared.listing($0.name)?.screenshots.isEmpty == false }.prefix(5))
        List {
            Section {
                if !featured.isEmpty { FeaturedCarousel(apps: featured) }
                HStack(alignment: .firstTextBaseline) {
                    Text("\(apps.count) apps").font(.title2.weight(.bold))
                    Spacer()
                    Picker("Sort", selection: $sort) {
                        ForEach(StoreFilter.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).tint(Color(.secondaryLabel))
                }
                .padding(.horizontal, 20).padding(.top, 20)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            Section {
                ForEach(StoreFilter(sort: sort).apply(apps)) { StoreRow(app: $0) }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
                    .navigationLinkIndicatorVisibility(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(category.title)
    }
}

/// Every category as a tile, from Browse Categories.
struct CategoriesView: View {
    @Environment(\.push) private var push

    var body: some View {
        let listed = StoreApps.shared.all.map(\.catalog.category)
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(AppCategory.allCases.filter(listed.contains), id: \.self) { c in
                    Button { push("category:\(c.rawValue)") } label: { CategoryTile(category: c) }.buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Categories")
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
    var subtitle: String?
    let apps: [WatchApp]
    let seeAll: () -> Void

    var body: some View {
        if !apps.isEmpty {
            let shown = Array(apps.prefix(12))
            let columns = stride(from: 0, to: shown.count, by: 3).map { Array(shown[$0..<min($0 + 3, shown.count)]) }
            VStack(alignment: .leading, spacing: 0) {
                ShelfHeader(title: title, subtitle: subtitle, action: seeAll).padding(.bottom, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(columns.indices, id: \.self) { c in
                            VStack(spacing: 0) {
                                ForEach(columns[c].indices, id: \.self) { r in
                                    StoreRow(app: columns[c][r], compact: true)
                                    if r < columns[c].count - 1 { Divider().padding(.leading, 72) }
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
            .padding(.top, 28)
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
                AppIcon(name: app.name, side: 60).zoomSource("store:\(app.name)", in: zoom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title).font(.body).lineLimit(1)
                    Text(listing.map { $0.summary.isEmpty ? $0.catalog.category.title : $0.summary } ?? app.detail)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if app.update != nil || (app.slot == nil && listing?.package != nil) {
                    GetButton(app: app)
                } else if app.slot != nil {
                    GetButton(app: app)
                }
            }
            .padding(.vertical, compact ? 9 : 10)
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

    /// The line under its shelf on the Store.
    var blurb: String {
        switch self {
        case .healthFitness: String(localized: "Move, sleep and heart")
        case .mediaAudio: String(localized: "Music and sound on your wrist")
        case .navigationTransit: String(localized: "Maps, directions and transit")
        case .communicationAssistants: String(localized: "Replies, calls and assistants")
        case .productivityUtilities: String(localized: "Handy tools for every day")
        case .games: String(localized: "Quick games for the wrist")
        case .watchFaces: String(localized: "New faces for the watch")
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
