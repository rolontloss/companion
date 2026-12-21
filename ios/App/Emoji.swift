import MarkdownUI
import SwiftUI
import WireKit

// Emoji packs from the store (fmc.tools `emoji_packs`): a font for the stock notifications' emoji, over the install
// commands into slot 0xFD (WireKit Emoji.swift, cmf-watch-sdk docs/emoji.md). Watch Pro 2, stub 15 and up; it shows
// after the watch restarts. ~2.7 KB an emoji at 128 B a request: a 1.4 MB pack takes minutes, so it runs in a task
// of its own that leaving the page doesn't stop (bluetooth-central keeps it going in the background, as app installs).

@MainActor @Observable final class EmojiPacks {
    static let shared = EmojiPacks()
    private(set) var packs: [EmojiPack] = []
    private(set) var loaded = false
    /// What is going to the watch: a pack's slug, or `removing`.
    private(set) var busy: String?
    private(set) var progress = 0.0
    private var task: Task<Void, Never>?
    /// `firmware`: the alert offers the Firmware page.
    struct Failure { var title, message: String; var firmware = false }
    var error: Failure?
    /// Sent: the alert that offers the restart says this.
    var sent: String?
    static let removing = "-"

    func pack(_ slug: String) -> EmojiPack? { packs.first { $0.slug == slug } }

    func load(force: Bool = false) async {
        guard force || !loaded else { return }
        var url = Account.base.appending(path: "api/collections/emoji_packs/records")
        url.append(queryItems: [.init(name: "filter", value: "published = true"), .init(name: "perPage", value: "200"),
                                .init(name: "sort", value: "name")])
        guard let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)),
              let packs = try? EmojiPack.page(data) else { return }
        (self.packs, loaded) = (packs, true)
    }

    /// Why this watch can't take `pack`, as known before connecting (nil: unknown or fine).
    func refusal(_ pack: EmojiPack?, _ watch: WatchModel) -> EmojiError? {
        if let stub = watch.loader?.stub { return emojiRefusal(stub, need: pack?.stub ?? emojiStub) }
        return watch.device == "watch_pro_2" ? nil : .wrongModel
    }

    static func text(_ e: EmojiError) -> String {
        switch e {
        case .wrongModel: String(localized: "Emoji packs work on the CMF Watch Pro 2 only.")
        case .stubTooOld(let have, let need):
            String(localized: "This pack needs patched firmware with stub \(Int(need)) or newer; the watch has stub \(Int(have)). Install the firmware update on the Firmware page first.")
        }
    }

    private static func failure(_ title: String, _ e: EmojiError) -> Failure {
        Failure(title: title, message: text(e), firmware: e != .wrongModel)
    }

    func install(_ pack: EmojiPack, _ watch: WatchModel) {
        run(pack.slug, failed: String(localized: "Couldn't install \(pack.name)"), watch, need: pack.stub) {
            let (data, response) = try await URLSession.shared.data(from: pack.fileURL(Account.base))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
            try await FirmwareModel.installEmoji(data, need: pack.stub) { p in Task { @MainActor in self.progress = p } }
            Analytics.track("emoji_installed", ["pack": pack.slug])
            return String(localized: "\(pack.name) is on the watch. It shows after the watch restarts.")
        }
    }

    func remove(_ watch: WatchModel) {
        run(Self.removing, failed: String(localized: "Couldn't restore the stock emoji"), watch, need: emojiStub) {
            try await FirmwareModel.removeEmoji()
            Analytics.track("emoji_removed")
            return String(localized: "The stock emoji come back after the watch restarts.")
        }
    }

    func cancel() { task?.cancel() }

    func restart() async {
        do { try await FirmwareModel.reboot() } catch {
            self.error = Failure(title: String(localized: "Couldn't restart the watch"), message: error.localizedDescription)
        }
    }

    private func run(_ what: String, failed: String, _ watch: WatchModel, need: UInt32, body: @escaping () async throws -> String) {
        guard busy == nil else { return }
        (busy, progress) = (what, 0)
        task = Task {
            defer { (busy, task) = (nil, nil) }
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            if watch.loader == nil { await watch.check() }
            guard let loader = watch.loader else {
                let stock = watch.phase == .checked(nil)
                error = .init(title: failed, message: stock
                              ? String(localized: "Emoji packs need the patched firmware on the watch. Install it on the Firmware page first.")
                              : String(localized: "Couldn't connect to the watch. Keep it next to the phone, then try again."), firmware: stock)
                return
            }
            if let why = emojiRefusal(loader.stub, need: need) { error = Self.failure(failed, why); return }
            do {
                sent = try await body()
            } catch is CancellationError {
                DevLog.shared.log("emoji: \(what) cancelled")
            } catch let e as EmojiError {
                error = Self.failure(failed, e)
            } catch InstallError.busy {
                error = .init(title: failed, message: String(localized: "An app or the Apps menu is open on the watch. Go back to the watch face, then try again."))
            } catch {
                // a cancel mid-request comes back as the link's error
                if !Task.isCancelled { self.error = .init(title: failed, message: error.localizedDescription) }
            }
        }
    }
}

/// The Store's Emoji shelf: one row a pack.
struct EmojiShelf: View {
    @Environment(\.push) private var push
    private var store = EmojiPacks.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.packs.isEmpty {
                Text("Emoji").font(.title2.weight(.bold)).padding(.horizontal, 20)
                ForEach(store.packs) { pack in
                    Button { push("emoji:\(pack.slug)") } label: {
                        HStack(spacing: 12) {
                            EmojiTile(side: 48)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(pack.name).font(.headline)
                                Text(pack.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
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
        }
        .padding(.top, store.packs.isEmpty ? 0 : 20)
        .task { await store.load() }
    }
}

private struct EmojiTile: View {
    let side: CGFloat
    var body: some View {
        Image(systemName: "face.smiling.inverse").font(.system(size: side * 0.55)).foregroundStyle(.white)
            .frame(width: side, height: side).background(Color.orange.gradient, in: .circle)
    }
}

/// A pack's page: what it is, the full licence, Install (with progress and Cancel) and Restore Stock Emoji.
struct EmojiPackView: View {
    @Environment(WatchModel.self) private var watch
    @Environment(\.push) private var push
    let slug: String
    private var store = EmojiPacks.shared
    @State private var restoring = false

    init(slug: String) { self.slug = slug }

    var body: some View {
        let pack = store.pack(slug)
        List {
            if let pack { sections(pack) }
        }
        .navigationTitle(pack?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if pack == nil { if store.loaded { ContentUnavailableView("No such emoji pack", systemImage: "face.dashed") } else { ProgressView() } } }
        .task { await store.load() }
        .confirmationDialog("Restore the stock emoji?", isPresented: $restoring, titleVisibility: .visible) {
            Button("Restore", role: .destructive) { store.remove(watch) }
        } message: { Text("The installed pack is deleted from the watch; its 52 stock emoji come back after it restarts.") }
        .alert("Restart the watch?", isPresented: Binding { store.sent != nil } set: { if !$0 { store.sent = nil } }) {
            Button("Restart Now") { Task { await store.restart() } }
            Button("Later", role: .cancel) {}
        } message: { Text(store.sent ?? "") }
        .alert(store.error?.title ?? "", isPresented: Binding { store.error != nil } set: { if !$0 { store.error = nil } },
               presenting: store.error) { e in
            if e.firmware { Button("Open Firmware") { push("firmware") } }
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
    }

    @ViewBuilder private func sections(_ pack: EmojiPack) -> some View {
        let refusal = store.refusal(pack, watch)
        Section {} header: {
            HStack(alignment: .top, spacing: 16) {
                EmojiTile(side: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text(pack.name).font(.title2.weight(.bold))
                    if !pack.summary.isEmpty { Text(pack.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    Spacer(minLength: 8)
                    action(pack, refusal)
                }
                .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            }
            .textCase(nil)
            .foregroundStyle(.primary)
            .padding(.top, 8)
        } footer: {
            if let refusal {
                VStack(alignment: .leading, spacing: 6) {
                    Text(EmojiPacks.text(refusal))
                    if case .stubTooOld = refusal { Button("Open Firmware") { push("firmware") } }
                }
            } else {
                Text("Replaces the emoji in the watch's notifications. Sending takes a few minutes; keep the watch near the phone. The emoji show after the watch restarts.")
            }
        }
        if !pack.description.isEmpty {
            Section("Description") { Markdown(pack.description).textSelection(.enabled).padding(.vertical, 4) }
        }
        Section("Information") {
            LabeledContent("Emoji", value: "\(pack.glyphs)")
            LabeledContent("Size", value: pack.size.formatted(.byteCount(style: .file)))
            if !pack.version.isEmpty { LabeledContent("Version", value: pack.version) }
            if !pack.author.isEmpty { LabeledContent("Author", value: pack.author) }
            LabeledContent("Requirements", value: String(localized: "Watch Pro 2, stub \(Int(max(pack.stub, emojiStub))) or newer"))
            if let url = URL(string: pack.source), !pack.source.isEmpty {
                Link(destination: url) { LabeledContent("Source code") { Image(systemName: "arrow.up.right.square") } }
            }
        }
        if !pack.licence.isEmpty {
            Section("Licence") { Text(pack.licence).font(.footnote).textSelection(.enabled) }
        }
        Section {
            if store.busy == EmojiPacks.removing {
                HStack { ProgressView(); Text("Restoring the stock emoji…").foregroundStyle(.secondary) }
            } else {
                Button("Restore Stock Emoji", role: .destructive) { restoring = true }
                    .disabled(store.busy != nil || refusal != nil)
            }
        } footer: { Text("Deletes the installed pack from the watch: the stock emoji show again after it restarts.") }
    }

    @ViewBuilder private func action(_ pack: EmojiPack, _ refusal: EmojiError?) -> some View {
        if store.busy == pack.slug {
            HStack(spacing: 12) {
                ProgressView(value: store.progress).frame(maxWidth: 140)
                Text(store.progress.formatted(.percent.precision(.fractionLength(0)))).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Button("Cancel") { store.cancel() }.font(.footnote.weight(.semibold))
            }
        } else {
            Button("Install") { store.install(pack, watch) }
                .buttonStyle(.primary)
                .disabled(store.busy != nil || refusal != nil)
        }
    }
}
