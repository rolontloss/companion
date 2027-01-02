import SwiftUI
import WireKit

/// The tab bar: Watch, Apps, Faces and Settings. Links into the app (`fmc://`) and the app-wide alerts land here.
struct RootView: View {
    @Environment(Account.self) private var account
    @Environment(Watch.self) private var watch
    @Environment(Router.self) private var router
    /// A `fmc://set` link waiting for the user's yes.
    @State private var setting: SettingLink?
    /// An `fmc://set` link with a token in it: refused.
    @State private var secretLink = false
    /// A link to a face, and the watch runs figOS.
    @State private var figosLink = false

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            WatchView()
                .tabItem { Label("Watch", systemImage: "applewatch") }
                .badge(watch.problems.count)
                .tag(Router.Tab.watch)
            AppsTab()
                .tabItem { Label("Apps", systemImage: "square.grid.3x3.fill") }
                .badge(Permissions.shared.asks(watch).count)
                .tag(Router.Tab.apps)
            // figOS takes its own faces, which are apps, and none of the catalog's
            Group { if watch.runsFigos { AppsTab(faces: true) } else { CatalogView(path: $router.facesPath) } }
                .tabItem { Label("Faces", systemImage: "circle.grid.2x2.fill") }
                .tag(Router.Tab.faces)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .badge(FirmwareModel.shared.updates(watch.loader))
                .tag(Router.Tab.settings)
        }
        // updates are checked right after each connect: the Watch tab's problems and the Firmware row show them
        .task(id: watch.phase) {
            guard case .checked = watch.phase else { return }
            await FirmwareModel.shared.refresh(account)
            WidgetSnapshot.save(from: watch)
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
            Text("It doesn't take this watch face. The ones for figOS are in the Faces tab.")
        }
        .onChange(of: Permissions.shared.open) { if $1 != nil { router.tab = .apps } }
        .alert(AppUpdates.shared.error?.title ?? "", isPresented: Binding { AppUpdates.shared.error != nil } set: { if !$0 { AppUpdates.shared.error = nil } },
               presenting: AppUpdates.shared.error) { e in
            if let name = e.retry {
                Button("Try Again") { Task { await AppUpdates.shared.update(name, watch) } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { Text($0.message) }
        .onChange(of: Navigator.shared.showTab) { if $1 { router.showDirections(); Navigator.shared.showTab = false } }
        #if DEBUG
        // `-open <link>`: what onOpenURL gets, without the system's "Open in" prompt
        .task {
            let a = CommandLine.arguments
            if let i = a.firstIndex(of: "-open"), i + 1 < a.count, let url = URL(string: a[i + 1]) { open(url) }
        }
        #endif
    }

    private func open(_ url: URL) {
        if SettingLink.isSecret(url) {
            secretLink = true
            return
        }
        if let s = SettingLink.parse(url) {
            setting = s
            return
        }
        guard let id = FaceLink.watchface(url) else { return }
        router.tab = .faces
        if watch.runsFigos {
            figosLink = true
            return
        }
        router.facesPath = [id]
    }

    /// Into the app's store, where its `storage.get` reads it; then its page, where the rest is set up (headers).
    private func save(_ s: SettingLink) {
        do {
            try PhoneServices.storage.put(s.package, s.key, s.value)
            router.tab = .apps
            Permissions.shared.open = s.package
        } catch {
            DevLog.shared.log("setting for \(s.package) not saved: \(error)")
        }
    }
}
