import SwiftUI
import WireKit

// Watch apps as pages next to the face (WireKit Pages.swift): which apps have one, and their order from the face. A
// Watch 3 Pro with stub 69 or later runs several. From stub 70 the stub keeps them (PAGES, one per app slot), read and
// written over K like the apps themselves. On stub 69 they are cards in the widget list, shared with the watch's own 8,
// so this reads and writes that list over the stock session, as the Widgets page does (Nothing X closed). Edits stay
// on the phone until Save.

/// An app on the watch that can have a page.
struct PageApp: Identifiable, Equatable {
    let slot: Int
    let name: String
    var id: Int { slot }
    @MainActor var title: String { StoreApps.shared.listing(name)?.name ?? name }
}

@MainActor @Observable final class PagesModel {
    static let shared = PagesModel()

    /// Stub 69: the card list as the watch last told it; nil = not read yet, or a stub 70.
    private(set) var onWatch: CardList?
    /// Stub 70: the pages the stub keeps, nearest the face first; nil = not read yet, or a stub 69.
    private(set) var listOnWatch: [Int]?
    /// slot → app, for every app on the watch.
    private(set) var apps: [Int: PageApp] = [:]
    /// The apps that declare a page, in slot order.
    private(set) var pageApps: [PageApp] = []
    /// The pages, nearest the face first.
    var order: [Int] = []
    private(set) var busy = false
    var error: String?

    private let format = CardFormat.of("watch_3_pro")

    var loaded: Bool { onWatch != nil || listOnWatch != nil }
    var onWatchOrder: [Int] { listOnWatch ?? onWatch.map(format.pages) ?? [] }
    var changed: Bool { loaded && order != onWatchOrder }
    /// Stub 69: the cards that aren't pages, widget screens and stock screens, share the 8 with the pages.
    var others: Int { onWatch.map { $0.cards.count - format.pages($0).count } ?? 0 }
    var hasRoom: Bool { listOnWatch != nil ? order.count < pageSlots : others + order.count < format.shown }
    /// Pages the watch keeps, as it says it (the page list's room).
    private var pageSlots: Int { Watch.shared.listedLoader?.capabilities.pageSlots ?? maxPages }
    /// Apps that could get a page and have none.
    var unused: [PageApp] { pageApps.filter { !order.contains($0.slot) } }

    func app(_ slot: Int) -> PageApp { apps[slot] ?? PageApp(slot: slot, name: String(localized: "App \(slot + 1)")) }

    func add(_ slot: Int) { if hasRoom, !order.contains(slot) { order.append(slot) } }
    func remove(_ offsets: IndexSet) { order.remove(atOffsets: offsets) }
    func move(_ from: IndexSet, _ to: Int) { order.move(fromOffsets: from, toOffset: to) }
    func undo() { order = onWatchOrder }

    private func show(_ list: CardList) {
        onWatch = list
        listOnWatch = nil
        order = format.pages(list)
    }

    private func show(pages: [Int]) {
        listOnWatch = pages
        onWatch = nil
        order = pages
    }

    func read(bind: Bool) async {
        await run(bind: bind, list: Self.current, done: { _, _ in }, stock: { session in
            self.show(try await session.cards(self.format))
        })
    }

    func save() async {
        if let expected = listOnWatch {
            let wanted = order
            var stale = false
            await run(bind: true, list: { session in
                // the list on the watch first: a page added there since would be lost
                let now = try await stubPages(session)
                guard now == expected else { return (now, true) }
                return (try await setStubPages(session, wanted), false)
            }, done: { kept, changedMeanwhile in
                stale = changedMeanwhile
                if !changedMeanwhile && kept != wanted {
                    self.error = String(localized: "The watch didn't keep all of it. Here is what it has now.")
                }
            })
            if stale {
                error = String(localized: "The pages were changed on the watch meanwhile. Nothing was saved: here they are as they are now.")
            }
            return
        }
        await run(bind: true, list: Self.current, done: { _, _ in }, stock: { session in
            // the list is one record: a page or widget added on the watch since would go with this write
            let now = try await session.cards(self.format)
            guard now == self.onWatch else {
                self.show(now)
                self.error = String(localized: "The pages were changed on the watch meanwhile. Nothing was saved: here they are as they are now.")
                return
            }
            guard let sent = self.format.withPages(now, self.order), sent.cards.count <= self.format.shown else {
                self.error = String(localized: "The watch shows \(self.format.shown) screens at most. Remove a page to save.")
                return
            }
            let kept = try await session.setCards(sent, self.format)
            self.show(kept)
            if kept != sent { self.error = String(localized: "The watch didn't keep all of it. Here is what it has now.") }
        })
    }

    /// Stub 70: the pages as the watch has them.
    private static let current: @Sendable (KSession) async throws -> ([Int], Bool) = { session in
        (try await stubPages(session), false)
    }

    /// Reads the apps over K, then on stub 70 runs `list` on the same K session, shows the pages it returns and hands
    /// them to `done` (with `list`'s flag); on an older stub `stock` gets a stock session (a bind when needed and `bind`
    /// allows it).
    private func run(bind: Bool, list: @escaping @Sendable (KSession) async throws -> ([Int], Bool),
                     done: @escaping @MainActor ([Int], Bool) -> Void,
                     stock: (@MainActor (StockSession) async throws -> Void)? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await FaceInstall.connected { link in
                if let (pages, flag) = try await self.readApps(link, list) {
                    self.show(pages: pages)
                    done(pages, flag)
                    return
                }
                guard let stock else { return }
                try await FaceInstall.session(bind: bind, on: link) { session, _ in try await stock(session) }
            }
        } catch UploadError.authFailed where !bind {
            // no usable key: reading needs a bind (a popup on the watch), which only the user's button starts
        } catch WireError.timeout where !bind {
        } catch {
            DevLog.shared.log("pages: \(error)")
            self.error = String(localized: "Couldn't reach the pages on the watch. Close Nothing X and try again. (\(error.localizedDescription))")
        }
    }

    /// The apps on the watch and which of them declare a page, over K; on stub 70 also `list`'s result, on the same
    /// session (nil: an older stub, whose pages are in the card list).
    private func readApps(_ link: BLELink, _ list: @escaping @Sendable (KSession) async throws -> ([Int], Bool))
        async throws -> ([Int], Bool)? {
        let (found, pages) = try await WatchSession.shared.run { () -> ([(Int, String, Bool)], ([Int], Bool)?) in
            let (session, state) = try await WatchSession.open(link)
            guard let state else { return ([], nil) }
            var found: [(Int, String, Bool)] = []
            for (slot, header) in state.apps.sorted(by: { $0.key < $1.key }) {
                let features = try await declared(session, slot: slot)
                found.append((slot, header.name, features?.contains(.page) == true))
            }
            let stubList = state.capabilities.features.contains(.pageList)
            return (found, stubList ? try await list(session) : nil)
        }
        apps = Dictionary(uniqueKeysWithValues: found.map { ($0.0, PageApp(slot: $0.0, name: $0.1)) })
        pageApps = found.filter(\.2).map { PageApp(slot: $0.0, name: $0.1) }
        return pages
    }

    #if DEBUG
    /// Screenshots: `-pages` opens the page with three apps on pages and one more that has a page, without Bluetooth.
    static let demoOn = CommandLine.arguments.contains("-pages")

    func demo() {
        let names = ["calendar", "hello", "herdr-agents", "weather", "markets"]
        apps = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.offset, PageApp(slot: $0.offset, name: $0.element)) })
        pageApps = [0, 2, 3, 4].map { apps[$0]! }
        show(CardList(wrap: false, cards: [.mapped(0x21), .mapped(0x19), .mapped(0x1A), .view(format.pageView + 2),
                                           .view(format.pageView + 3), .view(format.pageView + 0)]))
    }
    #endif
}

/// The pages in the order a swipe from the face shows them: drag to reorder, swipe a row to remove it, add one from the
/// apps that have a page.
struct PagesView: View {
    @State private var model = PagesModel.shared

    var body: some View {
        List {
            if !model.loaded {
                Section {
                    if model.busy {
                        HStack { Text("Reading the watch…").foregroundStyle(.secondary); Spacer(); ProgressView() }
                    } else {
                        Button("Read the pages") { Task { await model.read(bind: true) } }
                    }
                } footer: {
                    if !model.busy {
                        Text("Close Nothing X first: the watch talks to one app at a time here. If the watch asks to pair, confirm it there.")
                    }
                }
            } else {
                Section {
                    if model.order.isEmpty {
                        Text("No pages").foregroundStyle(.secondary)
                    }
                    ForEach(model.order, id: \.self) { slot in row(model.app(slot)) }
                        .onMove { model.move($0, $1) }
                        .onDelete { model.remove($0) }
                } header: {
                    Text("From the watch face")
                } footer: {
                    if !model.hasRoom && model.listOnWatch == nil {
                        Text("The watch shows 8 screens at most, widget screens included. Remove one to add another.")
                    }
                }
                if !model.unused.isEmpty {
                    Section("Apps with a page") {
                        ForEach(model.unused) { app in
                            Button { withAnimation { model.add(app.slot) } } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "plus.circle.fill").font(.title3)
                                        .foregroundStyle(model.hasRoom ? Color.green : Color.secondary)
                                    AppIcon(name: app.name)
                                    Text(app.title).foregroundStyle(.primary)
                                }
                            }
                            .disabled(!model.hasRoom)
                        }
                    }
                }
            }
            if let error = model.error {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
        }
        .environment(\.editMode, .constant(model.loaded ? .active : .inactive))
        .disabled(model.busy)
        .navigationTitle("Pages")
        .safeAreaInset(edge: .bottom) {
            if model.changed {
                Button { Task { await model.save() } } label: {
                    if model.busy { ProgressView().tint(Color.fmcOnAccent) } else { Text("Save to the watch") }
                }
                .buttonStyle(.primary)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar)
                .disabled(model.busy)
            }
        }
        .toolbar {
            if model.changed { Button("Undo") { withAnimation { model.undo() } }.disabled(model.busy) }
        }
        .refreshable { if !model.changed { await model.read(bind: model.loaded) } }
        .task {
            #if DEBUG
            if PagesModel.demoOn {
                if !model.loaded { model.demo() }
                return
            }
            #endif
            if !model.loaded { await model.read(bind: false) }
        }
        .task { await StoreApps.shared.load() }
    }

    private func row(_ app: PageApp) -> some View {
        HStack(spacing: 12) {
            AppIcon(name: app.name)
            Text(app.title)
        }
    }
}
