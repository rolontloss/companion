import UIKit
import UserNotifications
import WireKit

// Answers the running watch app's service requests (docs/miniapp-rpc.md) for as long as the app lives, foreground
// or woken by BLE in the background. Its own BLELink and K session, next to WatchModel.check's: every K host sees
// every K reply, so INFO and MSG from both go one at a time through KLock. A watchface install stops it (the stock
// session binds the watch) and starts it again after.
// ponytail: retries every 30 s while no watch is up (10 min on stock firmware); no CoreBluetooth state restoration,
// so a kill by the system ends it until the next launch.

/// One K exchange at a time across sessions: a reply carries no request id.
actor KLock {
    static let shared = KLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if busy { await withCheckedContinuation { waiters.append($0) } } else { busy = true }
    }

    func unlock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        await lock()
        defer { unlock() }
        return try await body()
    }
}

@MainActor final class RPCListener {
    static let shared = RPCListener()
    private var task: Task<Void, Never>?
    private var holds = WatchHolds()
    private var link: BLELink?
    /// The open K session while the link is up: Navigation sends on it.
    private var session: KSession?
    private var telling: Task<Void, Never>?
    /// slot → package name, from INFO
    private var apps: [Int: String] = [:]
    /// On figOS, whose apps have no slots: the one that asks now.
    private var caller = FigosCaller()
    /// What the watch can do, from the same read: PUSH and Weather's column card go only where it says so.
    private var capabilities = Capabilities.derived(stub: 1, model: modelWp2)
    /// The stub's release, from the same read: Ringtone's reports depend on it.
    private var stub: UInt32 = 1
    /// The Ringtone watch app's slot and header: its CRC tells which sound its reports are about.
    private var ringtoneHeader: (slot: Int, header: PackageHeader)?

    /// Nothing while an install, a face or a firmware update has the watch (`stop`), whoever asks.
    func start() {
        guard task == nil, holds.free else { return }
        task = Task {
            while !Task.isCancelled {
                let stock = await listen()
                try? await Task.sleep(for: stock ? .seconds(600) : .seconds(30))
            }
        }
    }

    /// Off until each `stop` has had its `resume`.
    func stop() {
        holds.take()
        task?.cancel()
        task = nil
        link?.disconnect()
        link = nil
    }

    func resume() {
        holds.release()
        start()
    }

    /// What WatchModel.check read: the apps by slot, and a loader on a watch that had none.
    func update(_ state: LoaderState?) {
        guard let state else { return }
        apps = state.apps.mapValues(\.name)
        ringtoneHeader = state.apps.first { $0.value.name == Ringtone.package }.map { ($0.key, $0.value) }
        (stub, capabilities) = (state.stub.version, state.capabilities)
        if task == nil { start() }
        // an app deleted while it rang with the owner's sound: switch the watch back
        Task { await RingtoneModel.shared.connected(state, restarted: false) { try await self.shell($0) } }
    }

    /// true: stock firmware, nothing to listen to.
    private func listen() async -> Bool {
        let link = BLELink()
        self.link = link
        var up = true
        link.onDisconnect = { up = false }
        defer {
            link.disconnect()
            if self.link === link { (self.link, self.session) = (nil, nil) }
        }
        do {
            try await link.connect()
            let (session, state) = try await KLock.shared.run { try await WatchModel.open(link) }
            guard let state else {
                DevLog.shared.log("stock firmware: not listening")
                return true
            }
            apps = state.apps.mapValues(\.name)
            ringtoneHeader = state.apps.first { $0.value.name == Ringtone.package }.map { ($0.key, $0.value) }
            (stub, capabilities) = (state.stub.version, state.capabilities)
            if self.link === link { self.session = session }
            // the watch is back (a restart, a reconnect): the Watch tab and Firmware page read it again
            WatchModel.shared.linkCameBack()
            // a restart put the watch's own ring back
            await RingtoneModel.shared.connected(state, restarted: true) { try await self.shell($0) }
            _ = try await KLock.shared.run { try await session.ping() } // registers: the stub sends us EVENTs
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            DevLog.shared.log(state.figos ? "listening (figOS)" : "listening")
            caller = FigosCaller()
            var card = CardSchedule()
            var clock = FigosClock()
            while up, !Task.isCancelled {
                if !state.figos { // figOS takes no PUSH: nothing to refresh
                    await runDueJobs(session)
                    await refreshWeatherCard(session, &card)
                } else {
                    await tellTime(session, &clock)
                }
                guard let m = try? await session.recvFrom(timeout: .seconds(5)) else { continue }
                await handle(m.data, slot: Int(m.slot), session)
            }
            DevLog.shared.log("link dropped")
        } catch {
            DevLog.shared.log("link: \(error.localizedDescription)")
        }
        return false
    }

    /// The watch apps' background jobs that are due, while the link is up: in the foreground and in the ~10 s a BLE
    /// wake gives. ponytail: no BGAppRefreshTask; it wakes without the link, and delivering needs it.
    private func runDueJobs(_ session: KSession) async {
        let now = Date.now
        for (package, jobs) in Jobs.shared.all {
            for j in jobs where j.due(now) {
                let generation = Jobs.shared.generation(package, j.id)
                Jobs.shared.ran(package, j.id, at: now) // first: a failing job waits its interval
                do {
                    let records = try await withDeadline(.seconds(8)) { @MainActor in
                        try await runJob(j, package: package, host: PhoneServices.shared)
                    }
                    await deliver(package, j, generation, records, session, now)
                } catch {
                    DevLog.shared.log("\(package) job \(j.id): \(error)")
                    Jobs.shared.record(package, String(j.id), String(localized: "Didn't run: \(error.localizedDescription)"),
                                       generation: generation)
                }
            }
        }
    }

    /// Writes a job's records to the app's widget card or start blob (PUSH, stub 8, cmf-watch-sdk docs/widget-push.md).
    /// `generation`: the job's count when the run started; a job replaced meanwhile keeps its own line.
    private func deliver(_ package: String, _ job: RefreshJob, _ generation: Int, _ records: [Data], _ session: KSession,
                         _ now: Date) async {
        let line = "\(package) job \(job.id)"
        // the one line the app's page shows for this job
        func outcome(_ text: String) { Jobs.shared.record(package, String(job.id), text, at: now, generation: generation) }
        guard let data = job.pushData(records) else {
            outcome(String(localized: "Ran, with nothing to show on the watch."))
            return DevLog.shared.log("\(line): nothing to push (\(records.count) records)")
        }
        guard capabilities.features.contains(.push) else {
            outcome(String(localized: "Not sent: the watch's firmware is too old for it. Update it in Settings, Firmware."))
            return DevLog.shared.log("\(line): the watch takes no PUSH")
        }
        guard let slot = apps.first(where: { $0.value == package })?.key else {
            outcome(String(localized: "Not sent: the app isn't on the watch."))
            return DevLog.shared.log("\(line): not on the watch")
        }
        do {
            switch try await KLock.shared.run({ try await push(session, slot: slot, kind: job.target, data: data) }) {
            case .ok:
                outcome(String(localized: "Sent to the watch."))
                DevLog.shared.log("\(line): pushed to slot \(slot)")
            case .later(let ms):
                // due again once the watch takes a write for this slot
                Jobs.shared.ran(package, job.id, at: now + Double(ms) / 1000 - Double(job.minutes * 60), generation: generation)
                outcome(String(localized: "The watch got an update for this app less than a minute ago. It runs again in a minute."))
            case .refused(let s):
                outcome(String(localized: "Not sent: \(WireError.refused(s).localizedDescription)"))
                DevLog.shared.log("\(line): push refused (\(s))")
            }
        } catch {
            outcome(String(localized: "Not sent: \(error.localizedDescription)"))
            DevLog.shared.log("\(line): push failed: \(error)")
        }
    }

    /// The phone's time and zone to figOS (docs/miniapp-rpc.md, "The time"). An older figOS drops it.
    private func tellTime(_ session: KSession, _ clock: inout FigosClock) async {
        let offset = TimeZone.current.secondsFromGMT()
        guard clock.due(now: .now, offset: offset) else { return }
        do {
            try await KLock.shared.run {
                try Task.checkCancellation() // an install held the lock
                try await session.send(figosTime(.now, offset: offset))
            }
            clock.settle(sent: true, now: .now, offset: offset)
            DevLog.shared.log("told figOS the time")
        } catch {
            clock.settle(sent: false, now: .now, offset: offset)
            DevLog.shared.log("time not sent: \(error)")
        }
    }

    /// Weather's widget card (docs/miniapp-rpc.md, "Weather's card"): on connect and when the hour changes, in the
    /// foreground and in the wakes this loop gets anyway. No prompt, no location fix, no INFO: that would drop an
    /// install another host has open, so the slot is from the read on connect.
    private func refreshWeatherCard(_ session: KSession, _ card: inout CardSchedule) async {
        let now = Date.now
        guard let hour = Calendar.current.dateInterval(of: .hour, for: now)?.start, card.due(hour: hour, now: now),
              cardSlot() != nil else { return }
        let bg = UIApplication.shared.beginBackgroundTask(withName: "weather-card")
        defer { UIApplication.shared.endBackgroundTask(bg) }
        guard let data = await PhoneServices.shared.weatherCardRecord() else {
            card.settle(nil, card: nil, hour: hour, now: .now)
            Jobs.shared.record(weatherPackage, "card", String(localized: "No forecast from the phone. It tries again in 5 minutes."))
            return DevLog.shared.log("weather card: no forecast")
        }
        // the fetch took a while: an install may have stopped us, the app or its grant may be gone
        guard !Task.isCancelled, let slot = cardSlot(), !card.unchanged(data, hour: hour) else { return }
        do {
            let result = try await KLock.shared.run {
                try Task.checkCancellation() // an install held the lock
                return try await push(session, slot: slot, kind: .widget, data: data)
            }
            card.settle(result, card: data, hour: hour, now: .now)
            let text = switch result {
            case .ok: String(localized: "Sent to the watch.")
            case .later: String(localized: "The watch got an update for this app less than a minute ago. It tries again in a minute.")
            case .refused(let s): String(localized: "Not sent: \(WireError.refused(s).localizedDescription)")
            }
            Jobs.shared.record(weatherPackage, "card", text)
            DevLog.shared.log("weather card to slot \(slot): \(result)")
        } catch {
            card.settle(nil, card: data, hour: hour, now: .now)
            Jobs.shared.record(weatherPackage, "card", String(localized: "Not sent: \(error.localizedDescription)"))
            DevLog.shared.log("weather card: push failed: \(error)")
        }
    }

    /// Where the card may go now; nil also while the watch installs a firmware.
    private func cardSlot() -> Int? {
        guard !WatchModel.shared.installing else { return nil }
        let phone = PhoneServices.shared
        let granted = phone.grants(weatherPackage)["weather"] == true && phone.osAllowed("weather")
        return weatherCardSlot(capabilities: capabilities, apps: apps, granted: granted)
    }

    /// Tells the watch app `package`, if it's the one on the screen, that its settings changed on the phone: once for
    /// the several calls of one Save. Otherwise nothing: an app reads its settings when it starts.
    func changed(_ package: String) {
        telling?.cancel()
        telling = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let session else { return }
            do {
                let (slot, flags) = try await KLock.shared.run { try await session.ping() }
                // bit 0 takes messages, bit 1 paused: `send` would wait for it with the lock held
                let figos = slot == figosSlot
                guard flags & 3 == 1, figos || apps[Int(slot)] == package else { return }
                try await KLock.shared.run { try await session.send(figos ? figosChanged(package) : rpcChanged) }
                DevLog.shared.log("\(package): told its settings changed")
            } catch {
                DevLog.shared.log("\(package): settings changed, not told: \(error)")
            }
        }
    }

    /// figOS's find-phone tile (docs/miniapp-rpc.md, "Find my phone"). It asks nobody: the owner taps it on the watch.
    private func ring(_ on: Bool, _ session: KSession) async {
        let bg = UIApplication.shared.beginBackgroundTask(withName: "find")
        defer { UIApplication.shared.endBackgroundTask(bg) }
        let rings = await PhoneServices.shared.find(on)
        guard on else { return DevLog.shared.log("find phone: stopped") }
        do {
            try await KLock.shared.run { try await session.send(figosFind(rings)) }
            DevLog.shared.log("find phone: \(rings ? "rings" : "notifications are off")")
        } catch {
            DevLog.shared.log("find phone: answer not sent: \(error)")
        }
    }

    /// What came of a send to a watch app.
    enum Delivery: Equatable {
        case sent
        /// no K session: the watch is out of reach or the companion's link is down
        case noWatch
        /// the watch's app list has no such app
        case notInstalled
        /// the watch answered that the app isn't the one open
        case notOpen
        /// the app is paused (a call or an alert covers it) or its inbox stayed full for 10 s
        case busy
        case failed
    }

    /// The watch is connected (a K session is open).
    var connected: Bool { session != nil }

    /// Whether `package` is on the watch; nil before the app list was read.
    func installed(_ package: String) -> Bool? {
        apps.isEmpty ? nil : apps.values.contains(package)
    }

    /// App messages to the running watch app `package` (Navigation's turns to Vela Nav, Ringtone's switch-off).
    @discardableResult
    func sendToApp(_ package: String, _ messages: [Data]) async -> Delivery {
        guard let session else { return .noWatch }
        guard let slot = apps.first(where: { $0.value == package })?.key else { return .notInstalled }
        do {
            // to that app's slot only: another app open on the watch answers NO_APP instead of getting them
            try await KLock.shared.run {
                for m in messages { try await session.send(m, slot: UInt8(slot)) }
            }
            return .sent
        } catch WireError.noApp {
            return .notOpen
        } catch WireError.refused {
            return .busy
        } catch {
            DevLog.shared.log("\(package): send failed: \(error)")
            return .failed
        }
    }

    /// Lines for the watch's debug shell (Ringtone's switch), one at a time; no reply is read.
    func shell(_ lines: [String]) async throws {
        guard let link else { throw Ringtone.Failure(message: String(localized: "The watch isn't connected. Keep it next to the phone, then try again.")) }
        for line in lines {
            try await link.write(Uuid.shellWrite, Data((line + "\r\n").utf8))
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func handle(_ message: Data, slot: Int, _ session: KSession) async {
        // Vela Nav's own protocol: its asks go to Navigation
        if message.starts(with: Data("n1".utf8)) {
            if apps[slot] == nil, let state = try? await KLock.shared.run({ try await readLoader(session) }) {
                apps = state.apps.mapValues(\.name)
            }
            if apps[slot] == Navigator.package { Navigator.shared.receive(message) }
            return
        }
        // the Ringtone watch app's word on its copies and whether the watch rings with the owner's sound; the
        // package it came from (its header CRC) says which sound that is
        if message.starts(with: Data("r2".utf8)) {
            if ringtoneHeader?.slot != slot || apps[slot] != Ringtone.package,
               let state = try? await KLock.shared.run({ try await readLoader(session) }) {
                apps = state.apps.mapValues(\.name)
                ringtoneHeader = state.apps.first { $0.value.name == Ringtone.package }.map { ($0.key, $0.value) }
            }
            if apps[slot] == Ringtone.package, let header = ringtoneHeader, header.slot == slot {
                RingtoneModel.shared.received(message, app: header.header, stub: stub)
            }
            return
        }
        guard message.starts(with: rpcPrefix) else { return }
        let figos = slot == Int(figosSlot)
        if figos, let on = parseFigosFind(message) { return await ring(on, session) }
        let named = figos ? caller.package(of: message) : nil
        if figos, named == nil { return }
        // the ~10 s a BLE wake gives, kept until the reply is out
        let bg = UIApplication.shared.beginBackgroundTask(withName: "rpc")
        defer { UIApplication.shared.endBackgroundTask(bg) }
        if !figos, apps[slot] == nil, let state = try? await KLock.shared.run({ try await readLoader(session) }) {
            apps = state.apps.mapValues(\.name)
        }
        let package = named ?? apps[slot], who = package ?? "slot \(slot)"
        // empty: a part of http.request or a chunk of audio.transcribe before the last
        let methodByte: UInt8? = message.count > 4 ? message[message.startIndex + 4] : nil
        // finish of audio.transcribe uploads to Hosted: up to 25 s, inside the 30 s the background task gives
        let deadline: Duration = methodByte == RPCMethod.audio ? .seconds(30) : .seconds(7)
        guard let out = await answer(message, package: package, host: PhoneServices.shared, deadline: deadline), !out.isEmpty else { return }
        // "R1Q id method …" in, "R1A id status index total" out
        let method = methodByte.flatMap { DevLog.methods[$0] } ?? "?"
        let status = out.first.flatMap { $0.count > 4 ? Int($0[$0.startIndex + 4]) : nil }
            .map { $0 < DevLog.statuses.count ? DevLog.statuses[$0] : "\($0)" } ?? "?"
        do {
            try await KLock.shared.run {
                for m in out { try await session.send(m) }
            }
            DevLog.shared.log("\(who) \(method) → \(status), \(out.count) msg")
        } catch {
            DevLog.shared.log("\(who) \(method) → \(status), send failed: \(error)")
        }
    }
}

/// Starts the listener at launch (a background launch has no scene) and opens the asking app's page from the ask notification.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        HomeService.shared.startIfWanted() // loads the homes before a watch app asks, also in a background launch
        RPCListener.shared.start()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                               queue: .main) { _ in
            Task { @MainActor in await PhoneServices.shared.refresh(within: .seconds(10)) }
        }
        return true
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let info = r.notification.request.content.userInfo
        if let kind = info["nav.start"] as? String {
            await MainActor.run { Navigator.shared.startFromNotification(kind) }
            return
        }
        if let token = info["home.action"] as? String {
            await HomeService.shared.tapped(token)
            return
        }
        let package = info["package"] as? String
        await MainActor.run { Permissions.shared.open = package }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter,
                                willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound] // a watch app's notify with its sound, also while the companion is open
    }
}
