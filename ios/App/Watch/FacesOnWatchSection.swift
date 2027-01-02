import SwiftUI
import WireKit

/// The watch's faces as last read: by the button (stock session, Nothing X closed) or by an install.
struct FacesOnWatchSection: View {
    @Environment(Account.self) private var account
    @Environment(Catalog.self) private var catalog
    @Environment(Watch.self) private var watch
    @State private var reading = false
    @State private var error: String?
    @State private var busy = false
    @State private var deleting: DialSlot?

    /// The faces in the watch's carousel order, as `Watch` last read them.
    private var faces: [DialSlot] { watch.faces.faces.enumerated().map { DialSlot(id: $1, index: $0) } }

    var body: some View {
        Section {
            if !faces.isEmpty {
                FaceRow {
                    ForEach(faces) { slot in
                        FaceMenu(busy: busy, show: { Task { await change { try await watch.showFace(slot.id) } } },
                                 delete: { deleting = slot }) {
                            DialTile(slot: slot, active: slot.id == watch.faces.active)
                        }
                    }
                }
            }
            if reading {
                HStack { Text("Reading the watch…").foregroundStyle(.secondary); Spacer(); ProgressView() }
            } else if faces.isEmpty {
                Text("Connect to see the faces on the watch.").foregroundStyle(.secondary)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.fmcDanger) }
        } header: {
            if let room = watch.faces.room, room.count == 2 { Text("Watch faces · \(room[0]) of \(room[1])") } else { Text("Watch faces") }
        }
        // the catalog loads with the Faces tab; this one can come first
        .task(id: faces.map(\.id)) { await catalog.resolve(faces.map(\.id), account: account) }
        // right after each connect, with the saved key only: a bind takes the watch from Nothing X
        .task(id: watch.phase) { if case .checked = watch.phase { await read(bind: false) } }
        .alert("Delete \(deleting?.label ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Delete", role: .destructive) {
                if let id = deleting?.id { Task { await change { try await watch.deleteFace(id) } } }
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
            try await watch.readFaces(bind: bind)
            error = nil
            DevLog.shared.log("faces: \(faces.count) read, header \(watch.faces.header.isEmpty ? "none" : watch.faces.header)")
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

    /// A change to the list on the watch; `Watch` has the list the watch reports after it.
    private func change(_ op: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await op()
            error = nil
        } catch {
            self.error = String(localized: "Couldn't change the faces on the watch: \(error.localizedDescription)")
        }
    }
}

/// The faces figOS has, its own and the installed apps' (`faces`), as FacesOnWatchSection shows the stock's.
struct FigosFacesOnWatchSection: View {
    @Environment(Watch.self) private var watch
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
