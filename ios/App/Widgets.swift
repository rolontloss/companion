import SwiftUI
import WireKit

// The cards right of the watch face, as Nothing X's Widgets page edits them (docs/widgets.md). Read and written whole
// over the stock session (WireKit Cards.swift), so Nothing X has to be closed, as for a face. Edits stay on the phone
// until Save.

/// Widgets/widgets.json: the firmware's own widgets by family. The Android app reads the same folder.
struct WidgetCatalog: Decodable {
    struct Family: Decodable {
        let name: String
        let ids: [UInt8]
        /// The kinds a widget of this family comes in (a workout's type); none = 0.
        var params: [UInt16]?
        var tiles: [CardWidget] { (params ?? [0]).flatMap { p in ids.map { CardWidget(id: $0, param: p) } } }
    }
    /// A stock screen as a whole card (Watch 3 Pro).
    struct Page: Decodable { let name: String; let key: UInt16 }
    let wide: Set<UInt8>, circle: Set<UInt8>
    let families: [Family]
    let pages: [Page]

    static let all: [String: WidgetCatalog] = {
        guard let url = Bundle.main.url(forResource: "widgets", withExtension: "json", subdirectory: "Widgets"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: WidgetCatalog].self, from: data)) ?? [:]
    }()

    static func title(_ name: String) -> String {
        switch name {
        case "steps": String(localized: "Steps")
        case "calories": String(localized: "Calories")
        case "stand": String(localized: "Stand")
        case "exercise": String(localized: "Exercise")
        case "heart": String(localized: "Heart rate")
        case "spo2": String(localized: "Blood oxygen")
        case "stress": String(localized: "Stress")
        case "sleep": String(localized: "Sleep")
        case "weather": String(localized: "Weather")
        case "timer": String(localized: "Timer")
        case "stopwatch": String(localized: "Stopwatch")
        case "breathing": String(localized: "Breathing")
        case "battery": String(localized: "Battery")
        case "recents": String(localized: "Recent calls")
        case "contacts": String(localized: "Contacts")
        case "keypad": String(localized: "Keypad")
        case "workout": String(localized: "Workout")
        case "music": String(localized: "Music")
        case "activity": String(localized: "Activity")
        case "vitality": String(localized: "Active score")
        case "cycle": String(localized: "Cycle")
        case "alarm": String(localized: "Alarm")
        case "calendar": String(localized: "Calendar")
        case "camera": String(localized: "Camera")
        case "todo": String(localized: "Tasks")
        case "assistant": String(localized: "Voice assistant")
        case "news": String(localized: "AI news")
        case "chatgpt": "ChatGPT"
        case "world_clock": String(localized: "World clock")
        case "calculator": String(localized: "Calculator")
        case "phone": String(localized: "Phone connection")
        case "coach": String(localized: "Running coach")
        case "daily": String(localized: "Daily goals")
        default: name
        }
    }
}

/// A card being edited; the id keeps its row through a move.
struct DraftCard: Identifiable, Equatable {
    let id = UUID()
    var card: Card
    var widgets: [CardWidget] {
        get { if case .widgets(let w) = card { w } else { [] } }
        set { card = .widgets(newValue) }
    }
}

@MainActor @Observable final class WidgetsModel {
    static let shared = WidgetsModel()

    private var watchID: UUID?
    private(set) var device = "watch_pro_2"
    /// The list as the watch last told it; nil = not read yet.
    private(set) var onWatch: CardList?
    /// What the page shows: the screens right of the face, in the list's order.
    private(set) var cards: [DraftCard] = []
    private(set) var busy = false
    var error: String?

    var format: CardFormat { .of(device) }
    var catalog: WidgetCatalog? { WidgetCatalog.all[device] }

    /// What Save sends. A card left without tiles goes.
    var draft: CardList { CardList(wrap: onWatch?.wrap ?? false, cards: cards.map(\.card).filter { $0 != .widgets([]) }) }
    var changed: Bool { onWatch.map { $0 != draft } ?? false }
    var hasRoom: Bool { cards.count < format.shown }

    func isWide(_ w: CardWidget) -> Bool { w.id == format.appWidget || catalog?.wide.contains(w.id) == true }
    func places(_ ws: [CardWidget]) -> [TilePlace]? { CardFormat.places(wide: ws.map(isWide)) }
    /// These tiles in an order the watch shows whole; nil = too many.
    func arrange(_ ws: [CardWidget]) -> [CardWidget]? { CardFormat.arrange(wide: ws.map(isWide))?.map { ws[$0] } }

    func show(_ list: CardList) {
        onWatch = list
        cards = list.cards.map { DraftCard(card: $0) }
    }

    func undo() { if let onWatch { show(onWatch) } }

    func read(bind: Bool) async {
        await run(bind: bind) { session in self.show(try await session.cards(self.format)) }
    }

    func save() async {
        await run(bind: true) { session in
            // the list is one record: a card added on the watch since would go with this write
            let now = try await session.cards(self.format)
            guard now == self.onWatch else {
                self.show(now)
                self.error = String(localized: "The widgets were changed on the watch meanwhile. Nothing was saved: here they are as they are now.")
                return
            }
            let sent = self.draft, kept = try await session.setCards(sent, self.format)
            if kept == sent {   // the empty screens weren't sent
                self.onWatch = kept
                self.cards.removeAll { $0.card == .widgets([]) }
            } else {
                self.show(kept)
                self.error = String(localized: "The watch didn't keep all of it. Here is what it has now.")
            }
        }
    }

    func selectWatch(_ id: UUID?, device: String) {
        // Two watches of the same model can report identical cards.
        if id == nil || id != watchID || device != self.device {
            onWatch = nil
            cards = []
        }
        watchID = id
        self.device = device
    }

    private func run(bind: Bool, _ body: @escaping @MainActor (StockSession) async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await FaceInstall.session(bind: bind, before: { link in
                self.selectWatch(link.watchID, device: watchDevice(link.watchName))
            }) { session, _ in try await body(session) }
        } catch UploadError.authFailed where !bind {
            // no usable key: reading needs a bind (a popup on the watch), which only the user's button starts
        } catch WireError.timeout where !bind {
        } catch {
            DevLog.shared.log("widgets: \(error)")
            self.error = String(localized: "Couldn't reach the widgets on the watch. Close Nothing X and try again. (\(error.localizedDescription))")
        }
    }

    #if DEBUG
    /// Screenshots: `-widgets <device>` opens the page with the list the watch ships with, without Bluetooth, `-picker` the
    /// picker over it.
    static let demoDevice: String? = {
        let a = CommandLine.arguments
        return a.firstIndex(of: "-widgets").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }()

    func demo(_ device: String) {
        self.device = device
        func t(_ ids: UInt8...) -> Card { .widgets(ids.map { CardWidget(id: $0, param: $0 == 90 ? 2 : 0) }) }
        show(device == "watch_3_pro"
             ? CardList(wrap: false, cards: [.mapped(0x21), .mapped(0x19), .mapped(0x1A), .mapped(0x1B), .mapped(0x1C), t(12, 11, 13, 21),
                                             .widgets([CardWidget(id: 0x18, param: 1)])])
             : CardList(wrap: false, cards: [t(93, 97), t(25, 46, 35), t(92, 4, 90), t(72, 81, 83),
                                             .widgets([CardWidget(id: 0x40, param: 1)]), .view(0xF8)]))
    }
    #endif
}

/// The watch's screens as they are, with their slots: tap a free one to add, drag a tile to another slot or screen, hold
/// it to delete.
struct WidgetsView: View {
    @Environment(WatchModel.self) private var watch
    @State private var model = WidgetsModel.shared
    @State private var adding: Adding?

    @State private var width: CGFloat = 0

    /// Where the picked tile goes: a screen, or a new one.
    private struct Adding: Identifiable {
        let place: ScreenPlace
        var id: ScreenPlace { place }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if model.onWatch == nil {
                    if model.busy {
                        HStack { Text("Reading the watch…").foregroundStyle(.secondary); Spacer(); ProgressView() }
                    } else {
                        Button("Read the widgets") { Task { await model.read(bind: true) } }.buttonStyle(.primary)
                        note("Close Nothing X first: the watch talks to one app at a time here. If the watch asks to pair, confirm it there.")
                    }
                } else {
                    // as they lie on the watch: all of them right of the face
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: screenGap) {
                            WatchFaceCell()
                            ForEach(Array(model.cards.enumerated()), id: \.element.id) { i, draft in screen(i, draft) }
                            if model.hasRoom { newScreen }
                        }
                        // any screen can stand in the middle; not contentMargins, a drag held over those scrolls the strip
                        .padding(.horizontal, max(20, (width - screenSide) / 2))
                    }
                    .scrollTargetBehavior(OneScreen())
                    .scrollIndicators(.hidden)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    .padding(.horizontal, -20)
                    note(model.hasRoom ? "Drag a widget to move it, hold it to delete."
                         : "The watch shows \(model.format.shown) screens at most. Delete one to add another.")
                }
                if let error = model.error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .disabled(model.busy)
        .navigationTitle("Widgets")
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
        .refreshable { if !model.changed { await model.read(bind: model.onWatch != nil) } }
        .sheet(item: $adding) { a in
            WidgetPicker(tiles: model.widgets(a.place)) { w in withAnimation { model.add(w, to: a.place) } }
        }
        .task {
            #if DEBUG
            if let d = WidgetsModel.demoDevice {
                if model.onWatch == nil { model.demo(d) }
                if CommandLine.arguments.contains("-picker") { adding = Adding(place: model.cards.first { !model.free($0).isEmpty }.map { .screen($0.id) } ?? .new) }
                return
            }
            #endif
            if model.onWatch == nil { await model.read(bind: false) }
        }
        .task { await StoreApps.shared.load() }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
    }

    /// The stock pages not on a card yet.
    private var freePages: [WidgetCatalog.Page] {
        (model.catalog?.pages ?? []).filter { p in !model.cards.contains { $0.card == .mapped(p.key) } }
    }

    private func screen(_ i: Int, _ draft: DraftCard) -> some View {
        ScreenCell(index: i, draft: draft) { adding = Adding(place: .screen(draft.id)) }
    }

    /// The end of the strip: tap for a new screen, or drop a tile here.
    private var newScreen: some View {
        VStack(spacing: 8) {
            Group {
                let pages = freePages
                if pages.isEmpty {
                    Button { adding = Adding(place: .new) } label: { newCircle }
                } else {
                    Menu {
                        Button("Widgets", systemImage: "square.grid.2x2") { adding = Adding(place: .new) }
                        ForEach(pages, id: \.key) { p in
                            Button(WidgetCatalog.title(p.name)) { withAnimation { model.add(.mapped(p.key)) } }
                        }
                    } label: { newCircle }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a screen")
            .dropDestination(for: String.self) { items, _ in withAnimation { model.drop(items.first, on: .new, at: nil) } }
            Text("Add a screen").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    private var newCircle: some View {
        Image(systemName: "plus").font(.title2.weight(.medium)).foregroundStyle(.secondary)
            .frame(width: screenSide, height: screenSide)
            .overlay(Circle().strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .contentShape(.circle)
    }
}

/// A place for a drop or a new tile: a screen, or a new one at the end of the strip.
enum ScreenPlace: Hashable { case screen(UUID), new }

extension WidgetsModel {
    private func index(_ id: UUID) -> Int? { cards.firstIndex { $0.id == id } }
    func widgets(_ place: ScreenPlace) -> [CardWidget] {
        if case .screen(let id) = place, let i = index(id) { cards[i].widgets } else { [] }
    }

    func add(_ card: Card) { cards.append(DraftCard(card: card)) }
    func remove(_ id: UUID) { cards.removeAll { $0.id == id } }

    /// The free slots of a screen, the one the watch fills next first.
    func free(_ draft: DraftCard) -> [TilePlace] {
        guard case .widgets(let ws) = draft.card, ws.count < CardList.maxWidgets else { return [] }
        return CardFormat.free(wide: ws.map(isWide))
    }

    func add(_ w: CardWidget, to place: ScreenPlace) {
        guard case .screen(let id) = place else { return add(.widgets([w])) }
        guard let i = index(id), let ws = arrange(cards[i].widgets + [w]) else { return }
        cards[i].widgets = ws
    }

    func remove(tile: Int, of id: UUID) {
        guard let i = index(id), cards[i].widgets.indices.contains(tile) else { return }
        var ws = cards[i].widgets
        ws.remove(at: tile)
        cards[i].widgets = arrange(ws) ?? ws
    }

    /// Whether a screen has a place to go on that side.
    func canStep(_ i: Int, right: Bool) -> Bool { cards.indices.contains(right ? i + 1 : i - 1) }
    func step(_ id: UUID, right: Bool) {
        if let i = index(id), canStep(i, right: right) { cards.swapAt(i, right ? i + 1 : i - 1) }
    }

    // What a drag carries: a screen, or a tile of one.
    static func payload(_ id: UUID, tile: Int? = nil) -> String { "fmc-widget:\(id.uuidString):" + (tile.map(String.init) ?? "") }

    /// Something dragged, dropped on a screen (before its tile `at` or on its free part) or on the end of the strip.
    func drop(_ item: String?, on place: ScreenPlace, at: Int?) -> Bool {
        let parts = item?.split(separator: ":", omittingEmptySubsequences: false) ?? []
        guard parts.count == 3, parts[0] == "fmc-widget", let from = cards.firstIndex(where: { $0.id.uuidString == parts[1] }) else { return false }
        let to: Int
        switch place {
        case .new: to = cards.count
        case .screen(let id):
            guard let i = index(id) else { return false }
            to = i
        }
        guard let tile = Int(parts[2]) else {   // a whole screen
            let card = cards.remove(at: from)
            cards.insert(card, at: min(to, cards.count))
            return true
        }
        guard cards.indices.contains(to) else {
            guard hasRoom, cards[from].widgets.indices.contains(tile) else { return false }
            let w = cards[from].widgets[tile]
            remove(tile: tile, of: cards[from].id)
            add(w, to: place)
            return true
        }
        guard let new = CardFormat.move(cards.map(\.card), card: from, tile: tile, to: to, at: at, isWide: isWide) else { return false }
        for (i, card) in new.enumerated() { cards[i].card = card }
        return true
    }
}

/// How big a screen is on the page.
private let screenSide: CGFloat = 240, screenGap: CGFloat = 16

/// The strip stops with a screen in the middle, one further per swipe.
private struct OneScreen: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let step = screenSide + screenGap
        let from = (context.originalTarget.rect.origin.x / step).rounded()
        target.rect.origin.x = min(max((target.rect.origin.x / step).rounded(), from - 1), from + 1) * step
    }
}

/// The face on the watch now, where the swipes start.
private struct WatchFaceCell: View {
    @Environment(Catalog.self) private var catalog

    var body: some View {
        VStack(spacing: 8) {
            Group {
                if let slot = FaceInstall.activeDial.map({ DialSlot(id: $0, index: 0) }), slot.face(in: catalog)?.thumbURL ?? slot.savedPreview != nil {
                    DialPicture(slot: slot)
                } else {
                    Circle().fill(.black).overlay { Image(systemName: "clock").font(.system(size: 64)).foregroundStyle(.white.opacity(0.7)) }
                }
            }
            .frame(width: screenSide, height: screenSide)
            .overlay(Circle().strokeBorder(Color.fmcAccent, lineWidth: 2.5))
            Text("Watch face").font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One screen of the watch and its name.
private struct ScreenCell: View {
    let index: Int
    let draft: DraftCard
    let add: () -> Void
    @State private var model = WidgetsModel.shared

    var body: some View {
        VStack(spacing: 8) {
            ScreenPanel(draft: draft, side: screenSide, add: add)
                .contentShape([.interaction, .dragPreview, .contextMenuPreview], .circle)
                .draggable(WidgetsModel.payload(draft.id))
                .contextMenu {
                    if model.canStep(index, right: false) { Button("Move left", systemImage: "arrow.left") { withAnimation { model.step(draft.id, right: false) } } }
                    if model.canStep(index, right: true) { Button("Move right", systemImage: "arrow.right") { withAnimation { model.step(draft.id, right: true) } } }
                    Button("Delete the screen", systemImage: "trash", role: .destructive) {
                        withAnimation { model.remove(draft.id) }
                    }
                    .tint(.red)
                }
                .dropDestination(for: String.self) { items, _ in withAnimation { model.drop(items.first, on: .screen(draft.id), at: nil) } }
            Text(model.title(draft.card, index)).font(.footnote).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: screenSide)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title(draft.card, index))
    }
}

/// Every widget of this watch by family; the ones without room on the card are dimmed.
private struct WidgetPicker: View {
    let tiles: [CardWidget]
    let pick: (CardWidget) -> Void
    @Environment(WatchModel.self) private var watch
    @Environment(\.dismiss) private var dismiss
    @State private var model = WidgetsModel.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    let apps = appTiles
                    if !apps.isEmpty { family(String(localized: "Watch apps"), apps) }
                    if let c = model.catalog, c.wide.isEmpty {
                        // Watch 3 Pro: every widget comes in one look
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .top)], spacing: 16) {
                            ForEach(c.families, id: \.name) { f in
                                VStack(spacing: 6) {
                                    ForEach(f.tiles, id: \.self, content: tile)
                                    Text(WidgetCatalog.title(f.name)).font(.caption).multilineTextAlignment(.center)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    } else {
                        ForEach(model.catalog?.families ?? [], id: \.name) { f in family(WidgetCatalog.title(f.name), f.tiles) }
                    }
                }
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Add a widget")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func family(_ title: String, _ widgets: [CardWidget]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).padding(.horizontal, 20)
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(widgets, id: \.self, content: tile)
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func tile(_ w: CardWidget) -> some View {
        let fits = model.arrange(tiles + [w]) != nil
        return Button {
            pick(w)
            dismiss()
        } label: {
            TileArt(widget: w, height: 84).opacity(fits ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .disabled(!fits)
        .accessibilityLabel(tileTitle(w))
    }

    /// The Apps menu's tile and every installed app's card, on a stub that has them.
    private var appTiles: [CardWidget] {
        guard let l = watch.listedLoader, !l.figos, l.stub.version >= model.format.appStub else { return [] }
        return ([0] + l.apps.keys.sorted().map { UInt16($0 + 1) }).map { CardWidget(id: model.format.appWidget, param: $0) }
    }
}

extension WidgetsModel {
    func title(_ card: Card, _ i: Int) -> String {
        switch card {
        case .widgets: String(localized: "Screen \(i + 1)")
        case .mapped(let key): catalog?.pages.first { $0.key == key }.map { WidgetCatalog.title($0.name) } ?? String(localized: "Watch page")
        case .view(let v):
            if let slot = pageSlot(v) { appTitle(slot) ?? String(localized: "App in slot \(slot + 1)") } else { String(localized: "Watch page") }
        }
    }

    /// The app slot whose page this view is.
    func pageSlot(_ view: UInt16) -> Int? {
        let slot = Int(view) - Int(format.pageView)
        // the watch's own count; before it is read no view is known to be a page
        guard let slots = WatchModel.shared.listedLoader?.slots else { return nil }
        return (0..<slots).contains(slot) ? slot : nil
    }

    func appTitle(_ slot: Int) -> String? {
        WatchModel.shared.listedLoader?.apps[slot].map { StoreApps.shared.listing($0.name)?.name ?? $0.name }
    }
}

@MainActor private func tileTitle(_ w: CardWidget) -> String {
    let m = WidgetsModel.shared
    if w.id == m.format.appWidget {
        guard w.param > 0 else { return String(localized: "Apps") }
        return m.appTitle(Int(w.param) - 1) ?? String(localized: "App in slot \(Int(w.param))")
    }
    return m.catalog?.families.first { $0.ids.contains(w.id) }.map { WidgetCatalog.title($0.name) } ?? String(localized: "Widget \(Int(w.id))")
}

/// The watch's round panel with a card on it, laid out by the firmware's own grid.
private struct ScreenPanel: View {
    let draft: DraftCard
    let side: CGFloat
    let add: () -> Void
    @State private var model = WidgetsModel.shared

    var body: some View {
        let height = CGFloat(model.format.tile) * side / 466, shape = RoundedRectangle(cornerRadius: height * 0.23, style: .continuous)
        ZStack(alignment: .topLeading) {
            Circle().fill(.black)
            switch draft.card {
            case .widgets(let ws):
                let places = Array((model.places(ws) ?? []).enumerated()), free = Array(model.free(draft).enumerated())
                let f = model.format, unit = side / 466
                // stacks, not .offset: a drag takes the tile whose layout frame is under the finger
                VStack(alignment: .leading, spacing: CGFloat(f.gap) * unit) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: CGFloat(f.gap) * unit) {
                            ForEach(places.filter { $0.element.row == row }, id: \.offset) { i, _ in tile(ws[i], i, height, shape) }
                            ForEach(free.filter { $0.element.row == row }, id: \.offset) { i, _ in slot(height, shape).accessibilityHidden(i > 0) }
                        }
                        .frame(height: height)
                    }
                }
                .fixedSize()
                .padding(CGFloat(f.origin) * unit)
            case .mapped(let key):
                if let art = TileArt.image("\(model.device)-page\(key)") { Image(uiImage: art).resizable() } else { symbol }
            case .view(let v):
                if let slot = model.pageSlot(v), let name = WatchModel.shared.listedLoader?.apps[slot]?.name {
                    AppIcon(name: name, side: side * 0.4).frame(width: side, height: side)
                } else { symbol }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
    }

    private func tile(_ w: CardWidget, _ i: Int, _ height: CGFloat, _ shape: RoundedRectangle) -> some View {
        TileArt(widget: w, height: height)
            .contentShape([.interaction, .dragPreview, .contextMenuPreview], shape)
            .draggable(WidgetsModel.payload(draft.id, tile: i))
            .contextMenu {
                Button("Delete", systemImage: "trash", role: .destructive) { withAnimation { model.remove(tile: i, of: draft.id) } }.tint(.red)
            }
            .dropDestination(for: String.self) { items, _ in withAnimation { model.drop(items.first, on: .screen(draft.id), at: i) } }
            .accessibilityLabel(tileTitle(w))
    }

    /// A free slot. Whichever is tapped, the watch puts the tile in the first one.
    private func slot(_ height: CGFloat, _ shape: RoundedRectangle) -> some View {
        Button(action: add) {
            shape.strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .overlay { Image(systemName: "plus").font(.system(size: height * 0.36, weight: .medium)).foregroundStyle(.white) }
                .frame(width: height, height: height).contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add a widget")
    }

    private var symbol: some View {
        Image(systemName: "rectangle.portrait").font(.system(size: side * 0.3)).foregroundStyle(.white.opacity(0.6)).frame(width: side, height: side)
    }
}

/// A widget as the watch draws it (Widgets/: frames of the stock firmware with no data yet); an app's card as the stub does.
private struct TileArt: View {
    let widget: CardWidget
    let height: CGFloat

    @MainActor static func image(_ name: String) -> UIImage? {
        Bundle.main.path(forResource: name, ofType: "webp", inDirectory: "Widgets").flatMap(UIImage.init(contentsOfFile:))
    }

    var body: some View {
        let m = WidgetsModel.shared, wide = m.isWide(widget)
        let width = wide ? height * CGFloat(2 * m.format.tile + m.format.gap) / CGFloat(m.format.tile) : height
        Group {
            if let art = Self.image("\(m.device)-\(widget.id)" + (widget.param > 0 ? "_\(widget.param)" : "")) ?? Self.image("\(m.device)-\(widget.id)") {
                Image(uiImage: art).resizable()
            } else {
                HStack(spacing: height * 0.12) {
                    if widget.id == m.format.appWidget, widget.param > 0, let name = WatchModel.shared.listedLoader?.apps[Int(widget.param) - 1]?.name {
                        AppIcon(name: name, side: height * 0.42)
                    }
                    Text(tileTitle(widget)).font(.system(size: height * 0.19, weight: .medium)).foregroundStyle(.white)
                        .lineLimit(2).minimumScaleFactor(0.6)
                }
                .padding(height * 0.14)
                .frame(width: width, height: height)
                .background(Color(red: 0.17, green: 0.18, blue: 0.19), in: .rect(cornerRadius: height * 0.23, style: .continuous))
            }
        }
        .frame(width: width, height: height)
    }
}
