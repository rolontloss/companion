import MarkdownUI
import SwiftUI
import UniformTypeIdentifiers
import WireKit

// The apps on the watch and what each may use on the phone, laid out like iOS Settings: a list of apps, and per app
// "Allow <app> to access" with a switch per permission (docs/miniapp-rpc.md, "Permissions").

/// An app on the watch, or one that has answers on the phone but is not on the watch now.
struct WatchApp: Identifiable {
    var id: String { name }
    let name: String
    /// nil: not on the watch (or the watch was not read)
    let header: PackageHeader?
    /// figOS has no slots: its apps are numbered in its list's order, so non-nil still means "on the watch".
    let slot: Int?
    /// The name figOS's `app list` gives it.
    var label: String? = nil

    /// The store's name for it, else the package name.
    @MainActor var title: String { StoreApps.shared.listing(name)?.name ?? label ?? name }
    /// A figOS app (WebAssembly, kind 3), on the watch.
    var figos: Bool { header?.kind == kindWasm }

    @MainActor var detail: String {
        // the slot is on the app's page: in a row it is noise
        guard let header, slot != nil else { return String(localized: "Not on the watch") }
        if let update { return String(localized: "Version \(versionText(header.version)) → \(versionText(update.version))") }
        return String(localized: "Version \(versionText(header.version))")
    }

    /// The store's build when it's newer than the one on the watch.
    @MainActor var update: PackageHeader? {
        guard let header, let latest = StoreApps.shared.latest(name), latest.version > header.version else { return nil }
        return latest
    }

    /// Every word of the search is in its name, summary, author or category (its English id too: "game").
    @MainActor func matches(_ query: String) -> Bool {
        let l = StoreApps.shared.listing(name)
        let text = [title, name, l?.summary ?? "", l?.author ?? "", l?.catalog.category.title ?? "", l?.catalog.category.rawValue ?? ""].joined(separator: "\n")
        return query.split(separator: " ").allSatisfy { text.localizedStandardContains($0) }
    }

    /// The apps on the watch, by slot; on figOS its `app list` (id, the version figOS kept with it, its size).
    static func onWatch(_ loader: LoaderState?) -> [WatchApp] {
        guard let loader else { return [] }
        if loader.figos {
            return (loader.figosApps ?? []).enumerated().map { i, a in
                WatchApp(name: a.id, header: PackageHeader(kind: kindWasm, name: a.id, version: a.version, size: UInt32(a.bytes)),
                         slot: i, label: a.name)
            }
        }
        return loader.apps.sorted { $0.key < $1.key }.map { WatchApp(name: $0.value.name, header: $0.value, slot: $0.key) }
    }

    @MainActor static func all(_ loader: LoaderState?, _ perms: Permissions) -> [WatchApp] {
        let installed = onWatch(loader)
        // the other packages with answers are the App Loader's apps
        if loader?.figos == true { return installed }
        let names = Set(installed.map(\.name))
        return installed + perms.packages.filter { !names.contains($0) }.map { WatchApp(name: $0, header: nil, slot: nil) }
    }

    /// Every app in the FMC store, the ones on the watch with their version and slot, then the installed and asked
    /// ones the store doesn't list.
    @MainActor static func store(_ loader: LoaderState?, _ perms: Permissions) -> [WatchApp] {
        let installed = onWatch(loader)
        let store = StoreApps.shared
        // the store's apps for another watch only are left out, unless one is on this watch; figOS takes figOS apps
        // (`device` "figos") and nothing else, and no other watch takes them
        let device = Watch.shared.device
        let figos = loader?.figos == true
        let listed = store.all.filter { l in
            // figOS's faces have the Watch faces tab (figosFaces)
            if figos || l.device == figosDevice { return figos && l.device == figosDevice && !l.figosFace }
            if installed.contains(where: { store.listing($0.name)?.slug == l.slug }) { return true }
            return l.device.isEmpty || l.device == device
        }.map { l in
            if let on = installed.first(where: { store.listing($0.name)?.slug == l.slug }) {
                on
            } else {
                WatchApp(name: l.slug, header: nil, slot: nil)
            }
        }
        return listed + all(loader, perms).filter { store.listing($0.name) == nil }
    }

    /// The store's watch faces for figOS, the ones on the watch with their version. Not by `loader.figos`: the tab
    /// keeps them while the watch is away.
    @MainActor static func figosFaces(_ loader: LoaderState?) -> [WatchApp] {
        let store = StoreApps.shared, installed = onWatch(loader)
        return store.all.filter(\.figosFace).map { l in
            installed.first { store.listing($0.name)?.slug == l.slug } ?? WatchApp(name: l.slug, header: nil, slot: nil)
        }
    }
}

/// The order of the apps on the watch, as package names, kept on the phone per watch; the Installed list shows it.
@MainActor @Observable final class AppOrder {
    static let shared = AppOrder()
    private static let key = "app-order"
    /// The last watch read (its BLE identifier); the order is kept per watch.
    var watch: String? = UserDefaults.standard.string(forKey: "watch") {
        didSet { UserDefaults.standard.set(watch, forKey: "watch") }
    }
    private var byWatch: [String: [String]] = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]

    /// The saved order first, then the apps it doesn't name, by slot.
    func sorted(_ apps: [WatchApp]) -> [WatchApp] {
        let names = byWatch[watch ?? ""] ?? []
        return apps.enumerated().sorted {
            (names.firstIndex(of: $0.element.name) ?? .max, $0.offset) < (names.firstIndex(of: $1.element.name) ?? .max, $1.offset)
        }.map(\.element)
    }

    /// The saved order of the watch read last.
    var names: [String] { byWatch[watch ?? ""] ?? [] }
    /// Changed on the phone and not on the watch yet, per watch, kept across launches: sent on Done, again on the
    /// next read of the watch after a Busy, or with the next App Loader update.
    private var unsentWatches = Set(UserDefaults.standard.stringArray(forKey: "app-order-unsent") ?? []) {
        didSet { UserDefaults.standard.set(Array(unsentWatches), forKey: "app-order-unsent") }
    }
    /// The order last sent to each watch, in its loader.
    private var sentByWatch = UserDefaults.standard.dictionary(forKey: "app-order-sent") as? [String: [String]] ?? [:] {
        didSet { UserDefaults.standard.set(sentByWatch, forKey: "app-order-sent") }
    }
    var unsent: Bool { unsentWatches.contains(watch ?? "") }
    private(set) var sending = false
    /// Why the order isn't on the watch yet; nil once it is.
    private(set) var status: String?

    func set(_ names: [String]) {
        byWatch[watch ?? ""] = names
        UserDefaults.standard.set(byWatch, forKey: Self.key)
        unsentWatches.insert(watch ?? "")
    }

    /// The order in the watch's loader: the one sent last, or the saved one when nothing is waiting.
    private var namesOnWatch: [String] { unsent ? sentByWatch[watch ?? ""] ?? [] : names }

    /// What one loader transfer carries: the watch it is for and the order patched into it, nil when the loader
    /// couldn't take one. Taken when the transfer starts, so a change made while it runs stays unsent.
    struct Shipment {
        let watch: String
        let order: [String]?
    }

    /// The loader package with this order in it (cmf-watch-sdk docs/app-order.md); as it is when it has no table.
    /// Every loader the phone installs goes through here, or an update would put the menu back in slot order; once
    /// it is installed, pass the shipment to `sent`.
    func patched(_ loader: Data) -> (package: Data, shipment: Shipment) {
        let order = names
        guard let package = try? setOrder(loader, names: Array(order.prefix(orderCapacity(loader)))) else {
            return (loader, Shipment(watch: watch ?? "", order: nil))
        }
        return (package, Shipment(watch: watch ?? "", order: order))
    }

    /// A firmware with its own App Loader put it on the watch without the order: it goes again.
    private func lost(_ state: LoaderState?) -> Bool {
        guard let state, let pkg = FirmwareModel.shared.check?.loaderPackage, let store = parseHeader(pkg),
              let ordered = parseHeader(patched(pkg).package) else { return false }
        return state.orderLost(store: store, ordered: ordered)
    }

    /// The loader the watch would have with the order it has now: no update is due just for an unsent order.
    func patchedAsOnWatch(_ loader: Data) -> Data { Self.patched(loader, namesOnWatch) }

    private static func patched(_ loader: Data, _ names: [String]) -> Data {
        (try? setOrder(loader, names: Array(names.prefix(orderCapacity(loader))))) ?? loader
    }

    /// A loader transfer finished: the order it carried is on that watch. It is sent only if it is still the order
    /// saved for that watch; one changed during the transfer, or a loader that took no order, stays unsent.
    func sent(_ shipment: Shipment) {
        guard let order = shipment.order else { return }
        sentByWatch[shipment.watch] = order
        guard byWatch[shipment.watch] ?? [] == order else { return }
        unsentWatches.remove(shipment.watch)
        if shipment.watch == watch ?? "" { status = nil }
    }

    /// The order goes inside the loader: the store's loader with the table patched, installed to slot 0xFF. Every
    /// way it can't go says why in `status`.
    func send(_ watch: Watch) async {
        guard unsent || lost(watch.loader), !sending else { return }
        guard let state = watch.loader else {
            status = String(localized: "Connect the watch to send the order. It stays on this phone until then.")
            return
        }
        guard state.loader != nil else {
            status = String(localized: "The watch has no App Loader yet. Install it under Watch, Firmware; the order goes with it.")
            return
        }
        guard !FirmwareModel.shared.ownLoader else {
            status = String(localized: "figOS brings its own App Loader, which keeps its own order. The order stays on this phone.")
            return
        }
        sending = true
        defer { sending = false }
        let fw = FirmwareModel.shared
        if fw.check?.loaderPackage == nil { await fw.refresh() }
        guard let loader = fw.check?.loaderPackage else {
            status = String(localized: "Couldn't load the App Loader from fmc.tools to send the order. Pull to refresh to try again.")
            return
        }
        // the order rides in the fmc.tools loader: sending it replaces the watch's loader, which is what an update does
        // to an older one, and would remove one installed from a file. Neither happens without the owner's update.
        if let mine = state.loader, let store = parseHeader(loader), mine.size != store.size {
            status = String(localized: "The App Loader on the watch isn't the one on fmc.tools: it is older, or one installed from a file. Update it under Watch, Firmware, and the order goes with it.")
            DevLog.shared.log("app order held: watch loader \(mine.size) B, fmc.tools loader \(store.size) B")
            return
        }
        let order = names, shipment = Shipment(watch: self.watch ?? "", order: order)
        do {
            try await FirmwareModel.install(try setOrder(loader, names: Array(order.prefix(orderCapacity(loader))))) { _ in }
            DevLog.shared.log("app order sent: \(order.joined(separator: ", "))")
            sent(shipment)
            await watch.refresh()
        } catch InstallError.busy {
            // the menu holds the loader while it is open; tried again on the next read of the watch
            status = String(localized: "The Apps menu or an app is open on the watch. The order goes when you're back on the watch face and pull to refresh.")
        } catch OrderError.noTable {
            status = String(localized: "The App Loader on fmc.tools is older than the app order. The order stays on this phone for now.")
        } catch {
            status = String(localized: "Couldn't send the order: \(error.localizedDescription)")
        }
    }
}

/// The coloured rounded square of an iOS Settings row.
struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var side: CGFloat = 29

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(color.gradient, in: .rect(cornerRadius: side * 0.225, style: .continuous))
    }
}

/// The red count before a row's chevron, as on Settings' rows.
struct CountBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .frame(minWidth: 22, minHeight: 22)
                .background(.red, in: .capsule)
        }
    }
}

/// The store's `device` of a figOS app (a kind-3 package).
let figosDevice = "figos"

extension Permissions {
    /// The pending asks of the apps this watch runs: figOS's and the App Loader's each wait for their own firmware.
    func asks(_ watch: Watch) -> [Ask] {
        let on = watch.listedLoader?.figosApps ?? []
        return pending.filter { a in
            (StoreApps.shared.listing(a.package)?.device == figosDevice || on.contains { $0.id == a.package }) == watch.runsFigos
        }
    }
}

/// The header's u32 version as the store's MAJOR.MINOR.PATCH (apps/scripts/store build_number), else the number.
func versionText(_ v: UInt32) -> String { v >= 1024 ? "\(v >> 20).\(v >> 10 & 1023).\(v & 1023)" : "\(v)" }

/// The FMC store's listing of watch apps (fmc.tools `apps`): their names and icons, matched to a package by slug or
/// name. Loaded once per launch.
@MainActor @Observable final class StoreApps {
    static let shared = StoreApps()
    struct Listing {
        let id, slug, name: String
        let icon, package: URL?
        var summary = "", description = "", author = "", version = "", abi = "", source = "", updated = "", created = ""
        /// The one watch it runs on ("watch_pro_2", "watch_3_pro"), "" = every watch (cmf-watch-sdk docs/abi-1.4.md,
        /// "Watch models"; the store reads it from the package)
        var device = ""
        var downloads = 0
        var screenshots: [URL] = []
        /// Its category and companion kind, as the Apps shelf on fmc.tools has them.
        var catalog = AppCatalogEntry(category: .productivityUtilities, companion: .standalone)
        /// A figOS app that draws the watch face: the author's `Category: Watch faces`.
        var figosFace: Bool { device == figosDevice && catalog.category == .watchFaces }
        var page: URL { Account.base.appending(path: "apps/\(id)") }
        /// The download hook: counts the install as a download and redirects to the package.
        var download: URL { Account.base.appending(path: "api/apps/\(id)/download") }
    }
    private(set) var byKey: [String: Listing] = [:]
    /// slug → the store package's header. Its u32 version, not the listing's text: SDK examples don't encode it.
    private(set) var headers: [String: PackageHeader] = [:]
    /// By name, for the All segment.
    private(set) var all: [Listing] = []
    private(set) var loaded = false

    /// Package → its settings page's HTML, for the ones that have one.
    private(set) var settingsPages: [String: String] = [:]

    struct SavedPage: Codable, Hashable {
        let version, crc: UInt32
        let html: String
    }

    private(set) var bundledPages: [String: SavedPage] = [:]
    private let defaults: UserDefaults
    private var pagesKey = ""

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selectWatch(defaults.string(forKey: "watch"))
    }

    func selectWatch(_ id: String?) {
        let key = "app-pages-" + (id ?? "")
        guard key != pagesKey else { return }
        pagesKey = key
        bundledPages = pages(forKey: key)
    }

    private func pages(forKey key: String) -> [String: SavedPage] {
        defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: SavedPage].self, from: $0)
        } ?? [:]
    }

    func savePage(_ page: String?, for name: String, header: PackageHeader? = nil, watchID: String? = nil) {
        // Another watch may have become current while the transfer was in progress.
        let key = watchID.map { "app-pages-" + $0 } ?? pagesKey
        var pages = key == pagesKey ? bundledPages : pages(forKey: key)
        let saved = header.flatMap { h in page.map { SavedPage(version: h.version, crc: h.crc, html: $0) } }
        guard pages[name] != saved else { return }
        pages[name] = saved
        defaults.set(try? JSONEncoder().encode(pages), forKey: key)
        if key == pagesKey { bundledPages = pages }
    }

    // A successful watch read can reveal a removal or a build installed elsewhere.
    func reconcilePages(_ installed: [PackageHeader]) {
        for (name, page) in bundledPages where !installed.contains(where: {
            $0.name == name && $0.version == page.version && $0.crc == page.crc
        }) { savePage(nil, for: name) }
    }

    func page(_ name: String) -> String? { bundledPages[name]?.html ?? settingsPages[name] }

    func storePageNames(_ names: [String]) -> [String] { names.filter { bundledPages[$0] == nil } }

    /// The app's settings page: the one this build carries (a nightly, from the apps commit it was built with), else
    /// GitHub (its 5 min cache aside); offline keeps the one from before. A nightly build also asks for an app the store
    /// hasn't got, by its package name (its folder in the apps repo).
    func loadSettingsPage(_ package: String) async {
        let l = listing(package)
        guard bundledPages[package] == nil, let slug = l?.slug ?? (isNightlyBuild ? package : nil) else { return }
        let figos = l?.device == figosDevice
        if let url = Bundle.main.resourceURL?.appending(path: bundledSettingsPagePath(slug, figos: figos)),
           let page = try? String(contentsOf: url, encoding: .utf8) {
            settingsPages[package] = page
            return
        }
        guard let (data, r) = try? await URLSession.shared.data(from: settingsPageURL(slug, figos: figos, commit: BuildInfo.current.appsCommit))
        else { return }
        switch (r as? HTTPURLResponse)?.statusCode {
        case 200: settingsPages[package] = String(data: data, encoding: .utf8)
        case 404: settingsPages[package] = nil
        default: break
        }
    }

    /// By slug, else by name. A slug always wins and a figOS app never takes a name from another: both have a Calendar,
    /// and the wrong one here is the wrong package installed.
    nonisolated static func index(_ all: [Listing]) -> [String: Listing] {
        var out: [String: Listing] = [:]
        for l in all where l.device == figosDevice { out[l.name.lowercased()] = l }
        for l in all where l.device != figosDevice { out[l.name.lowercased()] = l }
        for l in all { out[l.slug.lowercased()] = l }
        return out
    }

    func listing(_ package: String) -> Listing? { byKey[package.lowercased()] }
    func latest(_ package: String) -> PackageHeader? { listing(package).flatMap { headers[$0.slug] } }

    /// The store's apps, once; `force` (pull to refresh) reads them again.
    func load(force: Bool = false) async {
        guard force || !loaded else { return }
        struct Page: Decodable { var items: [Record] }
        struct Record: Decodable {
            var id, collectionId, slug, name, icon: String
            var package, summary, description, author, version, abi, source, updated, created, device: String?
            var downloads: Int?
            var screenshots: [String]?
        }
        var url = Account.base.appending(path: "api/collections/apps/records")
        url.append(queryItems: [.init(name: "filter", value: "published = true"), .init(name: "perPage", value: "200"),
                                .init(name: "fields", value: "id,collectionId,slug,name,icon,package,summary,description,author,version,abi,source,updated,created,device,downloads,screenshots")])
        // past URLCache: an app hidden or shown in the store shows here on the next refresh
        guard let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)),
              let page = try? JSONDecoder().decode(Page.self, from: data) else { return }
        loaded = true
        var all: [Listing] = []
        for r in page.items {
            // ponytail: SVG icons have no image decoder here, those apps keep the letter tile
            let files = Account.base.appending(path: "api/files/\(r.collectionId)/\(r.id)")
            let icon = r.icon.isEmpty || r.icon.hasSuffix(".svg") ? nil : files.appending(path: r.icon)
            let package = r.package.flatMap { $0.isEmpty ? nil : files.appending(path: $0) }
            let l = Listing(id: r.id, slug: r.slug, name: r.name, icon: icon, package: package, summary: r.summary ?? "",
                            description: r.description ?? "", author: r.author ?? "", version: r.version ?? "",
                            abi: r.abi ?? "", source: r.source ?? "", updated: r.updated ?? "", created: r.created ?? "", device: r.device ?? "",
                            downloads: r.downloads ?? 0,
                            screenshots: (r.screenshots ?? []).map { files.appending(path: $0) },
                            catalog: resolveCatalog(name: r.name, slug: r.slug, summary: r.summary ?? "", description: r.description ?? ""))
            all.append(l)
        }
        all.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        (byKey, self.all) = (Self.index(all), all)
        // ponytail: one 64-byte request per store app, a few dozen at most; a field with the header's u32 on the
        // store record would make this one request
        headers = await withTaskGroup(of: (String, PackageHeader)?.self) { group in
            for l in all {
                guard let url = l.package else { continue }
                group.addTask {
                    var req = URLRequest(url: url)
                    req.setValue("bytes=0-63", forHTTPHeaderField: "Range")
                    guard let (data, _) = try? await URLSession.shared.data(for: req), let h = parseHeader(data) else { return nil }
                    return (l.slug, h)
                }
            }
            var out: [String: PackageHeader] = [:]
            for await case let (slug, h)? in group { out[slug] = h }
            return out
        }
    }
}

/// A watch app's icon: round, as on the watch. Its store icon, or its first letter on grey.
struct AppIcon: View {
    let name: String
    var side: CGFloat = 29

    var body: some View {
        let shape = Circle()
        Group {
            if let url = StoreApps.shared.listing(name)?.icon {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { letter }
            } else {
                letter
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }

    private var letter: some View {
        Text(name.prefix(1).uppercased())
            .font(.system(size: side * 0.5, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(Color(.systemGray2).gradient)
    }
}

/// The Apps tab: the list, and an app's page over it.
struct AppsTab: View {
    @Environment(Router.self) private var router
    /// The Faces tab of a watch with figOS: its faces are apps, with the same pages.
    var faces = false

    var body: some View {
        @Bindable var perms = Permissions.shared
        @Bindable var router = router
        NavigationStack(path: faces ? $router.facesPath : $router.appsPath) {
            Group { if faces { FigosFacesView() } else { AppsView() } }
                .navigationDestination(for: String.self) { value in
                    // "store:<name>" from All: the store page; a bare name: the app's settings
                    // "headers:<name>|<host>": the headers its requests to that host carry
                    // "hostedkey:<name>": speech settings for audio.transcribe
                    if value == "firmware" { FirmwareView() }
                    else if value == "directions" { DirectionsView() }
                    else if value.hasPrefix("store:") { AppView(name: String(value.dropFirst(6)), store: true) }
                    else if value.hasPrefix("hostedkey:") { SpeechSettingsView(package: String(value.dropFirst("hostedkey:".count))) }
                    else if value.hasPrefix("headers:") {
                        let p = value.dropFirst(8).split(separator: "|", maxSplits: 1).map(String.init)
                        HeadersView(package: p[0], host: p.count > 1 ? p[1] : "")
                    } else if value.hasPrefix("settings:") {
                        let name = String(value.dropFirst(9))
                        SettingsPage(package: name, html: StoreApps.shared.page(name) ?? "",
                                     local: StoreApps.shared.bundledPages[name] != nil)
                            .id(StoreApps.shared.page(name))
                            .id(StoreApps.shared.bundledPages[name])
                            .ignoresSafeArea(.container, edges: .bottom)
                            .navigationTitle("Settings")
                            .navigationBarTitleDisplayMode(.inline)
                    } else { AppView(name: value) }
                }
        }
        .environment(\.push) { value in
            if faces { router.facesPath.append(value) } else { router.appsPath.append(value) }
        }
        // the ask notification: that app's page
        .onChange(of: perms.open, initial: true) { _, name in
            guard let name, !faces else { return }
            router.appsPath = [name]
            perms.open = nil
        }
    }
}

/// Store installs and updates: the package over K into the app's own slot, else the first free one.
@MainActor @Observable final class AppUpdates {
    static let shared = AppUpdates()
    /// name → 0…1 while installing
    private(set) var progress: [String: Double] = [:] {
        didSet { for (name, activity) in activities { if let p = progress[name], p > 0 { activity.update(p, step: String(localized: "Sending")) } } }
    }
    /// The Live Activity of each install under way.
    @ObservationIgnored private var activities: [String: InstallActivity] = [:]
    /// What went wrong, as the alert says it; `retry`: the store app Try Again installs again.
    struct Failure { var title: String, message: String, retry: String? = nil }
    var error: Failure?

    /// The package name of the .wp2app being installed from a file, for the Apps toolbar's progress.
    private(set) var fromFile: String?
    /// Update All under way: the apps still to go.
    private(set) var queued: [String] = []

    func update(_ name: String, _ watch: Watch) async {
        guard let listing = StoreApps.shared.listing(name), listing.package != nil else { return }
        await install(name, title: listing.name, slug: listing.slug, watch) {
            try await URLSession.shared.data(from: listing.download).0
        }
    }

    /// One after another: replies carry no request id, so installs can't overlap. Stops at the first failure.
    func updateAll(_ names: [String], _ watch: Watch) async {
        guard queued.isEmpty else { return }
        queued = names
        defer { queued = [] }
        for name in names {
            await update(name, watch)
            queued.removeAll { $0 == name }
            if error != nil { return }
        }
    }

    func readFile(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        // 128 KiB image, relocations, 16 icons and a 256 KiB page fit well within 1 MiB.
        let limit = 1 << 20
        var data = Data()
        do {
            while let chunk = try file.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
                if data.count > limit { return nil }
            }
            return data
        } catch { return nil }
    }

    /// A file installs into its own slot, else the first free one. A loader goes to slot 0xFF.
    func installFile(_ url: URL, _ watch: Watch) async {
        guard let data = readFile(url), let file = splitSettings(data), let name = parseHeader(file.package)?.name else {
            error = Failure(title: String(localized: "Not a watch app"),
                            message: String(localized: "That file isn't a watch app package (.wp2app)."))
            return
        }
        fromFile = name
        defer { fromFile = nil }
        await install(name, title: name, slug: nil, watch, page: file.page) { file.package }
    }

    /// A package the phone made itself (Ringtone's, with the owner's sound in it): installs as a store package does.
    /// false when it didn't, with `error` saying why.
    func installPackage(_ package: Data, name: String, title: String, _ watch: Watch) async -> Bool {
        await install(name, title: title, slug: nil, watch) { package }
    }

    /// `installNow`, shown as a Live Activity while it runs.
    @discardableResult
    private func install(_ name: String, title: String, slug: String?, _ watch: Watch, page: String? = nil,
                         fetch: () async throws -> Data) async -> Bool {
        guard progress[name] == nil, activities[name] == nil else { return false }
        activities[name] = InstallActivity.start(title: title, firmware: false, step: String(localized: "Connecting"))
        let installed = await installNow(name, title: title, slug: slug, watch, page: page, fetch: fetch)
        AccessibilityNotification.Announcement(installed ? String(localized: "\(title) installed") : String(localized: "\(title) not installed")).post()
        activities.removeValue(forKey: name)?.end(installed, step: installed ? String(localized: "Installed") : String(localized: "Not installed"))
        return installed
    }

    private func installNow(_ name: String, title: String, slug: String?, _ watch: Watch, page: String? = nil,
                            fetch: () async throws -> Data) async -> Bool {
        guard progress[name] == nil else { return false }
        progress[name] = 0
        defer { progress[name] = nil }
        let failed = String(localized: "Couldn't install \(title)")
        let retry = slug == nil ? nil : name
        // Get before the watch was read (from the Store, say): connect first, as Connect on the Watch tab does
        if watch.loader == nil { await watch.refresh() }
        guard let loader = watch.loader, let watchID = watch.listedWatchID else {
            if case .checked = watch.phase {
                error = Failure(title: failed, message: String(localized: "Apps need the patched firmware on the watch. Install it on the Firmware page first."))
            } else {
                error = Failure(title: failed, message: String(localized: "Couldn't connect to the watch. Keep it next to the phone, then try again."), retry: retry)
            }
            return false
        }
        do {
            let pkg = try await fetch()
            // figOS takes figOS apps (kind 3) only, and only figOS takes them
            let figosApp = parseHeader(pkg)?.kind == kindWasm
            if loader.figos {
                guard figosApp else {
                    error = Failure(title: failed, message: String(localized: "Your watch runs figOS, which takes figOS apps only. \(title) is an app for the App Loader."))
                    return false
                }
                let id = try await FirmwareModel.installFigos(pkg) { p in Task { @MainActor in self.progress[name] = p } }
                DevLog.shared.log("\(id) installed on figOS")
                if let slug { Analytics.track("app_installed", ["app": slug]) }
                await watch.refresh()
                return true
            }
            guard !figosApp else {
                error = Failure(title: failed, message: String(localized: "\(title) needs the figOS firmware on the watch."))
                return false
            }
            // as wp2apps install and the loader: an app for another watch only doesn't go on this one
            guard packageDevices(pkg).contains(watch.device) else {
                error = Failure(title: failed, message: String(localized: "\(title) is made for another watch model and can't run on this one."))
                return false
            }
            try await FirmwareModel.install(pkg, expectedWatch: watchID) { p in Task { @MainActor in self.progress[name] = p } }
            if let header = parseHeader(pkg), header.kind == 0 {
                StoreApps.shared.savePage(page, for: header.name, header: header, watchID: watchID.uuidString)
            }
            DevLog.shared.log("\(name) installed")
            if let slug { Analytics.track("app_installed", ["app": slug]) }
            await watch.refresh()
            return true
        } catch InstallError.busy {
            error = Failure(title: failed, message: String(localized: "\(title) or the Apps menu is open on the watch. Go back to the watch face, then try again."), retry: retry)
        } catch InstallError.noFreeSlot(let slots) {
            error = Failure(title: failed, message: String(localized: "All \(slots) app slots on the watch are taken. Delete an app you don't use, then try again."))
        } catch FigosError.notInstalled(let why) {
            error = Failure(title: failed, message: String(localized: "figOS didn't install it: \(why)"), retry: retry)
            await watch.refresh()
        } catch FigosError.refused(let why) {
            error = Failure(title: failed, message: String(localized: "figOS refused it: \(why)"), retry: retry)
        } catch WireError.timeout where watch.loader?.figos == true {
            // after END the stub has the package: figOS installs it, but its word didn't reach the phone in time
            error = Failure(title: failed, message: String(localized: "figOS didn't say whether \(title) installed. Pull to refresh to see the apps on the watch."))
            await watch.refresh()
        } catch {
            self.error = Failure(title: failed, message: error.localizedDescription, retry: retry)
        }
        return false
    }
}

extension AppUpdates {
    func remove(_ target: AppRemoval, _ watch: Watch) async {
        let name = target.app.name
        guard progress[name] == nil else { return }
        let title = target.app.title
        let failed = String(localized: "Couldn't delete \(title)")
        progress[name] = 0
        defer { progress[name] = nil }
        do {
            try await FirmwareModel.remove(target)
            DevLog.shared.log("\(name) removed from the watch")
            Analytics.track("app_removed", ["app": name])
            // as iOS does on uninstall: a reinstall asks again
            Permissions.shared.reset(name)
            StoreApps.shared.savePage(nil, for: name, watchID: target.watchID?.uuidString)
            PhoneServices.storage.clear(name) // its data on the phone goes with it; Reset permissions keeps it
            await watch.refresh()
        } catch InstallError.busy {
            // the stub answers BUSY to removing a page's app even behind the face (cmf-watch-sdk docs/app-guide.md)
            error = Failure(title: failed, message: String(localized: "\(title) is running on the watch. If it is a page next to the watch face, remove the page first: on the watch, long press \(title) in Apps → Remove page. Else go back to the watch face. Then try again."))
        } catch FigosError.notRemoved(let why) {
            error = Failure(title: failed, message: String(localized: "figOS didn't remove it: \(why)"))
        } catch FigosError.refused(let why) {
            error = Failure(title: failed, message: String(localized: "figOS refused it: \(why)"))
        } catch {
            self.error = Failure(title: failed, message: error.localizedDescription)
        }
    }
}

/// The App Store's button: Get, Update or Installed, and the progress while it installs.
struct GetButton: View {
    @Environment(Watch.self) private var watch
    let app: WatchApp
    var large = false

    var body: some View {
        let width: CGFloat = large ? 84 : 72
        // queued by Update All: an empty ring till its turn
        if let p = AppUpdates.shared.progress[app.name] ?? (AppUpdates.shared.queued.contains(app.name) ? 0 : nil) {
            ProgressRing(value: p).frame(width: 28, height: 28).frame(width: width)
        } else if app.slot != nil, app.update == nil {
            Text("Installed").font(large ? .subheadline.weight(.semibold) : .footnote.weight(.semibold))
                .foregroundStyle(.secondary).frame(minWidth: width)
        } else {
            Button { Task { await AppUpdates.shared.update(app.name, watch) } } label: {
                Text(app.slot == nil ? "Get" : "Update").fontWeight(.bold).frame(minWidth: width - 24)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(large ? .regular : .small)
            // not read yet is fine: the install connects first
            .disabled(StoreApps.shared.listing(app.name)?.package == nil)
        }
    }
}

struct AppsView: View {
    @Environment(Watch.self) private var watch
    @Environment(\.push) private var push
    private var perms = Permissions.shared
    @State private var showAll = AppsDemo.store
    @State private var editMode = EditMode.inactive
    @State private var picking = false
    @State private var previewing = false
    @State private var preview: String?
    @State private var query = ""
    @State private var filter = StoreFilter()
    /// the app a swipe asked to delete, till the dialog answers
    @State private var deleting: AppRemoval?
    @State private var topOriginY: CGFloat?
    @State private var showBackToTop = false

    var body: some View {
        // Installed is the watch's list: nothing until it is read, not the apps that only asked for something
        let loader = watch.listedLoader
        let all = showAll ? WatchApp.store(loader, perms) : loader == nil ? [] : WatchApp.all(loader, perms).filter { $0.slot != nil }
        let apps = all.filter { $0.matches(query) }
        // first load: placeholder rows; a refresh keeps the rows it has
        let loading = all.isEmpty && (showAll ? !StoreApps.shared.loaded : watch.isChecking)
        // the Store goes edge to edge: an inset grouped List clips its rows to the inset
        let storefront = showAll && !loading
        GeometryReader { outer in
            ScrollViewReader { proxy in
                List {
                    Section {
                        Picker("Show", selection: $showAll) {
                            Text("Installed").tag(false)
                            Text("Store").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, storefront ? 20 : 0)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .background {
                            GeometryReader { geo in
                                let minY = geo.frame(in: .named("appsList")).minY
                                Color.clear
                                    .onAppear { if topOriginY == nil { topOriginY = minY } }
                                    .onChange(of: minY) { _, newY in
                                        if topOriginY == nil { topOriginY = newY }
                                        if let origin = topOriginY {
                                            showBackToTop = (origin - newY) > outer.size.height * 0.5
                                        }
                                    }
                            }
                        }
                    }
                    .id("top")
                    if loading {
                        placeholders
                    } else if showAll {
                        if !all.isEmpty { StoreHome(apps: all, query: query, filter: $filter) }
                    } else {
                        if query.isEmpty, !editMode.isEditing { hero(loader, all) }
                        if !editMode.isEditing { requests }
                        installed(apps, every: all)
                    }
                }
                .coordinateSpace(name: "appsList")
                .contentMargins(.horizontal, storefront ? 0 : nil, for: .scrollContent)
                .listSectionSpacing(storefront ? .custom(0) : .default)
                .overlay {
                    if showAll, all.isEmpty, !loading {
                        ContentUnavailableView("No apps", systemImage: "square.grid.2x2", description: Text("Couldn't load the FMC store."))
                    } else if !showAll, !query.isEmpty, apps.isEmpty, !loading {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showAll, showBackToTop {
                        Button {
                            withAnimation { proxy.scrollTo("top", anchor: .top) }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(Color.fmcAccent)
                                .frame(width: 53, height: 53)
                                .background(Color(.systemGray5), in: .circle)
                                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                        }
                        .accessibilityLabel("Back to top")
                        .padding(.trailing, 20)
                        .padding(.bottom, 16)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: showBackToTop)
            }
        }
        .navigationTitle("Apps")
        // always in sight: iOS hides it above the list until a pull
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: showAll ? Text("Search the Store") : Text("Search"))
        .toolbar {
            // a .wp2app from Files, for app developers: no store, no computer link to the watch
            if !showAll, !editMode.isEditing {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if let file = AppUpdates.shared.fromFile {
                        ProgressRing(value: AppUpdates.shared.progress[file]).frame(width: 24, height: 24)
                    } else {
                        Menu {
                            if loader != nil {
                                Button("Install from File") { previewing = false; picking = true }
                            }
                            if loader == nil {
                                ForEach(StoreApps.shared.bundledPages.keys.sorted(), id: \.self) { name in
                                    Button { push("settings:\(name)") } label: { Label(name, systemImage: "gearshape") }
                                }
                            }
                            Button("Preview Settings") { previewing = true; picking = true }
                        } label: { Label("Install from File", systemImage: "plus") }
                    }
                    Button {
                        Task { await watch.refresh() }
                    } label: {
                        if watch.isChecking {
                            ProgressView()
                        } else {
                            Label("Sync from Watch", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(watch.isChecking || watch.installing || !AppUpdates.shared.progress.isEmpty || !AppUpdates.shared.queued.isEmpty)
                }
            }
            // the order rides in the App Loader, which figOS doesn't have
            if !showAll, all.count > 1, loader?.figos != true { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            if !previewing { Task { await AppUpdates.shared.installFile(url, watch) }; return }
            if let data = AppUpdates.shared.readFile(url), let page = splitSettings(data)?.page {
                preview = page
            } else {
                AppUpdates.shared.error = .init(title: String(localized: "Preview Settings"),
                                                message: String(localized: "Choose an app package with a bundled settings page."))
            }
        }
        .sheet(isPresented: Binding { preview != nil } set: { if !$0 { preview = nil } }) {
            NavigationStack {
                SettingsPage(package: "", html: preview ?? "", local: true, preview: true)
                    .navigationTitle("Preview Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { preview = nil } }
            }
        }
        .confirmationDialog("Delete \(deleting?.app.title ?? "") from the watch?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            titleVisibility: .visible, presenting: deleting) { target in
            Button("Delete", role: .destructive) {
                Task { await AppUpdates.shared.remove(target, watch) }
            }
        } message: { _ in Text("Its data on the watch goes too.") }
        .environment(\.editMode, $editMode)
        .onChange(of: showAll) {
            editMode = .inactive
            if !showAll { showBackToTop = false }
        }
        .onChange(of: editMode.isEditing) { _, editing in
            if !editing { Task { await AppOrder.shared.send(watch) } }
        }
        .task { await StoreApps.shared.load() }
        // which of the installed apps have a settings page: their rows get the gear
        .task(id: StoreApps.shared.loaded ? StoreApps.shared.storePageNames(WatchApp.onWatch(loader).map(\.name)) : []) {
            await withTaskGroup(of: Void.self) { group in
                guard StoreApps.shared.loaded else { return }
                for app in WatchApp.onWatch(watch.listedLoader) {
                    group.addTask { await StoreApps.shared.loadSettingsPage(app.name) }
                }
            }
        }
        // the list of installed apps is the watch's: read it here too, not only from Connect on the Watch tab
        .task { if watch.phase == .idle { await watch.refresh() } }
        .refreshable {
            async let store: () = StoreApps.shared.load(force: true)
            await watch.refresh()
            await store
        }
    }

    private var placeholders: some View {
        Section {
            ForEach(0..<6, id: \.self) { _ in
                HStack(spacing: 12) {
                    Circle().fill(Color(.systemGray5)).frame(width: 29, height: 29)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: "Placeholder name")
                        Text(verbatim: "Version 1.0").font(.footnote)
                    }
                }
                .redacted(reason: .placeholder)
            }
        }
    }

    // MARK: The top of Installed: the watch, as on the Firmware page

    @ViewBuilder private func hero(_ loader: LoaderState?, _ apps: [WatchApp]) -> some View {
        let updates = apps.filter { $0.update != nil }
        Section {
            VStack(spacing: 14) {
                WatchFrame(side: 96) { screen(loader, apps) }
                    .padding(.vertical, 22)
                VStack(spacing: 4) {
                    Text(heroTitle(loader, apps)).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    if let s = heroSubtitle(loader, apps) {
                        Text(s).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                // figOS has no slots
                if let loader, !loader.figos {
                    SlotBar(used: loader.apps.count, total: loader.slots).padding(.top, 2)
                }
                Group {
                    if case .checked(nil) = watch.phase {
                        NavigationLink(value: "firmware") { Text("Open Firmware") }.buttonStyle(.primary)
                    } else if loader == nil {
                        Button { Task { await watch.refresh() } } label: {
                            if watch.isChecking { ProgressView().tint(Color.fmcOnAccent) } else { Text("Connect") }
                        }
                        .buttonStyle(.primary)
                        .disabled(watch.isChecking)
                    } else if updates.count > 1 {
                        Button("Update All (\(updates.count))") {
                            Task { await AppUpdates.shared.updateAll(updates.map(\.name), watch) }
                        }
                        .buttonStyle(.primary)
                        .disabled(!AppUpdates.shared.queued.isEmpty || !AppUpdates.shared.progress.isEmpty)
                    }
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 4, trailing: 20))
    }

    /// The watch's screen: its apps as the Apps menu shows them, else what keeps them from showing.
    @ViewBuilder private func screen(_ loader: LoaderState?, _ apps: [WatchApp]) -> some View {
        if loader != nil, !apps.isEmpty {
            let icons = AppOrder.shared.sorted(apps).prefix(7).map(\.name)
            // 2-3-2 rows fill the round screen
            // prefix/dropFirst, not ranges: 2..<min(5, n) traps when n is 1 or 4
            let rows = [Array(icons.prefix(2)), Array(icons.dropFirst(2).prefix(3)), Array(icons.dropFirst(5).prefix(2))].filter { !$0.isEmpty }
            VStack(spacing: 4) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(spacing: 4) { ForEach(rows[i], id: \.self) { AppIcon(name: $0, side: 22) } }
                }
            }
        } else {
            ZStack {
                Color.black
                if watch.isChecking { ProgressView().tint(.white).controlSize(.large) }
                else {
                    Image(systemName: loader != nil ? "square.grid.3x3" : connected ? "arrow.down" : "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(connected && loader == nil ? Color.fmcAccent : .white.opacity(0.6))
                }
            }
        }
    }

    private var connected: Bool { if case .checked = watch.phase { true } else { false } }

    private func heroTitle(_ loader: LoaderState?, _ apps: [WatchApp]) -> String {
        if watch.isChecking, loader == nil { return String(localized: "Connecting to the watch") }
        if case .checked(nil) = watch.phase { return String(localized: "Stock firmware") }
        guard loader != nil else { return String(localized: "Not connected") }
        if apps.isEmpty { return String(localized: "No apps yet") }
        let updates = apps.filter { $0.update != nil }.count
        return updates > 0 ? String(localized: "\(updates) updates available") : String(localized: "\(apps.count) apps on the watch")
    }

    private func heroSubtitle(_ loader: LoaderState?, _ apps: [WatchApp]) -> String? {
        if watch.isChecking, loader == nil { return nil }
        switch watch.phase {
        case .checked(nil): return String(localized: "Apps need the patched firmware on the watch.")
        case .failed(let message) where loader == nil: return message
        default: break
        }
        guard let loader else { return String(localized: "Connect to see the apps on the watch and install new ones.") }
        if loader.figos {
            return loader.figosApps == nil ? String(localized: "figOS didn't list its apps. Pull to refresh to try again.")
                : String(localized: "figOS apps from the Store install over Bluetooth.")
        }
        if apps.isEmpty { return String(localized: "Find one in the Store.") }
        let free = loader.slots - loader.apps.count
        return free == 0 ? String(localized: "All \(loader.slots) slots are taken. Delete an app to make room.")
            : String(localized: "\(free) of \(loader.slots) slots free")
    }

    // MARK: What the apps asked for and nobody answered yet

    @ViewBuilder private var requests: some View {
        let asks = perms.asks(watch)
        if !asks.isEmpty {
            Section {
                ForEach(asks, id: \.self) { ask in
                    let title = StoreApps.shared.listing(ask.package)?.name ?? ask.package
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            AppIcon(name: ask.package)
                            Text("\(title) wants \(Permissions.label(ask.cap))").font(.subheadline.weight(.medium))
                        }
                        HStack(spacing: 10) {
                            Button("Don't Allow") { perms.set(ask.package, ask.cap, false) }
                                .buttonStyle(.bordered).tint(.secondary).foregroundStyle(.primary)
                            Button("Allow") { perms.set(ask.package, ask.cap, true) }
                                .buttonStyle(.borderedProminent).foregroundStyle(Color.fmcOnAccent)
                        }
                        .buttonBorderShape(.capsule).fontWeight(.semibold)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Waiting for your answer")
            } footer: {
                Text("Change it later on the app's page.")
            }
        }
    }

    // MARK: The lists

    /// `apps`: the installed apps a search shows; `every`: all of them, for the order.
    @ViewBuilder private func installed(_ apps: [WatchApp], every: [WatchApp]) -> some View {
        let on = AppOrder.shared.sorted(apps.filter { $0.slot != nil })
        let updates = on.filter { $0.update != nil }, current = on.filter { $0.update == nil }
        if !editMode.isEditing, AppOrder.shared.sending || AppOrder.shared.status != nil {
            // the order's state, wherever the lists below are
            Section {
                if AppOrder.shared.sending {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Sending the order to the watch").foregroundStyle(.secondary)
                    }
                } else if let s = AppOrder.shared.status {
                    Label(s, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
            } header: {
                Text("App order")
            }
        }
        if editMode.isEditing {
            // one list while editing: the order is of every app on the watch; a search shows some of them, and a
            // drag moves those among their own places
            Section {
                ForEach(on) { row($0) }
                    .onMove { from, to in
                        let all = AppOrder.shared.sorted(every.filter { $0.slot != nil }).map(\.name)
                        AppOrder.shared.set(reorder(all, shown: on.map(\.name), from: from, to: to))
                    }
            } footer: {
                Text("Drag to set the order of the Apps menu on the watch. It goes to the watch inside the App Loader (about 54 KB) when you tap Done.")
            }
        } else if !updates.isEmpty {
            Section {
                ForEach(updates) { row($0) }
            } header: {
                Text("Updates")
            } footer: {
                Text("Updates install over Bluetooth. Keep the app closed on the watch meanwhile.")
            }
        }
        if !editMode.isEditing, !current.isEmpty {
            Section {
                ForEach(current) { row($0) }
            } header: {
                Text("On the watch")
            } footer: {
                if watch.listedLoader?.figos == true { Text("Swipe left to delete.") }
                else if on.count > 1 { Text("Swipe left to delete. Edit sets the order of the Apps menu.") }
            }
        }
    }

    private func row(_ app: WatchApp) -> some View {
        let target = AppRemoval(app: app, watchID: watch.listedWatchID)
        return NavigationLink(value: app.name) {
            HStack(spacing: 12) {
                AppIcon(name: app.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.title)
                    Text(app.detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                CountBadge(count: perms.pendingCount(app.name))
                if app.update != nil { GetButton(app: app) }
                if !editMode.isEditing, StoreApps.shared.page(app.name) != nil {
                    Button { push("settings:\(app.name)") } label: {
                        Image(systemName: "gearshape").font(.title3).foregroundStyle(Color.secondary)
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Settings")
                    .padding(-6) // a full tap target without a taller row
                }
            }
        }
        .swipeActions {
            if app.slot != nil {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = target }
            }
        }
    }
}

/// The watch's app slots, one tick each: taken in the accent, free ones faint.
struct SlotBar: View {
    let used: Int, total: Int

    var body: some View {
        Group {
            if total > 32 {
                // 128 ticks don't fit: one bar, filled by the share of slots taken
                Capsule().fill(Color.secondary.opacity(0.2)).frame(height: 6)
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(Color.fmcAccent)
                                .frame(width: g.size.width * CGFloat(min(used, total)) / CGFloat(max(total, 1)))
                        }
                    }
            } else {
                HStack(spacing: 3) {
                    ForEach(0..<total, id: \.self) { i in
                        Capsule().fill(i < used ? Color.fmcAccent : Color.secondary.opacity(0.2)).frame(height: 6)
                    }
                }
            }
        }
        .frame(maxWidth: 260)
        .accessibilityElement()
        .accessibilityLabel("App slots")
        .accessibilityValue("\(used) of \(total)")
    }
}

struct AppView: View {
    @Environment(Watch.self) private var watch
    let name: String
    private var perms = Permissions.shared
    private let services = PhoneServices.shared
    @State private var resetting = false
    @State private var deleting: AppRemoval?
    /// The store page (from All): description, screenshots, Get. Else the app's settings: permissions, Update, Delete.
    let store: Bool

    init(name: String, store: Bool = false) { self.name = name; self.store = store }

    var body: some View {
        let app = WatchApp.all(watch.listedLoader, perms).first { $0.name == name } ?? WatchApp(name: name, header: nil, slot: nil)
        let requested = perms.caps(name)
        let caps = requested.filter { $0 != "hosted" }
        let listing = StoreApps.shared.listing(name)
        List {
            if store, let listing { storeSections(app, listing) } else { settingsSections(app, caps, listing) }
        }
        .navigationTitle(app.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store, let listing {
                ToolbarItem(placement: .topBarTrailing) {
                    Link(destination: listing.page) { Image(systemName: "safari") }.accessibilityLabel("Open on fmc.tools")
                }
            }
        }
        .task(id: StoreApps.shared.bundledPages[name] == nil) {
            await StoreApps.shared.load()
            if !store { await StoreApps.shared.loadSettingsPage(name) }
        }
    }

    @ViewBuilder private func storeSections(_ app: WatchApp, _ listing: StoreApps.Listing) -> some View {
            // the App Store's header: icon, name, summary, the button, the facts. A section header, not a row: rows
            // clip to the section's rounded corners, a header spans the screen
            Section {} header: {
                VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    AppIcon(name: name, side: 108)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.title).font(.title2.weight(.bold)).lineLimit(2)
                        if !listing.summary.isEmpty {
                            Text(listing.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Spacer(minLength: 8)
                        GetButton(app: app, large: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
                }
                InfoStrip(app: app, listing: listing).padding(.horizontal, -20)
                }
                .textCase(nil)
                .foregroundStyle(.primary)
                .padding(.top, 8)
            }
                if !listing.screenshots.isEmpty {
                    Section {} header: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Preview").font(.title3.weight(.bold)).foregroundStyle(.primary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(listing.screenshots, id: \.self) { url in
                                        AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color(.systemGray5) }
                                            .frame(width: 180, height: 180).clipShape(.circle)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                            .padding(.horizontal, -20)
                        }
                        .textCase(nil)
                    }
                }
                if !listing.description.isEmpty {
                    Section("Description") {
                        Markdown(listing.description).textSelection(.enabled).padding(.vertical, 4)
                    }
                }
                Section("Information") {
                    LabeledContent("Category", value: listing.catalog.category.title)
                    LabeledContent("Companion", value: listing.catalog.companion.title)
                    // Vela Nav's companion on Android is Vela; on iPhone this app's Directions tab drives it
                    if name == Navigator.package {
                        LabeledContent("On iPhone", value: String(localized: "Directions tab"))
                    } else if let url = listing.catalog.companionURL.flatMap(URL.init(string:)) {
                        Link(destination: url) { LabeledContent("Get the Companion") { Image(systemName: "arrow.up.right.square") } }
                    }
                    if !listing.author.isEmpty { LabeledContent("Developer", value: listing.author) }
                    if !listing.version.isEmpty { LabeledContent("Version", value: listing.version) }
                    if let h = app.header, let slot = app.slot {
                        LabeledContent("On the watch", value: app.figos ? versionText(h.version) : "\(versionText(h.version)) · slot \(slot)")
                    }
                    if listing.device == figosDevice {
                        LabeledContent("Requirements", value: String(localized: "Needs the figOS firmware"))
                    } else {
                        LabeledContent("Requirements", value: String(localized: "Needs the patched firmware and the App Loader"))
                        if !listing.abi.isEmpty { LabeledContent("Loader ABI", value: listing.abi) }
                    }
                    if let url = URL(string: listing.source), !listing.source.isEmpty {
                        Link(destination: url) { LabeledContent("Source code") { Image(systemName: "arrow.up.right.square") } }
                    }
                }
    }

    @ViewBuilder private func settingsSections(_ app: WatchApp, _ caps: [String], _ listing: StoreApps.Listing?) -> some View {
            Section {
                VStack(spacing: 10) {
                    AppIcon(name: name, side: 72)
                    VStack(spacing: 2) {
                        Text(app.title).font(.title2.weight(.bold))
                        Text(app.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let new = app.update {
                        Group {
                            if let p = AppUpdates.shared.progress[name] {
                                ProgressRing(value: p).frame(width: 32, height: 32).frame(height: 50)
                            } else {
                                Button("Update to \(versionText(new.version))") { Task { await AppUpdates.shared.update(name, watch) } }
                                    .buttonStyle(.primary)
                            }
                        }
                        .padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            if listing != nil {
                Section { NavigationLink("View in the Store", value: "store:\(name)") }
            }
            // Vela Nav's turns come from the phone's Directions
            if name == Navigator.package {
                Section {
                    NavigationLink(value: "directions") {
                        Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                    }
                } footer: {
                    Text("Search a place and start: each turn shows on the watch.")
                }
            }
            let settings = PhoneServices.storage.settings(name)
            if StoreApps.shared.page(name) != nil {
                Section { NavigationLink("Settings", value: "settings:\(name)") }
            } else if !settings.isEmpty {
                Section {
                    ForEach(settings, id: \.self) { SettingField(package: name, key: $0) }
                } header: {
                    Text("Settings")
                } footer: {
                    Text("\(app.title) reads these from your phone. They go to the watch over Bluetooth, so a password or token goes in Headers instead.")
                }
            }
            let jobs = Jobs.shared.of(name)
            let card = name == weatherPackage ? Jobs.shared.outcome(name, "card") : nil
            if !jobs.isEmpty || card != nil {
                Section {
                    ForEach(jobs, id: \.id) { j in
                        Toggle(isOn: Binding(get: { j.on }, set: { Jobs.shared.setOn(name, j.id, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Jobs.label(j))
                                Text(Jobs.shared.status(name, j)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let card {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Widget card, every hour")
                            Text(Jobs.line(card)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Background refresh")
                } footer: {
                    Text("\(app.title) asked the phone to fetch these on its own, for its widget or page on the watch. They run while the phone is connected to the watch.")
                }
            }
            if caps.isEmpty {
                Section {
                    Text("\(app.title) hasn't asked for anything on your phone.").foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(caps, id: \.self) { cap in
                        Toggle(isOn: Binding(get: { perms.grants(name)[cap] == true },
                                             set: { perms.set(name, cap, $0) })) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: Self.symbol(cap), color: Self.color(cap))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Self.title(cap))
                                    if let note = note(cap) {
                                        Text(note).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if cap.hasPrefix("http:") {
                            let host = String(cap.dropFirst(5))
                            NavigationLink(value: "headers:\(name)|\(host)") {
                                LabeledContent("Headers") {
                                    let n = perms.headers(name, host).count
                                    Text(n == 0 ? String(localized: "None") : "\(n)")
                                }
                                .padding(.leading, 41)
                            }
                        }
                        if cap == "transcription" && perms.grants(name)[cap] == true {
                            NavigationLink(value: "hostedkey:\(name)") {
                                LabeledContent("Speech settings") {
                                    if perms.grants(name)["hosted"] == true && perms.endpoint(name) != nil {
                                        Text(perms.transcriberOrder(name) == .hostedFirst ? "Cloud first" : "Phone first")
                                    } else {
                                        Text("Offline only")
                                    }
                                }
                                .padding(.leading, 41)
                            }
                        }
                    }
                    if caps.contains("calendar") || caps.contains("notifications") || caps.contains("home") {
                        Toggle(isOn: Binding(get: { perms.showText(name) }, set: { perms.setShowText(name, $0) })) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "text.bubble.fill", color: .gray)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Show text on the watch")
                                    Text("Calendar titles, notification text and Home names").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Allow \(app.title) to access")
                } footer: {
                    if caps.contains(where: { perms.grants(name)[$0] == true && !services.osAllowed($0) }) {
                        Text("Some of these are off for FMC Companion in iOS Settings. [Open Settings](app-settings:)\n")
                    }
                    Text("Anyone nearby with a Bluetooth scanner could read what goes to the watch, location included (rounded to about 10 km).")
                }
                Section {
                    Button("Reset permissions", role: .destructive) { resetting = true }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .confirmationDialog("Reset permissions for \(name)?", isPresented: $resetting, titleVisibility: .visible) {
                            Button("Reset", role: .destructive) { perms.reset(name) }
                        }
                } footer: {
                    Text("\(app.title) asks again the next time it needs something.")
                }
            }
            if caps.contains("documents") {
                Section { DocumentFolderSection(package: name) }
            }
            if let h = app.header, let slot = app.slot {
                Section("Information") {
                    LabeledContent("Version", value: versionText(h.version))
                    if let author = listing?.author, !author.isEmpty { LabeledContent("Developer", value: author) }
                    if app.figos { LabeledContent("Size", value: Int64(h.size).formatted(.byteCount(style: .file))) }
                    else { LabeledContent("Slot", value: "\(slot)") }
                }
                // last, as in iOS Settings: the one thing here that can't be undone
                Section {
                    let target = AppRemoval(app: app, watchID: watch.listedWatchID)
                    Button("Delete from the Watch", role: .destructive) { deleting = target }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .confirmationDialog("Delete \(app.title) from the watch?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                                            titleVisibility: .visible, presenting: deleting) { target in
                            Button("Delete", role: .destructive) {
                                Task { await AppUpdates.shared.remove(target, watch) }
                            }
                        } message: { _ in Text("Its data on the watch goes too.") }
                        .disabled(AppUpdates.shared.progress[name] != nil)
                } footer: {
                    Text("Removes \(app.title) and its data from the watch, and forgets its permissions.")
                }
            }
    }

    private func note(_ cap: String) -> String? {
        if perms.isPending(name, cap) { return String(localized: "Waiting for your answer") }
        if cap == "notifications", !services.notificationsAvailable { return String(localized: "Not available on iPhone") }
        if perms.grants(name)[cap] == true, !services.osAllowed(cap) { return String(localized: "Off in iOS Settings") }
        return nil
    }

    static func title(_ cap: String) -> String {
        switch cap {
        case "calendar": String(localized: "Calendars")
        case "reminders": String(localized: "Reminders")
        case "location": String(localized: "Location")
        case "weather": String(localized: "Weather")
        case "notifications": String(localized: "Notifications")
        case "notify": String(localized: "Send Notifications")
        case "transcription": String(localized: "Speech transcription")
        case "hosted": String(localized: "Allow audio uploads to your speech provider")
        case "documents": String(localized: "Documents folder")
        case "home": String(localized: "Home")
        case "home.secure": String(localized: "Locks, Garage Doors, Doors and Windows")
        default: cap.hasPrefix("http:") ? String(cap.dropFirst(5)) : cap
        }
    }

    static func symbol(_ cap: String) -> String {
        switch cap {
        case "calendar": "calendar"
        case "reminders": "checklist"
        case "location": "location.fill"
        case "weather": "cloud.sun.fill"
        case "notifications": "bell.badge.fill"
        case "notify": "app.badge.fill"
        case "transcription", "hosted": "waveform"
        case "documents": "folder.fill"
        case "home": "house.fill"
        case "home.secure": "lock.fill"
        default: "globe"
        }
    }

    static func color(_ cap: String) -> Color {
        switch cap {
        case "calendar", "notifications": .red
        case "notify", "home", "home.secure": .orange
        case "location", "reminders": .blue
        case "weather": .cyan
        case "transcription", "hosted": .purple
        case "documents": .teal
        default: .gray
        }
    }
}

/// The App Store's row of facts under the header.
private struct InfoStrip: View {
    let app: WatchApp
    let listing: StoreApps.Listing

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 0) {
                cell("DOWNLOADS", listing.downloads.formatted(.number.notation(.compactName)), "arrow.down.circle")
                if !listing.version.isEmpty { cell("VERSION", listing.version, nil) }
                if !listing.author.isEmpty { cell("DEVELOPER", nil, "person.crop.square", caption: listing.author) }
                if let slot = app.slot, !app.figos { cell("SLOT", "\(slot)", nil, caption: String(localized: "on the watch")) }
                if let date = updated { cell("UPDATED", nil, "calendar", caption: date.formatted(.relative(presentation: .named))) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .overlay(alignment: .top) { Divider().padding(.horizontal, 20) }
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, 20) }
    }

    private var updated: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS'Z'"
        return f.date(from: listing.updated)
    }

    private func cell(_ title: LocalizedStringKey, _ value: String?, _ symbol: String?, caption: String? = nil) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Group {
                if let value { Text(value).font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6) }
                else if let symbol { Image(systemName: symbol).font(.title3) }
            }
            .foregroundStyle(.secondary).frame(height: 26)
            if let caption { Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(width: 104, alignment: .top)
        .overlay(alignment: .trailing) { Divider().frame(height: 36).frame(maxHeight: .infinity) }
    }
}

/// One value a watch app reads from its store and never writes itself (a server's address, a card): typed here, or
/// set by an `fmc://set` link. Saved when the field loses focus or the page closes; cleared, it's deleted.
struct SettingField: View {
    let package: String, key: String
    @State private var text = ""
    /// What the store holds, as shown: only a change from it is saved.
    @State private var loaded = ""
    /// False for a value that isn't text (the app's own data, written before keys were kept): never touched.
    @State private var editable = true
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(key).font(.footnote.monospaced()).foregroundStyle(.secondary)
            TextField("Not set", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focused)
                .onSubmit(save)
                .disabled(!editable)
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        }
        .onAppear {
            let data = PhoneServices.storage.get(package, key)
            guard let stored = data.map({ String(data: $0, encoding: .utf8) }) ?? "" else {
                editable = false
                problem = String(localized: "Holds data the app saved itself.")
                return
            }
            editable = true
            // one saved before tokens were refused: never shown, gone before the watch reads it again
            if looksSecret(stored) {
                PhoneServices.storage.delete(package, key)
                problem = String(localized: "A token was saved here and has been deleted. Put it in Headers instead, and if it was shared anywhere, make a new one.")
                text = ""
                loaded = ""
            } else {
                text = stored
                loaded = stored
            }
        }
        .onChange(of: focused) { if !$1 { save() } }
        .onDisappear(perform: save)
    }

    private func save() {
        guard editable, text != loaded else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            PhoneServices.storage.delete(package, key)
            loaded = text
            problem = nil
            return
        }
        if looksSecret(t) {
            problem = String(localized: "That looks like a token, so it wasn't saved. Put it in Headers for the app's server.")
            return
        }
        guard let value = settingValue(t) else {
            problem = String(localized: "Not saved: too long, or it has a line break.")
            return
        }
        do {
            try PhoneServices.storage.put(package, key, value)
            loaded = text
            problem = nil
        } catch {
            problem = String(localized: "Not saved: the app's storage on this phone is full.")
        }
    }
}

struct SpeechSettingsView: View {
    let package: String
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var model = ""
    @State private var key = ""

    private var provider: Permissions.SpeechEndpoint? {
        guard let endpoint = URL(string: url) else { return nil }
        let value = Permissions.SpeechEndpoint(url: endpoint, model: model, token: key)
        return value.valid ? value : nil
    }

    @State private var upload = false
    @State private var priority: Permissions.TranscriberOrder = .systemFirst
    @State private var loaded = false

    var body: some View {
        let permissions = Permissions.shared
        List {
            Section {
                Toggle("Allow cloud transcription", isOn: $upload)
            } footer: {
                Text("Offline speech uses the language installed on this phone.")
            }
            if upload {
                Section {
                    Picker("Try first", selection: $priority) {
                        Text("Phone").tag(Permissions.TranscriberOrder.systemFirst)
                        Text("Cloud").tag(Permissions.TranscriberOrder.hostedFirst)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Transcription order")
                } footer: {
                    Text("If the first service fails, the other will try.")
                }
                Section {
                    TextField("HTTPS transcription endpoint", text: Binding(
                        get: { url }, set: { url = $0; key = "" }
                    )).keyboardType(.URL)
                    TextField("Model", text: $model)
                    SecureField("API key", text: $key)
                } header: {
                    Text("Whisper-compatible API")
                } footer: {
                    Text("Your provider receives recordings from \(package). The API key stays in Keychain.")
                }
            }
            Button("Save settings") {
                permissions.set(package, "hosted", false)
                if upload, let provider {
                    permissions.setEndpoint(package, provider)
                    permissions.setTranscriberOrder(package, priority)
                    permissions.set(package, "hosted", true)
                }
                dismiss()
            }.disabled(upload && provider == nil)
            if upload && permissions.endpoint(package) != nil {
                Button("Remove provider", role: .destructive) {
                    permissions.set(package, "hosted", false)
                    permissions.setEndpoint(package, nil)
                    dismiss()
                }
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Speech settings")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            guard let saved = permissions.endpoint(package) else { return }
            url = saved.url.absoluteString
            model = saved.model
            key = saved.token
            priority = permissions.transcriberOrder(package)
            upload = permissions.grants(package)["hosted"] == true
        }
    }
}

/// Name/value pairs an app's requests to one host carry (an API key, `Authorization: Bearer …`). In the Keychain,
/// never sent to the watch; saved as typed.
struct HeadersView: View {
    let package: String, host: String
    private struct Row: Identifiable, Equatable { let id = UUID(); var name = "", value = "" }
    @State private var rows: [Row] = []
    @State private var token = ""
    @State private var askingToken = false

    var body: some View {
        List {
            Section {
                ForEach($rows) { $row in
                    VStack(spacing: 8) {
                        TextField("Name", text: $row.name)
                        Divider()
                        // a token isn't shown once it's in
                        if row.name.caseInsensitiveCompare("Authorization") == .orderedSame {
                            SecureField("Value", text: $row.value)
                        } else {
                            TextField("Value", text: $row.value)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                .onDelete { rows.remove(atOffsets: $0) }
                Button("Add Bearer Token") { askingToken = true }
                Button("Add Header") { rows.append(Row()) }
            } header: {
                Text(host)
            } footer: {
                Text("Sent with every request \(package) makes to \(host). They stay on this iPhone, in the Keychain, and never go to the watch.")
            }
        }
        .navigationTitle("Headers")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Bearer Token", isPresented: $askingToken) {
            SecureField("Token", text: $token)
            Button("Add") { addToken() }
            Button("Cancel", role: .cancel) { token = "" }
        } message: {
            Text("Sent as \"Authorization: Bearer …\" with every request to \(host). It replaces an Authorization header already here.")
        }
        .toolbar { if !rows.isEmpty { EditButton() } }
        .onAppear {
            rows = Permissions.shared.headers(package, host).map { Row(name: $0.name, value: $0.value) }
        }
        .onChange(of: rows) {
            Permissions.shared.setHeaders(package, host, rows.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { HTTPHeader(name: $0.name, value: $0.value) })
        }
    }
}

extension HeadersView {
    /// A pasted "Bearer …" is taken as is.
    fileprivate func addToken() {
        var t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        token = ""
        if t.lowercased().hasPrefix("bearer ") { t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        guard !t.isEmpty else { return }
        rows.removeAll { $0.name.caseInsensitiveCompare("Authorization") == .orderedSame }
        rows.append(Row(name: "Authorization", value: "Bearer \(t)"))
    }
}

/// DEBUG screenshots: `-apps <state>` opens the Apps tab with a made-up watch, no Bluetooth (the store is the real
/// one). States: `none` (not connected), `stock`, `empty`, `installed`, `updates`, `asks`, `full`, `store`.
enum AppsDemo {
    static let state: String? = {
        #if DEBUG
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "-apps"), i + 1 < a.count, !a[i + 1].hasPrefix("-") else { return nil }
        return a[i + 1]
        #else
        return nil
        #endif
    }()
    static var store: Bool { state == "store" }

    #if DEBUG
    @MainActor static func start(_ watch: Watch) {
        guard let state, state != "none" else { return }
        let loader = PackageHeader(kind: 1, name: "loader", version: 1, crc: 0x11223344)
        func show(_ apps: [Int: PackageHeader]) {
            watch.demo(.checked(state == "stock" ? nil : LoaderState(stub: Stub(version: 29, abiMinor: 4), loader: loader, apps: apps)))
        }
        if state == "figos" {
            return watch.demo(.checked(LoaderState(stub: Stub(version: 13, abiMinor: 4), loader: nil, apps: [:], figos: true,
                                                   figosApps: [FigosApp(id: "tally", name: "Tally", bytes: 9120, version: 1024),
                                                               FigosApp(id: "dial", name: "Dial", bytes: 29000, version: 1024)],
                                                   figosFaces: [FigosFace(id: "md", name: "Modular"), FigosFace(id: "bd", name: "Bold"),
                                                                FigosFace(id: "cd", name: "Card"), FigosFace(id: "app dial", name: "Dial", active: true)])))
        }
        show([:])
        if state == "asks" {
            Permissions.shared.demoAsk("weather", "location")
            Permissions.shared.demoAsk("calendar", "calendar")
        }
        guard state != "stock", state != "empty" else { return }
        // the store's own builds, so names, icons and versions are real; a release behind for `updates` and `asks`
        Task {
            await StoreApps.shared.load()
            let names = ["weather", "calendar", "twenty48", "notes", "ha-remote", "snake", "wallet", "reminders"]
            let behind: Set = state == "updates" || state == "asks" || state == "store" ? ["weather", "calendar", "ha-remote"] : []
            var apps: [Int: PackageHeader] = [:]
            for i in 0..<(state == "full" ? 24 : names.count) {
                let name = i < names.count ? names[i] : "app\(i)"
                let v = StoreApps.shared.latest(name)?.version ?? 1
                apps[i] = PackageHeader(kind: 0, name: name, version: !behind.contains(name) ? v : v >= 2048 ? v - 1024 : max(v, 2) - 1)
            }
            show(apps)
        }
    }
    #endif
}

/// The Store's filters: the Apps shelf's on fmc.tools (category, companion, sort), and what's on this watch.
struct StoreFilter: Equatable {
    enum Show: CaseIterable { case all, notInstalled, installed, updates }
    enum Sort: CaseIterable { case newest, updated, downloads, name }
    var category: AppCategory?
    var companion: AppCompanion?
    var show = Show.all
    var sort = Sort.downloads

    /// With a search, the apps with it in the name come first.
    @MainActor func apply(_ apps: [WatchApp], query: String = "") -> [WatchApp] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let store = StoreApps.shared
        return apps.filter { a in
            let l = store.listing(a.name)
            if !a.matches(query) { return false }
            if let category, l?.catalog.category != category { return false }
            if let companion, l?.catalog.companion != companion { return false }
            switch show {
            case .all: return true
            case .notInstalled: return a.slot == nil
            case .installed: return a.slot != nil
            case .updates: return a.update != nil
            }
        }
        .map { (app: $0, l: store.listing($0.name), named: !query.isEmpty && $0.title.localizedStandardContains(query)) }
        .sorted { x, y in
            if x.named != y.named { return x.named }
            // as the shelf: newest by `created`, ties by name
            let order: ComparisonResult = switch sort {
            case .newest: (y.l?.created ?? "").compare(x.l?.created ?? "")
            case .updated: (y.l?.updated ?? "").compare(x.l?.updated ?? "")
            case .downloads: (y.l?.downloads ?? 0) == (x.l?.downloads ?? 0) ? .orderedSame
                : (y.l?.downloads ?? 0) < (x.l?.downloads ?? 0) ? .orderedAscending : .orderedDescending
            case .name: .orderedSame
            }
            return order == .orderedSame ? x.app.title.localizedStandardCompare(y.app.title) == .orderedAscending : order == .orderedAscending
        }
        .map(\.app)
    }
}

extension StoreFilter.Show {
    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .notInstalled: String(localized: "Not Installed")
        case .installed: String(localized: "Installed")
        case .updates: String(localized: "Updates")
        }
    }
}

extension StoreFilter.Sort {
    var title: String {
        switch self {
        case .newest: String(localized: "Newest")
        case .updated: String(localized: "Recently Updated")
        case .downloads: String(localized: "Popular")
        case .name: String(localized: "Name A–Z")
        }
    }
}

extension AppCategory {
    /// The shelf's names on fmc.tools.
    var title: String {
        switch self {
        case .healthFitness: String(localized: "Health & Fitness")
        case .mediaAudio: String(localized: "Media & Audio")
        case .navigationTransit: String(localized: "Navigation & Transit")
        case .communicationAssistants: String(localized: "Communication & Assistants")
        case .productivityUtilities: String(localized: "Productivity & Utilities")
        case .games: String(localized: "Games")
        case .watchFaces: String(localized: "Watch Faces")
        }
    }
}

extension AppCompanion {
    var title: String {
        switch self {
        case .standalone: String(localized: "Standalone")
        case .fmcCompanion: String(localized: "FMC Companion")
        case .companionNeeded: String(localized: "Companion Needed")
        }
    }
}
