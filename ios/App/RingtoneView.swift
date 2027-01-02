import AVFoundation
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WireKit

// The owner's own call ringtone on a Watch 3 Pro (WireKit Ringtone): a video or a sound file, cut to 1-10 s,
// converted as the watch keeps its sounds and sent inside the store's Ringtone watch app. The watch app saves it,
// switches the watch over when it is opened and tells the phone; after a restart RPCListener switches it again on
// connect, for the package that told it so (Ringtone.afterConnect).

@MainActor @Observable final class RingtoneModel {
    static let shared = RingtoneModel()

    /// Picked on this phone, not sent yet: the sound at 16 kHz, its name and the drawing.
    private(set) var samples: [Float]?
    private(set) var name = ""
    private(set) var peaks: [Float] = []
    private(set) var reading = false
    private(set) var playing = false
    private(set) var sending = false
    private(set) var switching = false
    var problem: String?
    var start = 0.0 { didSet { if start != oldValue { stop() } } }
    var length = 5.0 { didSet { if length != oldValue { stop() } } }

    /// The ringtone on the watch: its name and the package it went in, kept once the install succeeded.
    private(set) var sentName: String? { didSet { UserDefaults.standard.set(sentName, forKey: "ringtone-name") } }
    private(set) var sentPackageCRC: UInt32? {
        didSet { UserDefaults.standard.set(sentPackageCRC.map { Int($0) }, forKey: "ringtone-package-crc") }
    }
    /// What the watch app last confirmed for that package: the only thing the phone switches on after a restart.
    private(set) var confirmed: Ringtone.Confirmation? {
        didSet { UserDefaults.standard.set(confirmed.flatMap { try? JSONEncoder().encode($0) }, forKey: "ringtone-confirmed") }
    }
    /// The watch app's last report, while it is open (not kept).
    private(set) var report: Ringtone.Report?
    @ObservationIgnored private var reportTime = Date.distantPast
    /// Something the watch did without being asked here, said once on the screen.
    private(set) var notice: String? { didSet { UserDefaults.standard.set(notice, forKey: "ringtone-notice") } }
    /// The copied sounds stay on the watch after its app is deleted, until Ringtone deletes them.
    private(set) var copiesLeft: Bool { didSet { UserDefaults.standard.set(copiesLeft, forKey: "ringtone-copies-left") } }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playEnd: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        sentName = defaults.string(forKey: "ringtone-name")
        sentPackageCRC = (defaults.object(forKey: "ringtone-package-crc") as? Int).map { UInt32(truncatingIfNeeded: $0) }
        confirmed = defaults.data(forKey: "ringtone-confirmed").flatMap { try? JSONDecoder().decode(Ringtone.Confirmation.self, from: $0) }
        notice = defaults.string(forKey: "ringtone-notice")
        copiesLeft = defaults.bool(forKey: "ringtone-copies-left")
        defaults.removeObject(forKey: "ringtone-on")
    }

    var duration: Double { Double(samples?.count ?? 0) / Double(Ringtone.sampleRate) }
    var longest: Double { min(Ringtone.lengths.upperBound, duration) }
    var latestStart: Double { max(0, duration - length) }
    /// The watch rings with the sound sent last, as its app confirmed.
    var isOn: Bool { confirmed?.on == true && confirmed?.packageCRC == sentPackageCRC }
    /// The watch app is open and talking (it reports every 5 s).
    var appOpen: Bool { report != nil && Date.now.timeIntervalSince(reportTime) < 12 }

    /// The stored sound that was sent last, kept for a second send.
    private static var file: URL {
        let folder = URL.applicationSupportDirectory.appending(path: "ringtone", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "ringtone.act")
    }

    // MARK: Choosing

    /// Reads a picked file's sound. `temporary`: a copy made for this, removed after.
    func choose(_ file: URL, name: String, temporary: Bool) async {
        guard !reading else { return }
        stop()
        reading = true
        defer {
            reading = false
            if temporary { try? FileManager.default.removeItem(at: file) }
        }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            let found = try await Ringtone.samples(of: file)
            samples = found
            self.name = name
            peaks = Ringtone.peaks(found, count: 60)
            start = 0
            length = min(5, longest)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func converted() throws -> Data {
        guard let samples else { throw Ringtone.Failure(message: String(localized: "Choose a video or a sound first.")) }
        return try Ringtone.aac(Ringtone.clip(samples, start: start, length: length))
    }

    /// Plays the part as converted for the watch, so its lower quality is heard here first.
    func play() {
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: converted(), fileTypeHint: AVFileType("public.aac-audio").rawValue)
            self.player = player
            playing = player.play()
            playEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(player.duration))
                if !Task.isCancelled { self?.stop() }
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    func stop() {
        playEnd?.cancel()
        player?.stop()
        if player != nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        (player, playing) = (nil, false)
    }

    // MARK: On the watch

    /// The chosen part, into the Ringtone watch app and onto the watch as any store app goes (its own slot, else the
    /// first free one of the watch's 16 or 24). Nothing here changes until the install succeeded.
    func send(_ watch: WatchModel) async {
        guard !sending else { return }
        stop()
        sending = true
        defer { sending = false }
        do {
            let sound = Ringtone.stored(try converted())
            let package = try Ringtone.package(try await watchApp(), with: sound)
            guard await install(package, watch) else { return }
            try sound.write(to: Self.file, options: .atomic)
            sent(name, package)
            samples = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Sends the kept ringtone again, as it was sent.
    func sendAgain(_ watch: WatchModel) async {
        guard !sending else { return }
        guard let sound = try? Data(contentsOf: Self.file) else {
            problem = String(localized: "The sound sent last isn't on this phone anymore. Choose it again.")
            return
        }
        sending = true
        defer { sending = false }
        do {
            let package = try Ringtone.package(try await watchApp(), with: sound)
            guard await install(package, watch) else { return }
            sent(sentName ?? name, package)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// A new package is on the watch: the old confirmation was for another one, and the copies are its app's again.
    private func sent(_ name: String, _ package: Data) {
        sentName = name
        sentPackageCRC = Ringtone.packageCRC(package)
        confirmed = nil
        (report, notice, copiesLeft) = (nil, nil, false)
    }

    /// Through the store's install; its failure (busy, no free slot) shows here, where the owner is.
    private func install(_ package: Data, _ watch: WatchModel) async -> Bool {
        let installed = await AppUpdates.shared.installPackage(package, name: Ringtone.package, title: String(localized: "Ringtone"), watch)
        if !installed, let failure = AppUpdates.shared.error {
            problem = failure.message
            AppUpdates.shared.error = nil
        }
        return installed
    }

    /// The store's Ringtone app; a build carries one too (Bundled/ringtone.wp2app, for an app not in the store yet).
    private func watchApp() async throws -> Data {
        await StoreApps.shared.load()
        if let listing = StoreApps.shared.listing(Ringtone.package), listing.package != nil {
            return try await URLSession.shared.data(from: listing.download).0
        }
        if let url = Bundle.main.url(forResource: Ringtone.package, withExtension: "wp2app") {
            return try Data(contentsOf: url)
        }
        throw Ringtone.Failure(message: String(localized: "The Ringtone watch app isn't in the FMC store yet."))
    }

    /// The watch app's report, from the package in `app` on a watch with `stub`. Only a report for the sound and
    /// package sent last counts; on or off, it confirms the copies are in place.
    func received(_ message: Data, app: PackageHeader?, stub: UInt32) {
        guard let report = Ringtone.Report(message) else { return }
        (self.report, reportTime) = (report, .now)
        let ours = app?.crc != nil && app?.crc == sentPackageCRC
        switch report.state {
        case .on where ours, .off where ours:
            confirmed = Ringtone.Confirmation(crc: report.crc, packageCRC: app!.crc, stub: stub, ring: report.ring, on: report.state == .on)
            (notice, copiesLeft) = (nil, false)
        case .removed:
            confirmed = nil
            (notice, copiesLeft) = (nil, false)
        case .notSaved, .unsupported:
            confirmed = nil
        default:
            break
        }
        DevLog.shared.log("ringtone: watch app says \(report.state)\(ours ? "" : ", not this phone's package")")
    }

    /// The phone reached the watch. After a restart (`restarted`) the watch rings with its own ring: switch it again
    /// for the package that confirmed its copies. On any read, an app deleted while on is switched back, so the
    /// watch never points at copies nothing looks after.
    func connected(_ state: LoaderState, restarted: Bool, shell: ([String]) async throws -> Void) async {
        switch Ringtone.afterConnect(state, confirmed: confirmed) {
        case .nothing:
            break
        case .forget:
            confirmed = nil
        case .switchOn:
            guard restarted else { return }
            do {
                try await shell(Ringtone.switchCommands(own: true))
                DevLog.shared.log("ringtone: switched on after connect")
            } catch {
                DevLog.shared.log("ringtone: switch failed: \(error.localizedDescription)")
            }
        case .appRemoved:
            do {
                try await shell(Ringtone.switchCommands(own: false))
                confirmed = nil
                (sentName, sentPackageCRC) = (nil, nil)
                notice = String(localized: "Ringtone was deleted from the watch, so it rings with its own ring again.")
                copiesLeft = true
            } catch {
                DevLog.shared.log("ringtone: switch back failed: \(error.localizedDescription)")
            }
        }
    }

    /// Back to the watch's own ring. With the watch app open it answers; else the shell takes the lines without a
    /// reply, and the phone stops switching on after a restart, which brings the watch's own ring back too.
    func useOwnRing() async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        do {
            if appOpen {
                let asked = Date.now
                await RPCListener.shared.sendToApp(Ringtone.package, [Ringtone.switchOffMessage])
                for _ in 0..<20 where !(reportTime > asked && report?.state == .off) {
                    try await Task.sleep(for: .milliseconds(400))
                }
                guard reportTime > asked, report?.state == .off else {
                    throw Ringtone.Failure(message: String(localized: "The watch didn't answer. Keep it next to the phone, then try again."))
                }
            } else {
                try await RPCListener.shared.shell(Ringtone.switchCommands(own: false))
                confirmed?.on = false
                notice = String(localized: "Sent to the watch. It can confirm this only while Ringtone is open, so open Ringtone on the watch to check.")
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    func clearNotice() { notice = nil }
}

struct RingtoneView: View {
    @Environment(WatchModel.self) private var watch
    @State private var model = RingtoneModel.shared
    @State private var video: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var fetching = false

    /// A copy of the picked video: the library's own file is there only for a moment.
    private struct PickedVideo: Transferable {
        let file: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + received.file.pathExtension)
                try FileManager.default.copyItem(at: received.file, to: copy)
                return PickedVideo(file: copy)
            }
        }
    }

    private var installing: Double? { AppUpdates.shared.progress[Ringtone.package] }
    private var onWatch: Bool { watch.loader?.apps.values.contains { $0.name == Ringtone.package } == true }

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                Text(standing).font(.subheadline).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }
            if watch.loader != nil, watch.device != "watch_3_pro" {
                Section {
                    Text("Ringtone is for the Watch 3 Pro.").foregroundStyle(.secondary)
                }
            }
            Section {
                if fetching || model.reading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Getting the sound").foregroundStyle(.secondary)
                    }
                } else {
                    PhotosPicker(selection: $video, matching: .videos) {
                        Label("Choose a Video", systemImage: "film")
                    }
                    Button { choosingFile = true } label: { Label("Choose a Sound File", systemImage: "waveform") }
                }
            } header: {
                Text("Sound")
            } footer: {
                Text("A video from Photos, or a sound or video from Files. Use only sounds you made or have permission to use.")
            }
            if model.samples != nil { trim }
            if model.samples == nil, model.sentName != nil { sent }
            if model.copiesLeft { leftCopies }
        }
        .navigationTitle("Ringtone")
        .onDisappear { model.stop() }
        .onChange(of: video) { if let video { Task { await fetch(video) } } }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio, .movie]) { result in
            guard case .success(let file) = result else { return }
            Task { await model.choose(file, name: file.deletingPathExtension().lastPathComponent, temporary: false) }
        }
        .alert("Ringtone", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }) {
            Button("OK") { model.problem = nil }
        } message: {
            Text(model.problem ?? "")
        }
    }

    private var standing: String {
        if let problem = model.report?.problem, model.appOpen || !model.isOn { return problem }
        if model.isOn { return String(localized: "Calls ring with \(model.sentName ?? "") on your watch.") }
        if installing != nil || model.sending { return String(localized: "Putting the ringtone on the watch.") }
        if model.sentName != nil, onWatch { return String(localized: "Open Ringtone on the watch to turn it on.") }
        return String(localized: "Your watch rings with its own ring.")
    }

    @ViewBuilder private var trim: some View {
        Section {
            Wave(peaks: model.peaks, from: model.start / model.duration, to: (model.start + model.length) / model.duration)
                .frame(height: 64)
                .accessibilityHidden(true)
            if model.latestStart > 0.1 {
                slider("Starts At", value: $model.start, in: 0...model.latestStart)
            }
            if model.longest > Ringtone.lengths.lowerBound + 0.1 {
                slider("Length", value: Binding(get: { model.length }, set: {
                    model.length = $0
                    model.start = min(model.start, model.latestStart)
                }), in: Ringtone.lengths.lowerBound...model.longest)
            }
            Button { model.playing ? model.stop() : model.play() } label: {
                Label(model.playing ? "Stop" : "Listen", systemImage: model.playing ? "stop.fill" : "play.fill")
            }
        } header: {
            Text("Part")
        } footer: {
            Text("Listen plays it as the watch will: converted to its smaller sound format.")
        }
        Section {
            Group {
                if let p = installing {
                    ProgressRing(value: p).frame(width: 32, height: 32).frame(maxWidth: .infinity)
                } else {
                    Button("Put It on the Watch") { Task { await model.send(watch) } }
                        .buttonStyle(.primary)
                        .disabled(model.sending)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } footer: {
            Text("Then open Ringtone in Apps on the watch. It saves the sound and turns it on; tap the watch's screen to hear it.")
        }
    }

    @ViewBuilder private var sent: some View {
        Section {
            LabeledContent(model.sentName ?? "", value: model.isOn ? String(localized: "On") : onWatch ? String(localized: "Not on yet") : String(localized: "Not on the watch"))
            if let notice = model.notice {
                Text(notice).font(.footnote).foregroundStyle(.secondary)
            }
            if model.isOn {
                Button("Use the Watch's Own Ring") { Task { await model.useOwnRing() } }
                    .disabled(model.switching)
            } else if installing == nil {
                Button("Send Again") { Task { await model.sendAgain(watch) } }.disabled(model.sending)
            }
        } header: {
            Text("On the watch")
        } footer: {
            Text(model.isOn
                 ? "After the watch restarts it rings with its own ring until this phone connects to it, or until you open Ringtone on the watch. To delete the copied sounds, open Ringtone on the watch, turn the crown and tap."
                 : "Open Ringtone in Apps on the watch. It saves the sound and turns it on; tap the watch's screen to hear it.")
        }
    }

    /// The app was deleted while on: the copies of the watch's sounds stay in its storage.
    @ViewBuilder private var leftCopies: some View {
        Section {
            if let notice = model.notice, model.sentName == nil {
                Text(notice)
            }
            Text("The copied sounds are still in the watch's storage, up to about 110 KB. To delete them, put Ringtone on the watch again, open it, turn the crown and tap.")
                .foregroundStyle(.secondary)
        } header: {
            Text("Copied sounds")
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) {
                Text(Duration.seconds(value.wrappedValue), format: .units(allowed: [.minutes, .seconds], width: .abbreviated, fractionalPart: .show(length: 1)))
                    .monospacedDigit()
            }
            Slider(value: value, in: range)
                .tint(Color.fmcAccent)
                .accessibilityLabel(Text(title))
        }
    }

    private func fetch(_ item: PhotosPickerItem) async {
        fetching = true
        defer {
            fetching = false
            video = nil
        }
        do {
            guard let picked = try await item.loadTransferable(type: PickedVideo.self) else {
                model.problem = String(localized: "That video couldn't be opened.")
                return
            }
            await model.choose(picked.file, name: String(localized: "Sound from a video"), temporary: true)
        } catch {
            model.problem = String(localized: "That video couldn't be opened. If it is in iCloud, check the connection and try again.")
        }
    }

    /// The whole sound, the chosen part in the accent color.
    private struct Wave: View {
        let peaks: [Float]
        let from: Double
        let to: Double

        var body: some View {
            GeometryReader { space in
                let step = space.size.width / CGFloat(max(peaks.count, 1))
                HStack(alignment: .center, spacing: 0) {
                    ForEach(peaks.indices, id: \.self) { index in
                        let middle = (Double(index) + 0.5) / Double(peaks.count)
                        Capsule().fill(middle >= from && middle <= to ? Color.fmcAccent : Color.secondary.opacity(0.3))
                            .frame(width: step * 0.6, height: max(4, space.size.height * CGFloat(peaks[index])))
                            .frame(width: step)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}
