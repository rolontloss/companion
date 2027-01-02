import SwiftUI
import UIKit
import WireKit

// App icons on a Watch 3 Pro's notifications (WireKit NotificationIcons, stub 67). The watch keeps the ids of the
// apps it has shown notifications from; the phone reads them, finds each app's icon and name in the App Store, and
// sends them as one icon pack. The ids are personal data: they are never logged and only go to the App Store lookup.

@MainActor @Observable final class NotificationIconsModel {
    static let shared = NotificationIconsModel()

    struct Entry: Identifiable {
        let id: String
        let name: String
        /// The icon as the watch gets it, 48 x 48.
        let image: UIImage
        let pixels: Data
        /// false: the App Store doesn't list the id, so the icon is a plain tile with its first letter.
        let found: Bool
    }

    enum Phase: Equatable { case idle, reading, needsFirmware, ready }

    private(set) var phase = Phase.idle
    private(set) var entries: [Entry] = []
    private(set) var progress: Double?
    private(set) var removing = false
    var problem: String?

    /// The ids in the pack installed last; empty when the watch has none from this phone.
    private(set) var installedIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(installedIDs), forKey: "notification-icons-ids") }
    }

    private init() {
        installedIDs = Set(UserDefaults.standard.stringArray(forKey: "notification-icons-ids") ?? [])
    }

    /// Apps the watch has seen that the installed pack doesn't have.
    var newSinceInstall: Int { installedIDs.isEmpty ? 0 : entries.filter { !installedIDs.contains($0.id) }.count }

    // MARK: Reading

    func read(_ watch: WatchModel) async {
        guard phase != .reading, progress == nil else { return }
        if let loader = watch.loader, !loader.capabilities.features.contains(.notificationIcons) {
            phase = .needsFirmware
            return
        }
        phase = .reading
        do {
            let ids = try await FirmwareModel.k { session, _, _ in try await seenApps(session) }
            var found: [String: Entry] = [:]
            await withTaskGroup(of: Entry.self) { group in
                var next = 0
                func add() {
                    let id = ids[next]
                    group.addTask { await Self.entry(id) }
                    next += 1
                }
                while next < min(ids.count, 6) { add() }
                for await entry in group {
                    found[entry.id] = entry
                    if next < ids.count { add() }
                }
            }
            entries = ids.compactMap { found[$0] }
            phase = .ready
            DevLog.shared.log("notification icons: \(entries.count) apps, \(entries.filter(\.found).count) in the App Store")
        } catch InstallError.refused(Status.badRequest.rawValue) {
            phase = .needsFirmware
        } catch {
            phase = entries.isEmpty ? .idle : .ready
            problem = String(localized: "Couldn't read the watch: \(error.localizedDescription)")
        }
    }

    /// The App Store's icon and name for `id`; a lettered tile when it has none or the lookup fails.
    nonisolated private static func entry(_ id: String) async -> Entry {
        if let (name, artwork) = try? await lookup(id), let (image, pixels) = tile(artwork: artwork) {
            return Entry(id: id, name: name, image: image, pixels: pixels, found: true)
        }
        let last = id.split(separator: ".").last.map(String.init) ?? id
        let (image, pixels) = letterTile(last)
        return Entry(id: id, name: last, image: image, pixels: pixels, found: false)
    }

    nonisolated private static func lookup(_ id: String) async throws -> (String, UIImage)? {
        var query = URLComponents(string: "https://itunes.apple.com/lookup")!
        query.queryItems = [URLQueryItem(name: "bundleId", value: id)]
        struct Reply: Decodable {
            struct App: Decodable { let trackName: String?; let artworkUrl512: URL? }
            let results: [App]
        }
        let data = try await URLSession.shared.data(from: query.url!).0
        guard let app = try JSONDecoder().decode(Reply.self, from: data).results.first,
              let art = app.artworkUrl512, let name = app.trackName else { return nil }
        guard let image = UIImage(data: try await URLSession.shared.data(from: art).0) else { return nil }
        return (IconPack.shortName(name), image)
    }

    // MARK: Drawing

    nonisolated private static let side = CGFloat(IconPack.size)

    /// The artwork in a rounded square (corner 22% of the side) over black, 48 x 48.
    nonisolated private static func tile(artwork: UIImage) -> (UIImage, Data)? {
        render { context in
            let square = CGRect(x: 0, y: 0, width: side, height: side)
            UIBezierPath(roundedRect: square, cornerRadius: side * 0.22).addClip()
            context.cgContext.interpolationQuality = .high
            artwork.draw(in: square)
        }
    }

    /// The watch's grey (RGB565 0x4208) in a rounded square, the name's first letter in white.
    nonisolated private static func letterTile(_ name: String) -> (UIImage, Data) {
        render { _ in
            let square = CGRect(x: 0, y: 0, width: side, height: side)
            UIColor(red: 66 / 255, green: 65 / 255, blue: 66 / 255, alpha: 1).setFill()
            UIBezierPath(roundedRect: square, cornerRadius: side * 0.22).fill()
            let letter = (name.first.map { String($0).uppercased() } ?? "?") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: UIColor.white]
            let size = letter.size(withAttributes: attributes)
            letter.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
        }!
    }

    /// One 48 x 48 drawing over black, and its pixels as RGB565.
    nonisolated private static func render(_ draw: (UIGraphicsImageRendererContext) -> Void) -> (UIImage, Data)? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            draw(context)
        }
        guard let cg = image.cgImage else { return nil }
        let n = IconPack.size
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let bitmap = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return drawn ? (image, IconPack.pixels(rgba: rgba)) : nil
    }

    // MARK: On the watch

    func install() async {
        guard progress == nil, !entries.isEmpty else { return }
        progress = 0
        defer { progress = nil }
        do {
            let pack = try IconPack.build(entries.prefix(IconPack.maxIcons).map { IconPack.Icon(id: $0.id, name: $0.name, pixels: $0.pixels) })
            try await FirmwareModel.k { session, _, _ in
                try await installIconPack(session, pack: pack) { p in Task { @MainActor in self.progress = p } }
            }
            installedIDs = Set(entries.prefix(IconPack.maxIcons).map(\.id))
            DevLog.shared.log("notification icons: installed \(installedIDs.count)")
        } catch IconPack.Failure.collision {
            problem = String(localized: "Two of these apps can't be told apart on the watch. Their icons weren't sent.")
        } catch {
            problem = String(localized: "Couldn't send the icons: \(error.localizedDescription)")
        }
    }

    func remove() async {
        guard progress == nil, !removing else { return }
        removing = true
        defer { removing = false }
        do {
            try await FirmwareModel.k { session, _, _ in try await removeIconPack(session) }
            installedIDs = []
            DevLog.shared.log("notification icons: removed")
        } catch {
            problem = String(localized: "Couldn't remove the icons: \(error.localizedDescription)")
        }
    }
}

struct NotificationIconsView: View {
    @Environment(WatchModel.self) private var watch
    @State private var model = NotificationIconsModel.shared

    var body: some View {
        List {
            Section {
                Text(standing).font(.subheadline).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }
            switch model.phase {
            case .needsFirmware:
                Section {
                    Text("Needs newer firmware. Update it on the Firmware page.").foregroundStyle(.secondary)
                }
            case .idle, .reading:
                if model.entries.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Reading the watch").foregroundStyle(.secondary)
                        }
                    }
                } else {
                    apps
                }
            case .ready:
                apps
            }
        }
        .navigationTitle("Notification Icons")
        .refreshable { await model.read(watch) }
        .task { await model.read(watch) }
        .alert("Notification Icons", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }) {
            Button("OK") { model.problem = nil }
        } message: {
            Text(model.problem ?? "")
        }
    }

    private var standing: String {
        if model.progress != nil { return String(localized: "Putting the icons on the watch.") }
        if model.installedIDs.isEmpty { return String(localized: "Your watch shows its own icon on every notification.") }
        return String(localized: "Notifications on your watch show the icons of these apps.")
    }

    @ViewBuilder private var apps: some View {
        if model.entries.isEmpty {
            Section {
                Text("No apps yet. An app shows up here after the watch shows one of its notifications.").foregroundStyle(.secondary)
            }
        } else {
            Section {
                ForEach(model.entries) { entry in
                    HStack(spacing: 12) {
                        Image(uiImage: entry.image)
                            .interpolation(.high)
                            .resizable()
                            .frame(width: 32, height: 32)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name)
                            if !entry.found {
                                Text("Not in the App Store").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if !model.installedIDs.isEmpty, !model.installedIDs.contains(entry.id) {
                            Text("New").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Apps")
            } footer: {
                Text("Icons and names come from the App Store. The list of apps stays on this phone and the watch.")
            }
            Section {
                Group {
                    if let p = model.progress {
                        ProgressRing(value: p).frame(width: 32, height: 32).frame(maxWidth: .infinity)
                    } else {
                        Button(model.installedIDs.isEmpty ? "Put Icons on the Watch" : "Update Icons on the Watch") {
                            Task { await model.install() }
                        }
                        .buttonStyle(.primary)
                        .disabled(model.phase == .reading || model.removing)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                if model.newSinceInstall > 0 {
                    Text("\(model.newSinceInstall) apps don't have their icon on the watch yet.")
                }
            }
            if !model.installedIDs.isEmpty, model.progress == nil {
                Section {
                    Button("Remove Icons from the Watch", role: .destructive) { Task { await model.remove() } }
                        .disabled(model.removing)
                }
            }
        }
    }
}
