import SwiftUI
import WireKit

// The Store segment of the Apps tab, laid out as the App Store's Apps page: a featured carousel, shelves of three rows
// a column with See All, and a tile a category. See All and a tile open StoreListView, which has the filters in sight.
// Categories and companion kinds are the Apps shelf's on fmc.tools (WireKit AppCatalog, docs/apps.md).

extension EnvironmentValues {
    /// Opens a page of the Apps tab's stack. A NavigationLink in a List row gets the row's chevron and takes the
    /// whole row's tap: the front page's banner, See All and tiles are buttons that push instead.
    @Entry var push = PushAction { _ in }
}

/// The Apps tab's `push`. Equal to any other: it always appends to that tab's one stack, so a new closure on each
/// update changes nothing for the pages that read it (a bare closure can't be compared, and would redraw them all).
struct PushAction: Equatable {
    let run: (String) -> Void
    func callAsFunction(_ page: String) { run(page) }
    static func == (_: Self, _: Self) -> Bool { true }
}

/// The front page: rows of the tab's List with no background, so the tab keeps one List (search, refresh, the picker).
struct StoreHome: View {
    /// The store's apps for this watch, as WatchApp.store has them.
    let apps: [WatchApp]

    var body: some View {
        let store = StoreApps.shared
        let listed = apps.filter { store.listing($0.name) != nil }
        let updates = listed.filter { $0.update != nil }
        let popular = StoreFilter(sort: .downloads).apply(listed)
        if !updates.isEmpty { bare { UpdatesBanner(count: updates.count) } }
        bare { FeaturedCarousel(apps: featured(popular)) }
        bare { StoreShelf(title: String(localized: "New"), kind: "new", apps: StoreFilter(sort: .newest).apply(listed)) }
        bare { CategoryGrid(apps: listed) }
        bare { StoreShelf(title: String(localized: "Popular"), kind: "popular", apps: popular, ranked: true) }
        bare { StoreShelf(title: AppCategory.games.title, kind: "category:games", apps: StoreFilter(category: .games, sort: .downloads).apply(listed)) }
        bare {
            StoreShelf(title: String(localized: "Works with FMC Companion"), kind: "companion:fmc-companion",
                  apps: StoreFilter(companion: .fmcCompanion, sort: .downloads).apply(listed))
        }
    }

    /// The most downloaded, the ones with screenshots first: a card shows one on a watch.
    private func featured(_ popular: [WatchApp]) -> [WatchApp] {
        let shots = popular.filter { StoreApps.shared.listing($0.name)?.screenshots.isEmpty == false }
        return Array((shots + popular.filter { a in !shots.contains { $0.name == a.name } }).prefix(5))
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
    @Environment(\.push) private var push
    let count: Int

    var body: some View {
        Button { push("list:updates") } label: {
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
            .padding(.horizontal, 20).padding(.top, 12)
        }
        .buttonStyle(.plain)
    }
}

/// Big cards that page sideways: the app's icon blown up behind it, its first screenshot on a watch.
private struct FeaturedCarousel: View {
    let apps: [WatchApp]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(apps) { app in
                    FeaturedCard(app: app).containerRelativeFrame(.horizontal) { w, _ in w - 40 }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.top, 12)
    }
}

private struct FeaturedCard: View {
    let app: WatchApp

    var body: some View {
        let listing = StoreApps.shared.listing(app.name)
        NavigationLink(value: "store:\(app.name)") {
            ZStack(alignment: .bottomLeading) {
                backdrop(listing?.icon)
                if let shot = listing?.screenshots.first {
                    WatchFrame(side: 92) {
                        AsyncImage(url: shot) { $0.resizable().scaledToFill() } placeholder: { Color.black }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 26).padding(.trailing, 30)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let c = listing?.catalog.category {
                        Text(c.title.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.7))
                    }
                    Text(app.title).font(.title2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    if let s = listing?.summary, !s.isEmpty {
                        Text(s).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                            .frame(maxWidth: 240, alignment: .leading)
                    }
                    HStack(spacing: 10) {
                        AppIcon(name: app.name, side: 40)
                        if let a = listing?.author, !a.isEmpty {
                            Text(a).font(.footnote).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer()
                        GetButton(app: app)
                    }
                    .padding(.top, 6)
                }
                .padding(16)
            }
            .frame(height: 236)
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
            .contentShape(.rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func backdrop(_ icon: URL?) -> some View {
        // an overlay: the square icon takes the card's size, it doesn't set it
        Color(.systemGray3).overlay {
            if let icon {
                AsyncImage(url: icon) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    .scaleEffect(1.6).blur(radius: 40).saturation(1.3)
            }
        }
        .overlay(LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
    }
}

/// A row of the App Store's shelves: a title, See All, and columns of three apps that page sideways.
private struct StoreShelf: View {
    @Environment(\.push) private var push
    let title: String
    /// What See All opens (StoreListView's kind).
    let kind: String
    let apps: [WatchApp]
    var ranked = false

    var body: some View {
        if !apps.isEmpty {
            let shown = Array(apps.prefix(12))
            let columns = stride(from: 0, to: shown.count, by: 3).map { Array(shown[$0..<min($0 + 3, shown.count)]) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title2.weight(.bold))
                    Spacer()
                    Button("See All") { push("list:\(kind)") }.font(.body.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.borderless)
                }
                .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(columns.indices, id: \.self) { c in
                            VStack(spacing: 0) {
                                ForEach(columns[c].indices, id: \.self) { r in
                                    StoreRow(app: columns[c][r], rank: ranked ? c * 3 + r + 1 : nil, side: 48, compact: true)
                                    if r < columns[c].count - 1 { Divider().padding(.leading, ranked ? 88 : 60) }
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
            .padding(.top, 20)
        }
    }
}

/// One app in a shelf or a list: icon, name, summary, Get. Its page on a tap.
struct StoreRow: View {
    let app: WatchApp
    var rank: Int?
    var side: CGFloat = 48
    /// In a shelf: tighter rows.
    var compact = false

    var body: some View {
        let listing = StoreApps.shared.listing(app.name)
        NavigationLink(value: "store:\(app.name)") {
            HStack(spacing: 12) {
                AppIcon(name: app.name, side: side)
                if let rank {
                    Text("\(rank)").font(.title3.weight(.bold)).monospacedDigit().frame(minWidth: 16)
                }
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

/// A coloured tile a category, two a row, with how many apps it has.
private struct CategoryGrid: View {
    @Environment(\.push) private var push
    @Environment(WatchModel.self) private var watch
    let apps: [WatchApp]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Categories").font(.title2.weight(.bold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                // figOS's faces are in the Watch faces tab
                ForEach(AppCategory.allCases.filter { $0 != .watchFaces || !watch.runsFigos }, id: \.self) { c in
                    let n = apps.filter { StoreApps.shared.listing($0.name)?.catalog.category == c }.count
                    Button { push("list:category:\(c.rawValue)") } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Image(systemName: c.symbol).font(.system(size: 20, weight: .semibold))
                            Spacer(minLength: 6)
                            Text(c.title).font(.subheadline.weight(.bold)).multilineTextAlignment(.leading).lineLimit(2)
                            Text("\(n) apps").font(.caption).opacity(0.8)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                        .padding(12)
                        .background(c.color.gradient, in: .rect(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
    }
}

/// The Watch faces tab on a watch with figOS: the store's figOS apps that draw the face, as the catalog shows faces.
struct FigosFacesView: View {
    @Environment(WatchModel.self) private var watch

    var body: some View {
        let faces = StoreFilter().apply(WatchApp.figosFaces(watch.listedLoader))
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
        .task { if watch.phase == .idle { await watch.check() } }
        .refreshable {
            async let store: () = StoreApps.shared.load(force: true)
            await watch.check()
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

/// See All and a category: every app of one kind, with the filters as chips on top, each a menu with its value.
struct StoreListView: View {
    @Environment(WatchModel.self) private var watch
    /// new, popular, updates, all, category:<id>, companion:<id>
    let kind: String
    private let base: StoreFilter
    @State private var filter: StoreFilter

    init(kind: String) {
        self.kind = kind
        var f = StoreFilter()
        switch kind {
        case "popular": f.sort = .downloads
        case "updates": f.show = .updates
        default:
            if kind.hasPrefix("category:") { f.category = AppCategory(rawValue: String(kind.dropFirst(9))); f.sort = .downloads }
            if kind.hasPrefix("companion:") { f.companion = AppCompanion(rawValue: String(kind.dropFirst(10))); f.sort = .downloads }
        }
        base = f
        _filter = State(initialValue: f)
    }

    var body: some View {
        let all = WatchApp.store(watch.listedLoader, Permissions.shared).filter { StoreApps.shared.listing($0.name) != nil }
        let apps = filter.apply(all)
        List {
            Section {
                chips.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if !apps.isEmpty {
                Section {
                    ForEach(apps) { StoreRow(app: $0) }
                } footer: {
                    Text("\(apps.count) of \(all.count) apps")
                }
            }
        }
        .listSectionSpacing(.compact)
        .overlay {
            if apps.isEmpty, StoreApps.shared.loaded {
                ContentUnavailableView {
                    Label("No apps match", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Clear Filters") { filter = base.category == nil && base.companion == nil ? StoreFilter() : base }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .animation(.default, value: filter)
    }

    private var title: String {
        switch kind {
        case "new": String(localized: "New")
        case "popular": String(localized: "Popular")
        case "updates": String(localized: "Updates")
        default:
            base.category?.title ?? (base.companion == .fmcCompanion ? String(localized: "Works with FMC Companion")
                : base.companion?.title ?? String(localized: "All Apps"))
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                menu(filter.sort.title, symbol: "arrow.up.arrow.down", on: false) {
                    Picker("Sort", selection: $filter.sort) {
                        ForEach(StoreFilter.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                menu(filter.category?.title ?? String(localized: "Category"), on: filter.category != nil) {
                    Picker("Category", selection: $filter.category) {
                        Text("All Categories").tag(AppCategory?.none)
                        ForEach(AppCategory.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag(AppCategory?.some($0)) }
                    }
                }
                menu(filter.show == .all ? String(localized: "Show") : filter.show.title, on: filter.show != .all) {
                    Picker("Show", selection: $filter.show) {
                        ForEach(StoreFilter.Show.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                menu(filter.companion?.title ?? String(localized: "Companion"), on: filter.companion != nil) {
                    Picker("Companion", selection: $filter.companion) {
                        Text("Any").tag(AppCompanion?.none)
                        ForEach(AppCompanion.allCases, id: \.self) { Text($0.title).tag(AppCompanion?.some($0)) }
                    }
                }
                if filter != base {
                    Button { filter = base } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 34, height: 34)
                            .background(Color(.secondarySystemGroupedBackground), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset Filters")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
    }

    /// A chip that opens a menu: its value as the label, in the accent once it narrows the list.
    private func menu(_ text: String, symbol: String? = nil, on: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        Menu { content() } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.caption.weight(.bold)) }
                Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 14).frame(height: 34)
            .foregroundStyle(on ? Color.fmcOnAccent : .primary)
            .background(on ? Color.fmcAccent : Color(.secondarySystemGroupedBackground), in: .capsule)
        }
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
