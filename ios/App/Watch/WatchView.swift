import SwiftUI
import WireKit

/// The Watch tab: the watch now, what needs fixing with a one-tap fix for each, its faces, and what is on it.
struct WatchView: View {
    @Environment(Watch.self) private var watch
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.watchPath) {
            List {
                Section {
                    WatchStatus()
                        // the watch is usually there: read it on opening
                        .task { if watch.phase == .idle { await watch.refresh() } }
                        // a smaller top than the row's own 11
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 11, trailing: 20))
                } footer: {
                    Text("Keep the watch connected in Nothing X.")
                }
                ProblemsSection()
                // faces are the watch's: figOS has faces of its own
                if !watch.runsFigos { FacesOnWatchSection() }
                else if let faces = watch.listedLoader?.figosFaces, !faces.isEmpty { FigosFacesOnWatchSection(faces: faces) }
                OnWatchSection()
                if watch.build.nightly { NightlyKitSection() }
            }
            .navigationTitle("Watch")
            .refreshable { await watch.refresh() }
            .navigationDestination(for: Router.WatchRoute.self) { route in
                switch route {
                case .widgets: WidgetsView()
                case .pages: PagesView()
                }
            }
        }
    }
}

/// Each problem with its fix; a quiet "up to date" once the watch is read and nothing needs the user.
private struct ProblemsSection: View {
    @Environment(Watch.self) private var watch
    @Environment(Router.self) private var router
    /// The problem whose fix is running, for its button's progress.
    @State private var running: String?

    var body: some View {
        let problems = watch.problems
        if !problems.isEmpty {
            Section {
                ForEach(problems) { problem in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: problem.symbol)
                            .font(.title3)
                            .foregroundStyle(Color.fmcWarning)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(problem.title).font(.body.weight(.semibold))
                            Text(problem.detail).font(.subheadline).foregroundStyle(.secondary)
                            fixButton(problem).padding(.top, 4)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Needs attention")
            }
        } else if watch.isConnected {
            Section {
                Label {
                    Text("Everything is up to date")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.fmcSuccess)
                }
            }
        }
    }

    private func fixButton(_ problem: Problem) -> some View {
        let busy = running == problem.id || (problem.fix == .connect && watch.phase == .checking)
            || { if case .updateApps(let names) = problem.fix { names.contains { AppUpdates.shared.progress[$0] != nil } } else { false } }()
        return Button {
            Task {
                running = problem.id
                defer { running = nil }
                await router.run(problem.fix, watch)
            }
        } label: {
            if busy {
                ProgressView().frame(minWidth: 60)
            } else {
                Text(problem.action).frame(minWidth: 60)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(busy)
        .accessibilityLabel("\(problem.action): \(problem.title)")
    }
}

/// What is on the watch: apps against its slots, widgets, pages, and the watch's own facts.
private struct OnWatchSection: View {
    @Environment(Watch.self) private var watch
    @Environment(Router.self) private var router

    /// Why the Pages row is off, nil when it is on.
    private var pagesUnavailable: String? {
        if watch.device != "watch_3_pro" { return String(localized: "Only on the Watch 3 Pro") }
        guard let caps = watch.capabilities else { return String(localized: "Needs the patched firmware") }
        if !caps.features.contains(.pages) { return String(localized: "Needs a newer patched firmware") }
        return nil
    }

    var body: some View {
        if let state = watch.listedLoader {
            Section("On the watch") {
                Button {
                    router.tab = .apps
                    router.appsPath = ["installed"]
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(symbol: "square.grid.3x3.fill", color: .fmcAccent)
                        LabeledContent("Apps") {
                            Text(state.figos ? "\(state.figosApps?.count ?? 0)" : "\(state.apps.count) of \(state.slots)")
                        }
                    }
                }
                .tint(.primary)
                // figOS replaces the stock launcher and its cards
                if !state.figos {
                    NavigationLink(value: Router.WatchRoute.widgets) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "square.grid.2x2.fill", color: .orange)
                            Text("Widgets")
                        }
                    }
                    .disabled(!watch.isConnected)
                    NavigationLink(value: Router.WatchRoute.pages) {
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
                    .disabled(pagesUnavailable != nil || !watch.isConnected)
                }
            }
            Section {
                if let name = watch.name { LabeledContent("Name", value: name) }
                LabeledContent("Firmware", value: state.figos ? "figOS" : String(localized: "Stub \(state.stub.version)"))
                if let loader = state.loader { LabeledContent("App Loader", value: versionText(loader.version)) }
                if !state.figos, state.capabilities.pageSlots > 0 {
                    LabeledContent("Page slots", value: "\(state.capabilities.pageSlots)")
                }
                if let reads = watch.lastReadRequests, state.capabilities.features.contains(.appList) {
                    LabeledContent("Last read", value: reads == 1 ? String(localized: "1 app header") : String(localized: "\(reads) app headers"))
                }
            } header: {
                Text("About this watch")
            } footer: {
                if state.capabilities.reported {
                    Text("The watch reports what it can do.")
                } else if !state.figos {
                    Text("This firmware doesn't report what it can do, so the app goes by its stub number. Stub 73 and later report it and connect faster.")
                }
            }
        }
    }
}

/// Which nightly kit the watch runs and which one this build was made for.
private struct NightlyKitSection: View {
    @Environment(Watch.self) private var watch

    var body: some View {
        let build = watch.build
        Section {
            if let kit = build.kit {
                LabeledContent("This app", value: String(localized: "Kit \(kit.date), stub \(kit.stub)"))
            } else {
                LabeledContent("This app", value: String(localized: "No kit"))
            }
            if let state = watch.listedLoader, !state.figos {
                LabeledContent("The watch") {
                    Text(state.capabilities.build.map { String(localized: "Stub \(state.stub.version), build \(String($0.prefix(7)))") }
                         ?? String(localized: "Stub \(state.stub.version)"))
                }
                switch build.match(state) {
                case .same:
                    Label("They match", systemImage: "checkmark.circle.fill").foregroundStyle(Color.fmcSuccess)
                case .watchNewer:
                    Label("The watch is newer than this app. The next FMC Nightly catches up.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                case .watchOlder, .otherBuild:
                    Label("They don't match. The fix is under Needs attention.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.fmcWarning)
                case .unknown:
                    EmptyView()
                }
            }
        } header: {
            Text("Nightly")
        } footer: {
            if build.kit == nil {
                Text("This build was made without a nightly kit, so there is nothing to compare the watch with.")
            }
        }
    }
}
