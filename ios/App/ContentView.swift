import SwiftUI
import WireKit

@main
struct FMCCompanionApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var account = Account()
    @State private var watch = WatchModel.shared
    @State private var catalog = Catalog()
    // DEBUG screenshots: `-watch` opens the Watch tab, `-apps` Apps, `-app <name>` that app's page, `-directions`
    // Directions
    @State private var tab = CommandLine.arguments.contains(where: { $0 == "-watch" || $0 == "-firmware" || $0 == "-widgets" || $0 == "-pages" }) ? 1
        : CommandLine.arguments.contains(where: { $0 == "-apps" || $0 == "-app" }) ? 2
        : CommandLine.arguments.contains("-directions") ? 3 : 0
    /// The catalog's navigation: face ids. A link to a face replaces it.
    @State private var path: [String] = []
    /// A `fmc://set` link waiting for the user's yes.
    @State private var setting: SettingLink?
    /// An `fmc://set` link with a token in it: refused.
    @State private var secretLink = false
    /// A link to a face, and the watch runs figOS.
    @State private var figosLink = false

    init() {
        Analytics.start()
        // the catalog's pictures: fmc.tools sends them with max-age 30 days, so one seen is read from disk after
        URLCache.shared = URLCache(memoryCapacity: 50 << 20, diskCapacity: 300 << 20)
        #if DEBUG
        FirmwareModel.shared.startDemo(WatchModel.shared)
        AppsDemo.start(WatchModel.shared)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                // figOS takes its own faces, which are apps, and none of the catalog's
                Group { if watch.runsFigos { AppsTab(faces: true) } else { CatalogView(path: $path) } }
                    .tabItem { Label("Watch faces", systemImage: "square.grid.2x2") }
                    .tag(0)
                AppsTab()
                    .tabItem { Label("Apps", systemImage: "square.grid.3x3.fill") }
                    .badge(Permissions.shared.asks(watch).count)
                    .tag(2)
                DirectionsTab()
                    .tabItem { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") }
                    .tag(3)
                ContentView()
                    .tabItem { Label("Watch", systemImage: "applewatch") }
                    .tag(1)
            }
            .onOpenURL(perform: open)
            .alert("Save a setting for \(setting.map { StoreApps.shared.listing($0.package)?.name ?? $0.package } ?? "")?",
                   isPresented: Binding { setting != nil } set: { if !$0 { setting = nil } }, presenting: setting) { s in
                Button("Save") { save(s) }
                Button("Cancel", role: .cancel) {}
            } message: { s in
                Text("\(s.key): \(String(decoding: s.value, as: UTF8.self))\n\nOnly save it if you made this link or code yourself.")
            }
            .alert("This link has a token in it", isPresented: $secretLink) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nothing was saved. A token goes in Headers on the app's page, never in a link or QR code. If this link was shared or saved anywhere, delete that token and make a new one.")
            }
            .alert("Your watch runs figOS", isPresented: $figosLink) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("It doesn't take this watch face. The ones for figOS are in the Watch faces tab.")
            }
            .onChange(of: Permissions.shared.open) { if $1 != nil { tab = 2 } }
            .alert(AppUpdates.shared.error?.title ?? "", isPresented: Binding { AppUpdates.shared.error != nil } set: { if !$0 { AppUpdates.shared.error = nil } },
                   presenting: AppUpdates.shared.error) { e in
                if let name = e.retry {
                    Button("Try Again") { Task { await AppUpdates.shared.update(name, watch) } }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK") {}
                }
            } message: { Text($0.message) }
            .onChange(of: Navigator.shared.showTab) { if $1 { tab = 3; Navigator.shared.showTab = false } }
            .environment(account)
            .environment(watch)
            .environment(catalog)
            .tint(.fmcAccent)
            .task { await account.restore() }
            #if DEBUG
            // `-check` reads the watch on launch
            .task { if CommandLine.arguments.contains("-check") { await watch.check() } }
            // `-open <link>`: what onOpenURL gets, without the system's "Open in" prompt
            .task {
                let a = CommandLine.arguments
                if let i = a.firstIndex(of: "-open"), i + 1 < a.count, let url = URL(string: a[i + 1]) { open(url) }
            }
            #endif
        }
    }
}

extension FMCCompanionApp {
    func open(_ url: URL) {
        if SettingLink.isSecret(url) {
            secretLink = true
            return
        }
        if let s = SettingLink.parse(url) {
            setting = s
            return
        }
        guard let id = FaceLink.watchface(url) else { return }
        tab = 0
        if watch.runsFigos {
            figosLink = true
            return
        }
        path = [id]
    }

    /// Into the app's store, where its `storage.get` reads it; then its page, where the rest is set up (headers).
    func save(_ s: SettingLink) {
        do {
            try PhoneServices.storage.put(s.package, s.key, s.value)
            tab = 2
            Permissions.shared.open = s.package
        } catch {
            DevLog.shared.log("setting for \(s.package) not saved: \(error)")
        }
    }
}

struct ContentView: View {
    @Environment(Account.self) private var account
    @Environment(WatchModel.self) private var watch
    /// One path for every page the Watch tab pushes: links by value only, mixed link styles push twice.
    @State private var path: [Route] = Self.launchPath

    enum Route: Hashable { case widgets, pages, firmware, ringtone, notificationIcons, rescue, developer, wakeProbe, signIn }

    // DEBUG screenshots: `-widgets <device>` opens Widgets, `-pages` Pages, `-signin` Sign in, `-firmware <state>` Firmware
    private static var launchPath: [Route] {
        CommandLine.arguments.contains("-widgets") ? [.widgets] : CommandLine.arguments.contains("-pages") ? [.pages] : CommandLine.arguments.contains("-signin") ? [.signIn] : CommandLine.arguments.contains("-firmware") ? [.firmware] : []
    }

    /// Why the Pages row is off, nil when it is on: several pages need stub 69 on a Watch 3 Pro.
    private var pagesUnavailable: String? {
        if watch.device != "watch_3_pro" { return String(localized: "Only on the Watch 3 Pro") }
        guard let loader = watch.loader else { return String(localized: "Needs the patched firmware") }
        if !loader.capabilities.features.contains(.pages) { return String(localized: "Needs a newer patched firmware") }
        return nil
    }

    /// Why the Ringtone row is off, nil when it is on: it works on a Watch 3 Pro with the patched firmware.
    private var ringtoneUnavailable: String? {
        if watch.device != "watch_3_pro" { return String(localized: "Only on the Watch 3 Pro") }
        if watch.loader == nil { return String(localized: "Needs the patched firmware") }
        return nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    WatchStatus()
                        // the watch is usually there: read it on opening, as the Apps tab does
                        .task { if watch.phase == .idle { await watch.check() } }
                        // a smaller top than the row's own 11
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 11, trailing: 20))
                } footer: {
                    Text("Keep the watch connected in Nothing X.")
                }
                // faces and firmware are the watch's: only while it is connected; figOS has faces of its own
                if case .checked(let state) = watch.phase {
                    if !watch.runsFigos { FacesOnWatchSection() }
                    else if let faces = state?.figosFaces, !faces.isEmpty { FigosFacesOnWatchSection(faces: faces) }
                }
                Section {
                    // figOS replaces the stock launcher and its cards
                    if case .checked(let state) = watch.phase, state?.figos != true {
                        NavigationLink(value: Route.widgets) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "square.grid.2x2.fill", color: .orange)
                                Text("Widgets")
                            }
                        }
                        // apps as pages next to the face (PagesView); on another watch or firmware the row says why it is off
                        NavigationLink(value: Route.pages) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "rectangle.stack.fill", color: pagesUnavailable == nil ? .blue : .gray)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Pages")
                                    if let reason = pagesUnavailable {
                                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .disabled(pagesUnavailable != nil)
                    }
                    if case .checked = watch.phase {
                        NavigationLink(value: Route.firmware) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "cpu.fill", color: .gray)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Firmware")
                                    // an update under way goes on off the page: the row says where it is
                                    if let status = FirmwareModel.shared.status(watch.loader) {
                                        Text(status).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                CountBadge(count: FirmwareModel.shared.updates(watch.loader))
                            }
                        }
                        // a Watch 3 Pro's own call ringtone (RingtoneView); on another watch the row says why it is off
                        NavigationLink(value: Route.ringtone) {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "bell.fill", color: ringtoneUnavailable == nil ? .orange : .gray)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Ringtone")
                                    if let reason = ringtoneUnavailable {
                                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .disabled(ringtoneUnavailable != nil)
                        // a Watch 3 Pro's app icons on its notifications (NotificationIconsView)
                        if watch.device == "watch_3_pro" {
                            NavigationLink(value: Route.notificationIcons) {
                                HStack(spacing: 12) {
                                    SettingsIcon(symbol: "app.badge.fill", color: .purple)
                                    Text("Notification Icons")
                                }
                            }
                        }
                    }
                    // the app's own page in Settings has the per-app Language picker
                    Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "globe", color: .blue)
                            Text("Language")
                            Spacer()
                            Text(Locale.current.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "")?.localizedCapitalized ?? "")
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)
                    // reachable without a connected watch: it is for one that can't connect
                    NavigationLink(value: Route.rescue) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "cross.case.fill", color: .red)
                            Text("Rescue a stuck watch")
                        }
                    }
                    NavigationLink(value: Route.developer) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "hammer.fill", color: .gray)
                            Text("Developer")
                        }
                    }
                }
                if isNightlyBuild {
                    Section {
                        LabeledContent("Nightly build", value: nightlyBuilt)
                    } footer: {
                        Text("Settings pages come from the nightly apps branch.")
                    }
                }
                Section("FMC account") {
                    if let user = account.user {
                        HStack(spacing: 14) {
                            AsyncImage(url: user.avatarURL) { $0.resizable().scaledToFill() } placeholder: {
                                Image(systemName: "person.fill").font(.title3).foregroundStyle(Color.fmcOnAccent)
                            }
                            .frame(width: 44, height: 44)
                            .background(Color.fmcAccent)
                            .clipShape(.circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.name.isEmpty ? "Signed in" : user.name).font(.body.weight(.semibold))
                                Text(user.email).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        Button("Sign out") { account.signOut() }
                        DeleteAccountButton()
                    } else {
                        Button { path.append(.signIn) } label: {
                            LabeledContent {
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            } label: {
                                Label("Sign in", systemImage: "person.crop.circle")
                            }
                        }
                        .tint(.primary)
                    }
                }
                NightlySection { path.append(.signIn) }
            }
            .navigationTitle(isNightlyBuild ? "FMC Nightly" : "FMC Companion")
            // updates are checked right after each connect: the Firmware row shows them
            .task(id: watch.phase) { if case .checked = watch.phase { await FirmwareModel.shared.refresh(account) } }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .widgets: WidgetsView()
                case .pages: PagesView()
                case .firmware: FirmwareView()
                case .ringtone: RingtoneView()
                case .notificationIcons: NotificationIconsView()
                case .rescue: RescueView()
                case .developer: DeveloperView()
                case .wakeProbe:
                    #if DEBUG
                    WakeProbeView()
                    #else
                    EmptyView()
                    #endif
                case .signIn: SignInView()
                }
            }
        }
    }
}

/// The watch tile from workout-companion's WatchView, with Zeron's capsule button under it.
struct WatchStatus: View {
    @Environment(WatchModel.self) private var watch
    /// changes with every read of the faces: the active one is redrawn
    @AppStorage("faces-on-watch-header") private var header = ""

    /// The face on screen as last read.
    private var active: DialSlot? {
        _ = header
        guard let id = FaceInstall.activeDial else { return nil }
        let ids = UserDefaults.standard.array(forKey: "faces-on-watch") as? [UInt32] ?? []
        return DialSlot(id: id, index: ids.firstIndex(of: id) ?? 0)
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
            Button {
                Task { await watch.check() }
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
        case .idle: String(localized: "Tap Connect to read it")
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

/// The watch's faces as last read: by the button (stock session, Nothing X closed) or by an install.
struct FacesOnWatchSection: View {
    @Environment(Account.self) private var account
    @Environment(Catalog.self) private var catalog
    @Environment(WatchModel.self) private var watch
    @State private var faces: [DialSlot] = []
    @State private var date: Date?
    /// [faces, how many fit], the photo face not counted; nil when the watch's list may be cut
    @State private var count: [Int]?
    @State private var header = ""
    @State private var reading = false
    @State private var error: String?
    /// No usable stock key: reading the list needs a bind, which only the user starts.
    @State private var busy = false
    @State private var deleting: DialSlot?

    var body: some View {
        Section {
            if !faces.isEmpty {
                FaceRow {
                    ForEach(faces) { slot in
                        FaceMenu(busy: busy, show: { Task { await change { try await FaceInstall.activate(slot.id) } } },
                                 delete: { deleting = slot }) {
                            DialTile(slot: slot, active: slot.id == active)
                        }
                    }
                }
            }
            if reading {
                HStack { Text("Reading the watch…").foregroundStyle(.secondary); Spacer(); ProgressView() }
            } else if faces.isEmpty {
                Text("Connect to see the faces on the watch.").foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: {
            if let count, count.count == 2 { Text("Watch faces · \(count[0]) of \(count[1])") } else { Text("Watch faces") }
        }
        // the catalog loads with the Watch faces tab; this one can come first
        .task(id: faces.map(\.id)) { await catalog.resolve(faces.map(\.id), account: account) }
        .onAppear(perform: load)
        // right after each connect, with the saved key only: a bind takes the watch from Nothing X
        .task(id: watch.phase) { if case .checked = watch.phase { await read(bind: false) } }
        .alert("Delete \(deleting?.label ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Delete", role: .destructive) {
                if let id = deleting?.id { Task { await change { try await FaceInstall.delete(id) } } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It goes from the watch. To get it back, install it again.")
        }
    }

    private func read(bind: Bool, retry: Bool = true) async {
        reading = true
        defer { reading = false }
        do {
            try await FaceInstall.read(bind: bind)
            error = nil
            load()
            DevLog.shared.log("faces: \(faces.count) read, header \(header.isEmpty ? "none" : header)")
        } catch WireError.timeout where !bind && retry {
            // right after a connect or Bluetooth coming back the watch can be slow to answer: once more
            DevLog.shared.log("faces: no answer, again")
            await read(bind: false, retry: false)
        } catch UploadError.authFailed where !bind {
            DevLog.shared.log("faces: the saved stock key was refused, the list stays as last read")
        } catch WireError.timeout where !bind {
            DevLog.shared.log("faces: no answer, the list stays as last read")
        } catch {
            DevLog.shared.log("faces: \(error.localizedDescription)")
            self.error = String(localized: "Couldn't read the faces on the watch: \(error.localizedDescription)")
        }
    }

    /// The face on screen: a055 byte 1 (cmf-watch-sdk docs/recon.md, "Stock watch faces"), as of the last read.
    private var active: UInt32? { _ = header; return FaceInstall.activeDial }

    /// A change to the list on the watch, then the list again.
    private func change(_ op: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await op()
            error = nil
            load()
        } catch {
            self.error = String(localized: "Couldn't change the faces on the watch: \(error.localizedDescription)")
        }
    }

    private func load() {
        let ids = UserDefaults.standard.array(forKey: "faces-on-watch") as? [UInt32] ?? []
        faces = ids.enumerated().map { DialSlot(id: $1, index: $0) }
        date = UserDefaults.standard.object(forKey: "faces-on-watch-date") as? Date
        count = UserDefaults.standard.array(forKey: "faces-on-watch-room") as? [Int]
        header = UserDefaults.standard.string(forKey: "faces-on-watch-header") ?? ""
    }
}

/// The faces figOS has, its own and the installed apps' (`faces`), as FacesOnWatchSection shows the stock's.
struct FigosFacesOnWatchSection: View {
    @Environment(WatchModel.self) private var watch
    let faces: [FigosFace]
    @State private var error: String?
    @State private var busy = false
    @State private var deleting: (name: String, target: AppRemoval)?

    var body: some View {
        Section("Watch faces") {
            FaceRow {
                ForEach(faces) { face in
                    // figOS's own faces stay; only an installed app can go
                    let installed = WatchApp.onWatch(watch.listedLoader).first { $0.figos && $0.name == face.app }
                    let watchID = watch.listedWatchID
                    FaceMenu(busy: busy, show: { Task { await show(face) } }, delete: installed.map { app in
                        { deleting = (face.name, AppRemoval(app: app, watchID: watchID)) }
                    }) {
                        FaceTile(name: face.name, active: face.active) { FigosFacePicture(face: face) }
                    }
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        // the apps' pictures are the store's
        .task { await StoreApps.shared.load() }
        .alert("Delete \(deleting?.name ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Delete", role: .destructive) {
                if let target = deleting?.target { Task { busy = true; await AppUpdates.shared.remove(target, watch); busy = false } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It goes from the watch. To get it back, install it again.")
        }
    }

    private func show(_ face: FigosFace) async {
        busy = true
        defer { busy = false }
        do {
            try await watch.show(face)
            error = nil
        } catch {
            self.error = String(localized: "Couldn't change the faces on the watch: \(error.localizedDescription)")
        }
    }
}

/// A figOS face's round picture: the store's for an app, a bundled shot of figOS's simulator for figOS's own,
/// else its first letter.
struct FigosFacePicture: View {
    let face: FigosFace

    var body: some View {
        let listing = face.app.flatMap { StoreApps.shared.listing($0) }
        if let url = listing?.screenshots.first ?? listing?.icon {
            FacePreview(url: url)
        } else if face.app == nil, let image = UIImage(named: "figos-\(face.id)") {
            FacePreview(url: nil, image: image)
        } else {
            FaceLetter(text: String(face.name.prefix(1)))
        }
    }
}

/// The faces on the watch in a row, as Nothing X and fmc.tools show them: round previews in the watch's own order.
private struct FaceRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) { content }
        }
        .scrollIndicators(.visible)
        // edge to edge in the row, the first face still lined up with the text
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .contentMargins(.bottom, 10, for: .scrollContent)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .padding(.vertical, 6)
    }
}

/// A face in the row: a tap shows it on the watch, held it has the menu. No `delete`: the watch's own.
private struct FaceMenu<Label: View>: View {
    let busy: Bool
    let show: () -> Void
    let delete: (() -> Void)?
    @ViewBuilder let label: Label

    var body: some View {
        // a Menu, not .contextMenu: in a List row that one lifts the whole row, not this face
        Menu {
            Button("Show on the watch", systemImage: "applewatch", action: show)
            // the menu's .primary tint reaches the icon too: red for this one
            if let delete { Button("Delete", systemImage: "trash", role: .destructive, action: delete).tint(.red) }
        } label: {
            label
        } primaryAction: {
            show()
        }
        // the app's yellow tint would color the menu: system colors there, red for Delete
        .tint(.primary)
        .buttonStyle(.plain)
        .disabled(busy)
        .opacity(busy ? 0.4 : 1)
    }
}

/// Zeron's welcome page (mark, title, tagline, capsule buttons) around a grouped section for the fields.
/// A List, not a ScrollView: a TextField in a ScrollView loops layout on iOS 27.
/// A face on the watch as Nothing X and fmc.tools show it: its round preview and name; the active one ringed yellow.
struct DialTile: View {
    @Environment(Catalog.self) private var catalog
    let slot: DialSlot
    var active = false

    var body: some View {
        let face = slot.face(in: catalog)
        FaceTile(name: face?.name ?? slot.label, active: active) { DialPicture(slot: slot) }
    }
}

private struct FaceTile<Picture: View>: View {
    let name: String
    let active: Bool
    @ViewBuilder let picture: Picture

    var body: some View {
        VStack(spacing: 6) {
            picture
            .padding(3)
            .overlay { if active { Circle().strokeBorder(Color.fmcAccent, lineWidth: 2.5) } }
            Text(name).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .frame(width: 84)
    }
}

/// A face's round picture: its preview, else the black panel with its number.
struct DialPicture: View {
    @Environment(Catalog.self) private var catalog
    let slot: DialSlot

    var body: some View {
        if let url = slot.face(in: catalog)?.thumbURL ?? slot.savedPreview {
            FacePreview(url: url)
        } else {
            // no picture anywhere for stock and Nothing X faces: the watch's place for it
            FaceLetter(text: "\(slot.index + 1)")
        }
    }
}

private struct FaceLetter: View {
    let text: String

    var body: some View {
        Circle().fill(.black).aspectRatio(1, contentMode: .fit).overlay {
            Text(text).font(.system(.title, design: .rounded, weight: .bold)).foregroundStyle(Color.fmcAccent)
        }
    }
}

/// The CMF Watch Pro 2 render fmc.tools frames dials with (fmc_frontend watch-case.svelte), `content` on its glass.
/// Laid out as the bezel alone (`side` across): the case and strap hang outside it and take no space. The render is
/// square, the bezel 51.75% of it, centred a hair under the middle; the panel 94% of the bezel.
struct WatchFrame<Content: View>: View {
    var side: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let render = side / 0.5175
        content
            .frame(width: side * 0.94, height: side * 0.94)
            .clipShape(.circle)
            .frame(width: side, height: side)
            .background(Circle().fill(.black))
            .background {
                Image("WatchFrame").resizable().frame(width: render, height: render)
                    .offset(y: -render * 0.00175)
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

struct SignInView: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Badge(side: 64) { Image(systemName: "applewatch").font(.system(size: 30, weight: .medium)) }
                        .padding(.bottom, 14)
                    Text("Sign in to FMC").font(.title.weight(.semibold))
                    Text("Your fmc.tools account, for watch faces on your watch.")
                        .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .plainRow()
            }
            Section {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            } footer: {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.fmcDanger)
                }
            }
            Section {
                VStack(spacing: 12) {
                    Button {
                        run { try await account.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
                    } label: {
                        if busy { ProgressView().tint(.fmcOnAccent) } else { Text("Sign in") }
                    }
                    .buttonStyle(.primary)
                    .disabled(busy || email.isEmpty || password.isEmpty)

                    if !account.providers.isEmpty {
                        HStack {
                            VStack { Divider() }
                            Text("or").font(.subheadline).foregroundStyle(.secondary)
                            VStack { Divider() }
                        }
                        .padding(.vertical, 4)
                        // Apple first, as 4.8 wants it offered alongside, and black/white as the HIG asks.
                        ForEach(account.providers.sorted { $0.name == "apple" && $1.name != "apple" }) { p in
                            let apple = p.name == "apple"
                            let button = Button {
                                run { try await account.signIn(with: p) }
                            } label: {
                                Label("Continue with \(p.displayName)", systemImage: apple ? "apple.logo" : "g.circle.fill")
                            }
                            .disabled(busy)
                            if apple { button.buttonStyle(.primary) } else { button.buttonStyle(.secondary) }
                        }
                    }

                    Link("No account? Sign up at fmc.tools", destination: Account.signUp)
                        .font(.subheadline)
                        .padding(.top, 8)
                }
                .plainRow()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await account.loadProviders() }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            busy = true
            defer { busy = false }
            do {
                try await action()
                dismiss()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Nightly builds: firmware drafts, which the server lists to accounts that asked for them (`User.nightly`).
struct NightlySection: View {
    @Environment(Account.self) private var account
    let signIn: () -> Void
    @State private var asking = false
    /// Where the switch is going, until the server and the firmware check have answered.
    @State private var target: Bool?
    @State private var error: String?

    var body: some View {
        Section {
            if let user = account.user {
                Toggle("Nightly builds", isOn: Binding { asking || (target ?? user.nightly) } set: { on in
                    if on { asking = true } else { set(false) }
                })
                .disabled(user.isModerator || target != nil)
                .alert("Turn on nightly builds?", isPresented: $asking) {
                    Button("Turn on", role: .destructive) { set(true) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Nightly builds are made automatically and are usually checked only in the emulator. They can brick your watch. Install them at your own risk.")
                }
            } else {
                Button(action: signIn) {
                    LabeledContent("Nightly builds") {
                        HStack {
                            Text("Sign in")
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .tint(.primary)
            }
        } footer: {
            if account.user == nil {
                Text("Firmware before its release, listed as drafts. It needs an FMC account: sign in to turn it on.")
            } else if account.user?.isModerator == true {
                Text("You're a moderator, so you always get nightly builds.")
            } else {
                Text("Firmware before its release, listed as drafts on the Firmware page. Nothing installs by itself.")
            }
        }
        .alert("Couldn't change nightly builds", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    private func set(_ on: Bool) {
        target = on
        Task {
            defer { target = nil }
            do { try await FirmwareModel.shared.setNightly(on, account) } catch { self.error = error.localizedDescription }
        }
    }
}

struct DeleteAccountButton: View {
    @Environment(Account.self) private var account
    @State private var asking = false
    @State private var error: String?

    var body: some View {
        Button("Delete account", role: .destructive) { asking = true }
            .confirmationDialog("Delete your FMC account?", isPresented: $asking, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task {
                        do { try await account.deleteAccount() } catch { self.error = error.localizedDescription }
                    }
                }
            } message: {
                Text("This removes your account and profile on fmc.tools. It can't be undone.")
            }
            .alert("Couldn't delete the account", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
    }
}

extension View {
    /// A List row without the card behind it, for content that sits on the page.
    func plainRow() -> some View {
        listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }
}

/// When this copy of the app was built: its executable's date, for the Nightly build row.
private let nightlyBuilt: String = {
    guard let url = Bundle.main.executableURL,
          let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return "" }
    return date.formatted(date: .abbreviated, time: .shortened)
}()
