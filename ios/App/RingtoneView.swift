import AVFoundation
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WireKit

// The owner's own call ringtone on a Watch 3 Pro (WireKit Ringtone): a video or a sound file, cut to 1-10 s,
// converted as the watch keeps its sounds and sent inside the store's Ringtone watch app. The watch app saves it and
// switches the watch over when it is opened; after a restart RPCListener switches it again on connect.

@MainActor @Observable final class RingtoneModel {
    static let shared = RingtoneModel()

    /// Picked on this phone, not sent yet: the sound at 16 kHz, its name and the drawing.
    private(set) var samples: [Float]?
    private(set) var name = ""
    private(set) var peaks: [Float] = []
    private(set) var reading = false
    private(set) var playing = false
    private(set) var sending = false
    var problem: String?
    var start = 0.0 { didSet { if start != oldValue { stop() } } }
    var length = 5.0 { didSet { if length != oldValue { stop() } } }

    /// The ringtone sent last, and whether the watch app said the watch rings with it.
    private(set) var sentName: String? { didSet { UserDefaults.standard.set(sentName, forKey: "ringtone-name") } }
    private(set) var isOn: Bool { didSet { UserDefaults.standard.set(isOn, forKey: "ringtone-on") } }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playEnd: Task<Void, Never>?

    private init() {
        sentName = UserDefaults.standard.string(forKey: "ringtone-name")
        isOn = UserDefaults.standard.bool(forKey: "ringtone-on")
    }

    var duration: Double { Double(samples?.count ?? 0) / Double(Ringtone.sampleRate) }
    var longest: Double { min(Ringtone.lengths.upperBound, duration) }
    var latestStart: Double { max(0, duration - length) }

    /// The stored sound that was sent last, kept for its CRC (what the watch app reports) and a second send.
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
    /// first free one of the watch's 16 or 24).
    func send(_ watch: WatchModel) async {
        guard !sending else { return }
        stop()
        sending = true
        defer { sending = false }
        do {
            let sound = Ringtone.stored(try converted())
            let package = try Ringtone.package(try await watchApp(), with: sound)
            try sound.write(to: Self.file, options: .atomic)
            (sentName, isOn) = (name, false)
            if await install(package, watch) { samples = nil }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Sends the kept ringtone again, as it was sent.
    func sendAgain(_ watch: WatchModel) async {
        guard !sending, let sound = try? Data(contentsOf: Self.file) else { return }
        sending = true
        defer { sending = false }
        do {
            let package = try Ringtone.package(try await watchApp(), with: sound)
            _ = await install(package, watch)
        } catch {
            problem = error.localizedDescription
        }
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

    /// The watch app's "r1": on only for the ringtone this phone sent last.
    func received(_ message: Data) {
        guard let report = Ringtone.report(message) else { return }
        let kept = (try? Data(contentsOf: Self.file)).map(crc32)
        isOn = report.on && report.crc == kept
        DevLog.shared.log("ringtone: watch app says \(report.on ? "on" : "off")\(isOn == report.on ? "" : ", not this phone's")")
    }

    /// A watch that connects has its own ring after a restart: the shell lines switch it again. Only on a Watch 3 Pro
    /// with the patched firmware (its stub, so 1.0.1.77) whose Ringtone app is still there and said it saved
    /// everything (`isOn`).
    func connected(_ state: LoaderState, shell: ([String]) async throws -> Void) async {
        guard isOn else { return }
        guard state.stub.model == modelWp3, state.apps.values.contains(where: { $0.name == Ringtone.package }) else {
            isOn = false // the app was deleted: its files may be gone with it, so the phone stops switching
            return
        }
        do {
            try await shell(Ringtone.switchCommands(own: true))
            DevLog.shared.log("ringtone: switched on after connect")
        } catch {
            DevLog.shared.log("ringtone: switch failed: \(error)")
        }
    }

    func useOwnRing() async {
        do {
            try await RPCListener.shared.shell(Ringtone.switchCommands(own: false))
            isOn = false
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct RingtoneView: View {
    @Environment(WatchModel.self) private var watch
    @State private var model = RingtoneModel.shared
    @State private var video: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var fetching = false
    @State private var switching = false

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
            Text("Then open Ringtone in Apps on the watch. It saves the sound, plays it once and turns it on.")
        }
    }

    @ViewBuilder private var sent: some View {
        Section {
            LabeledContent(model.sentName ?? "", value: model.isOn ? String(localized: "On") : onWatch ? String(localized: "Not on yet") : String(localized: "Not on the watch"))
            if model.isOn {
                Button("Use the Watch's Own Ring") {
                    switching = true
                    Task {
                        await model.useOwnRing()
                        switching = false
                    }
                }
                .disabled(switching)
            } else if installing == nil {
                Button("Send Again") { Task { await model.sendAgain(watch) } }.disabled(model.sending)
            }
        } header: {
            Text("On the watch")
        } footer: {
            Text(model.isOn
                 ? "After the watch restarts it rings with its own ring until this phone connects to it, or until you open Ringtone on the watch."
                 : "Open Ringtone in Apps on the watch. It saves the sound, plays it once and turns it on.")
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
