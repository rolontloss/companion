import HomeKit
import UIKit
import UserNotifications
import WireKit

// Apple Home for watch apps (docs/miniapp-rpc.md, "0xA0–0xA4 Home"): the primary home's rooms, the controls in them
// (one per service of an accessory), its scenes, and the writes. HomeKit lets an app read and change accessories only
// while it is in the foreground; in the background a refused write becomes a notification that does it when tapped
// (OPEN_PHONE). Every HomeKit call is logged to DevLog with the app state and HomeKit's error code, never a name: that
// log is how to check the background behaviour on a real phone.
// The choice of services and characteristics follows figOS's Home example (link/examples/home, Apache-2.0).

@MainActor final class HomeService: NSObject {
    static let shared = HomeService()
    private static let idsKey = "home-ids", wantedKey = "home-wanted"
    /// How long a write may take before the watch is told the outcome is unknown.
    static let writeTimeout: Duration = .seconds(5)

    private var manager: HMHomeManager?
    private var loaded = false
    /// Callers of `ready` waiting for the homes to load.
    private var waiters: [@Sendable (Bool) -> Void] = []
    private var ids: HomeIDs
    /// Writes waiting for a tap on their notification, by token.
    private var pending: [String: (action: Pending, at: Date)] = [:]

    enum Pending {
        case set(UInt16, HomeWrite)
        case scene(UInt16)
    }

    override init() {
        ids = UserDefaults.standard.data(forKey: Self.idsKey).flatMap { try? JSONDecoder().decode(HomeIDs.self, from: $0) }
            ?? HomeIDs()
        super.init()
    }

    // MARK: access

    /// At launch: only once the user allowed Home for an app, so the OS prompt never comes on its own.
    func startIfWanted() {
        if UserDefaults.standard.bool(forKey: Self.wantedKey) { start() }
    }

    /// Allow on an app's page: makes the manager, which asks iOS for Home data the first time.
    func start() {
        UserDefaults.standard.set(true, forKey: Self.wantedKey)
        guard manager == nil else { return }
        let m = HMHomeManager()
        m.delegate = self
        manager = m
    }

    /// Not refused: iOS says its answer only a moment after the manager is made, and `ready` waits for that.
    var authorized: Bool {
        guard let s = manager?.authorizationStatus else { return false }
        return s.contains(.authorized) || !s.contains(.determined)
    }

    private var live: Bool { UIApplication.shared.applicationState == .active }
    private var state: HomeState { HomeState(live: live, fahrenheit: Locale.current.measurementSystem == .us) }
    /// iOS has had no primary home since 16.1 (`primaryHome` is deprecated and not kept up), so the first one: with a
    /// single home, the home.
    private var home: HMHome? { manager?.homes.first }

    /// The homes, waiting up to 3 s for HomeKit to load them; OPEN_PHONE when it hasn't (a background launch).
    private func ready() async throws -> HMHome {
        guard manager != nil else { throw RPCStatus.unavailable }
        if !loaded {
            _ = await Self.first(within: .seconds(3), else: false) { done in self.waiters.append(done) }
            if !loaded {
                DevLog.shared.log("home: not loaded in 3 s")
                throw live ? RPCStatus.unavailable : RPCStatus.openPhone
            }
        }
        guard let home else { throw RPCStatus.unavailable }
        return home
    }

    private func flushWaiters() {
        let w = waiters
        waiters = []
        w.forEach { $0(true) }
    }

    // MARK: ids

    private func id(_ prefix: String, _ uuid: UUID) -> UInt16 {
        let before = ids
        let id = ids.id(prefix + uuid.uuidString)
        if ids != before, let data = try? JSONEncoder().encode(ids) { UserDefaults.standard.set(data, forKey: Self.idsKey) }
        return id
    }

    // MARK: reading

    private static let kinds: [String: HomeKind] = [
        HMServiceTypeLightbulb: .light, HMServiceTypeSwitch: .switch, HMServiceTypeOutlet: .outlet, HMServiceTypeFan: .fan,
        HMServiceTypeThermostat: .thermostat, HMServiceTypeLockMechanism: .lock, HMServiceTypeGarageDoorOpener: .garage,
        HMServiceTypeDoor: .door, HMServiceTypeWindow: .window, HMServiceTypeWindowCovering: .blind,
        HMServiceTypeTemperatureSensor: .temperature, HMServiceTypeHumiditySensor: .humidity,
        HMServiceTypeContactSensor: .contact, HMServiceTypeMotionSensor: .motion, HMServiceTypeLeakSensor: .leak,
        HMServiceTypeSmokeSensor: .smoke,
    ]

    /// The services the watch shows, in a stable order: by accessory name, then the accessory's own order.
    private func services(_ home: HMHome, room: HMRoom?) -> [HMService] {
        let whole = home.roomForEntireHome().uniqueIdentifier
        return home.accessories
            .filter { a in
                guard let room else { return true }
                return (a.room?.uniqueIdentifier ?? whole) == room.uniqueIdentifier
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .flatMap { a in a.services.filter { Self.kinds[$0.serviceType] != nil } }
    }

    private func char(_ s: HMService, _ type: String) -> HMCharacteristic? {
        s.characteristics.first { $0.characteristicType == type }
    }

    private func int(_ c: HMCharacteristic?) -> Int? { (c?.value as? NSNumber)?.intValue }
    private func num(_ c: HMCharacteristic?) -> Double? { (c?.value as? NSNumber)?.doubleValue }
    private func writable(_ c: HMCharacteristic?) -> Bool { c?.properties.contains(HMCharacteristicPropertyWritable) == true }

    /// What the watch's write `power` changes, and the value it writes for on/off.
    private func powerTarget(_ s: HMService, _ kind: HomeKind) -> (HMCharacteristic, (Bool) -> Int)? {
        switch kind {
        case .light, .switch, .outlet:
            return char(s, HMCharacteristicTypePowerState).map { ($0, { $0 ? 1 : 0 }) }
        case .fan:
            return (char(s, HMCharacteristicTypePowerState) ?? char(s, HMCharacteristicTypeActive)).map { ($0, { $0 ? 1 : 0 }) }
        case .lock: return char(s, HMCharacteristicTypeTargetLockMechanismState).map { ($0, { $0 ? 1 : 0 }) }
        case .garage: return char(s, HMCharacteristicTypeTargetDoorState).map { ($0, { $0 ? 0 : 1 }) } // 0 open
        case .door, .window, .blind: return char(s, HMCharacteristicTypeTargetPosition).map { ($0, { $0 ? 100 : 0 }) }
        default: return nil
        }
    }

    /// What the watch's write `level` changes, and its scale to the watch's unit (×10 for °C).
    private func levelTarget(_ s: HMService, _ kind: HomeKind) -> (HMCharacteristic, Double)? {
        switch kind {
        case .light: char(s, HMCharacteristicTypeBrightness).map { ($0, 1) }
        case .fan: char(s, HMCharacteristicTypeRotationSpeed).map { ($0, 1) }
        case .door, .window, .blind: char(s, HMCharacteristicTypeTargetPosition).map { ($0, 1) }
        case .thermostat: char(s, HMCharacteristicTypeTargetTemperature).map { ($0, 10) }
        default: nil
        }
    }

    private func control(_ s: HMService) -> HomeControl? {
        guard let kind = Self.kinds[s.serviceType], let a = s.accessory else { return nil }
        var c = HomeControl(id: id("c:", s.uniqueIdentifier), kind: kind,
                            name: s.name.isEmpty || s.name == a.name || s.isPrimaryService ? a.name : s.name)
        c.reachable = a.isReachable
        let power = powerTarget(s, kind)
        c.switchable = power.map { writable($0.0) } ?? false
        // the characteristic that says on/off for this kind, and its reading
        var primary: HMCharacteristic?
        switch kind {
        case .light, .switch, .outlet, .fan:
            primary = char(s, HMCharacteristicTypePowerState) ?? char(s, HMCharacteristicTypeActive)
            c.on = int(primary) == 1
            if kind == .outlet { c.state = int(char(s, HMCharacteristicTypeOutletInUse)) ?? 0 }
        case .lock:
            primary = char(s, HMCharacteristicTypeCurrentLockMechanismState)
            c.state = int(primary) ?? 3
            c.on = c.state == 1
            c.attention = c.state == 2
        case .garage:
            primary = char(s, HMCharacteristicTypeCurrentDoorState)
            c.state = int(primary) ?? 1
            c.on = c.state != 1
            c.attention = int(char(s, HMCharacteristicTypeObstructionDetected)) == 1
        case .door, .window, .blind:
            primary = char(s, HMCharacteristicTypeCurrentPosition)
            c.now = int(primary) ?? 0
            c.on = c.now > 0
            c.state = int(char(s, HMCharacteristicTypePositionState)) ?? 2
            c.attention = int(char(s, HMCharacteristicTypeObstructionDetected)) == 1
        case .thermostat, .temperature:
            primary = char(s, HMCharacteristicTypeCurrentTemperature)
            c.now = Int(((num(primary) ?? 0) * 10).rounded())
            if kind == .thermostat { c.state = int(char(s, HMCharacteristicTypeCurrentHeatingCooling)) ?? 0 }
        case .humidity:
            primary = char(s, HMCharacteristicTypeCurrentRelativeHumidity)
            c.now = Int((num(primary) ?? 0).rounded())
        case .contact:
            primary = char(s, HMCharacteristicTypeContactState)
            c.on = int(primary) == 1 // 1: not detected, so open
        case .motion:
            primary = char(s, HMCharacteristicTypeMotionDetected)
            c.on = int(primary) == 1
        case .leak:
            primary = char(s, HMCharacteristicTypeLeakDetected)
            c.on = int(primary) == 1
        case .smoke:
            primary = char(s, HMCharacteristicTypeSmokeDetected)
            c.on = int(primary) == 1
        }
        c.known = primary?.value != nil
        if let (lc, scale) = levelTarget(s, kind), writable(lc) {
            let md = lc.metadata
            c.level = Int(((num(lc) ?? md?.minimumValue?.doubleValue ?? 0) * scale).rounded())
            c.min = Int(((md?.minimumValue?.doubleValue ?? 0) * scale).rounded())
            c.max = Int(((md?.maximumValue?.doubleValue ?? 100) * scale).rounded())
            c.step = max(1, Int(((md?.stepValue?.doubleValue ?? 1) * scale).rounded()))
        }
        return c
    }

    /// While on screen: every value the watch shows read now (at most 3 s). In the background one read is tried and
    /// its outcome logged (the background check), and the cached values answer.
    private func refresh(_ services: [HMService]) async {
        let chars = services.filter { $0.accessory?.isReachable == true }.flatMap(\.characteristics)
            .filter { $0.properties.contains(HMCharacteristicPropertyReadable) }
        let fg = live
        let some = fg ? chars : Array(chars.prefix(1))
        guard !some.isEmpty else { return }
        let reads = Reads(left: some.count)
        _ = await Self.first(within: .seconds(3), else: false) { done in
            for c in some {
                c.readValue { e in
                    let code = (e as NSError?)?.code
                    Task { @MainActor in
                        if let code { reads.codes.append(code) }
                        reads.left -= 1
                        if reads.left == 0 { done(true) }
                    }
                }
            }
        }
        let failures = reads.codes
        if !fg || !failures.isEmpty {
            DevLog.shared.log("home read \(some.count): \(failures.isEmpty ? "ok" : "errors \(Set(failures).sorted())")")
        }
    }

    func rooms() async throws -> (HomeState, [HomeRoom]) {
        let h = try await ready()
        let whole = h.roomForEntireHome()
        return (state, (h.rooms + [whole]).compactMap { r in
            let cs = services(h, room: r).compactMap(control)
            guard !cs.isEmpty else { return nil }
            return HomeRoom(id: id("r:", r.uniqueIdentifier), count: cs.count, on: cs.filter { $0.kind.power && $0.on }.count,
                            name: r.name)
        })
    }

    func controls(room: UInt16) async throws -> (HomeState, [HomeControl]) {
        let h = try await ready()
        guard let r = (h.rooms + [h.roomForEntireHome()]).first(where: { id("r:", $0.uniqueIdentifier) == room }) else {
            return (state, [])
        }
        let list = services(h, room: r)
        await refresh(list)
        return (state, list.compactMap(control))
    }

    private func isSecure(_ set: HMActionSet) -> Bool {
        set.actions.contains { act in
            guard let w = act as? HMCharacteristicWriteAction<NSCopying>, let s = w.characteristic.service else { return false }
            return Self.kinds[s.serviceType]?.secure == true
        }
    }

    func scenes() async throws -> (HomeState, [HomeScene]) {
        let h = try await ready()
        return (state, h.actionSets.map { HomeScene(id: id("s:", $0.uniqueIdentifier), secure: isSecure($0), name: $0.name) })
    }

    private func service(_ cid: UInt16) -> HMService? {
        guard let key = ids.key(cid), key.hasPrefix("c:"), let h = home else { return nil }
        return services(h, room: nil).first { "c:" + $0.uniqueIdentifier.uuidString == key }
    }

    private func actionSet(_ sid: UInt16) -> HMActionSet? {
        guard let key = ids.key(sid), key.hasPrefix("s:") else { return nil }
        return home?.actionSets.first { "s:" + $0.uniqueIdentifier.uuidString == key }
    }

    func control(_ cid: UInt16) -> HomeControl? { service(cid).flatMap(control) }

    func scene(_ sid: UInt16) -> HomeScene? {
        actionSet(sid).map { HomeScene(id: sid, secure: isSecure($0), name: $0.name) }
    }

    // MARK: writing

    /// The value HomeKit takes for `v` in the characteristic's own unit: clamped, on its step, typed by its format.
    private func value(_ v: Double, for c: HMCharacteristic) -> Any {
        let md = c.metadata
        var x = v
        if let lo = md?.minimumValue?.doubleValue { x = max(x, lo) }
        if let hi = md?.maximumValue?.doubleValue { x = min(x, hi) }
        if let st = md?.stepValue?.doubleValue, st > 0 {
            let base = md?.minimumValue?.doubleValue ?? 0
            x = base + ((x - base) / st).rounded() * st
        }
        switch md?.format {
        case HMCharacteristicMetadataFormatBool: return x != 0
        case HMCharacteristicMetadataFormatFloat: return NSNumber(value: x)
        default: return NSNumber(value: Int(x.rounded()))
        }
    }

    private enum Done { case ok, failed(Int), late }

    /// One HomeKit call with the write timeout.
    private func timed(_ op: (@escaping @Sendable (Error?) -> Void) -> Void) async -> Done {
        await Self.first(within: Self.writeTimeout, else: .late) { done in
            op { e in done(e.map { .failed(($0 as NSError).code) } ?? .ok) }
        }
    }

    /// What `start` answers through the `done` it is given, or `fallback` once `limit` has passed, whichever comes
    /// first; returns then, without waiting for the other (a HomeKit call may never answer).
    private static func first<T: Sendable>(within limit: Duration, else fallback: T,
                                           _ start: (@escaping @Sendable (T) -> Void) -> Void) async -> T {
        await withCheckedContinuation { (k: CheckedContinuation<T, Never>) in
            let once = Once(k)
            start { v in Task { @MainActor in once.resume(v) } }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.resume(fallback)
            }
        }
    }

    /// A continuation resumed by the first of its answers only.
    @MainActor private final class Once<T: Sendable> {
        private var k: CheckedContinuation<T, Never>?
        init(_ k: CheckedContinuation<T, Never>) { self.k = k }
        func resume(_ v: T) {
            k?.resume(returning: v)
            k = nil
        }
    }

    /// The reads of one refresh: failures so far and how many are still out.
    @MainActor private final class Reads {
        var codes: [Int] = []
        var left: Int
        init(left: Int) { self.left = left }
    }

    /// `HMError` 80: in the foreground a missing entitlement; in the background "Handler does not support background
    /// access", the refusal this whole OPEN_PHONE path is for.
    private func outcome(_ d: Done, what: String, background: Bool) throws {
        switch d {
        case .ok:
            DevLog.shared.log("home \(what): ok")
        case .late:
            DevLog.shared.log("home \(what): no answer in 5 s")
            throw RPCStatus.unknown
        case .failed(let code):
            DevLog.shared.log("home \(what): HomeKit error \(code)")
            throw background ? RPCStatus.openPhone : RPCStatus.unavailable
        }
    }

    func set(_ cid: UInt16, _ write: HomeWrite, package: String) async throws -> (HomeState, HomeControl) {
        _ = try await ready()
        guard let s = service(cid), let kind = Self.kinds[s.serviceType], let a = s.accessory else { throw RPCStatus.badRequest }
        let bg = !live
        do {
            switch write {
            case .power(let on):
                guard let (c, v) = powerTarget(s, kind) else { throw RPCStatus.badRequest }
                try outcome(await timed { c.writeValue(self.value(Double(v(on)), for: c), completionHandler: $0) },
                            what: "set power", background: bg)
            case .level(let lv):
                guard let (c, scale) = levelTarget(s, kind) else { throw RPCStatus.badRequest }
                try outcome(await timed { c.writeValue(self.value(Double(lv) / scale, for: c), completionHandler: $0) },
                            what: "set level", background: bg)
                // a light or fan set above 0 comes on, as in Home
                if lv > 0, [.light, .fan].contains(kind), let p = char(s, HMCharacteristicTypePowerState), int(p) != 1 {
                    try outcome(await timed { p.writeValue(true, completionHandler: $0) }, what: "set power", background: bg)
                }
            }
        } catch RPCStatus.openPhone {
            ask(.set(cid, write), title: title(write, kind: kind, name: a.name == s.name || s.isPrimaryService ? a.name : s.name))
            throw RPCStatus.openPhone
        }
        guard let after = control(s) else { throw RPCStatus.unavailable }
        return (state, after)
    }

    func run(_ sid: UInt16, package: String) async throws -> HomeState {
        let h = try await ready()
        guard let set = actionSet(sid) else { throw RPCStatus.badRequest }
        do {
            try outcome(await timed { h.executeActionSet(set, completionHandler: $0) }, what: "run scene", background: !live)
        } catch RPCStatus.openPhone {
            ask(.scene(sid), title: String(localized: "Run \(set.name)"))
            throw RPCStatus.openPhone
        }
        return state
    }

    private func title(_ w: HomeWrite, kind: HomeKind, name: String) -> String {
        switch (w, kind) {
        case (.power(let on), .lock): on ? String(localized: "Lock \(name)") : String(localized: "Unlock \(name)")
        case (.power(let on), .garage), (.power(let on), .door), (.power(let on), .window), (.power(let on), .blind):
            on ? String(localized: "Open \(name)") : String(localized: "Close \(name)")
        case (.power(let on), _): on ? String(localized: "Turn on \(name)") : String(localized: "Turn off \(name)")
        case (.level(let v), .thermostat):
            String(localized: "Set \(name) to \(Measurement(value: Double(v) / 10, unit: UnitTemperature.celsius).formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(0)))))")
        case (.level(let v), _): String(localized: "Set \(name) to \(v)%")
        }
    }

    // MARK: the notification that does a refused write

    /// Posts "Turn on Floor Lamp" on the phone; a tap opens the companion, which does it (within 2 minutes).
    private func ask(_ action: Pending, title: String) {
        let token = UUID().uuidString
        pending = pending.filter { Date.now.timeIntervalSince($0.value.at) < 120 }
        pending[token] = (action, .now)
        let n = UNMutableNotificationContent()
        n.title = title
        n.body = String(localized: "From your watch. Tap to do it now.")
        n.userInfo = ["home.action": token]
        n.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "home-\(token)", content: n, trigger: nil))
        DevLog.shared.log("home: asked on the phone")
    }

    /// The notification was tapped: the companion is in front now, so HomeKit takes the write.
    func tapped(_ token: String) async {
        guard let (action, at) = pending.removeValue(forKey: token) else { return }
        guard Date.now.timeIntervalSince(at) < 120 else { return DevLog.shared.log("home: tap after 2 min, not done") }
        // the app may still be coming to the front
        for _ in 0..<20 where !live { try? await Task.sleep(for: .milliseconds(100)) }
        do {
            switch action {
            case .set(let cid, let w): _ = try await set(cid, w, package: "")
            case .scene(let sid): _ = try await run(sid, package: "")
            }
        } catch {
            DevLog.shared.log("home: tapped write failed: \(error)")
        }
    }
}

extension HomeService: HMHomeManagerDelegate {
    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        MainActor.assumeIsolated {
            loaded = true
            flushWaiters()
            DevLog.shared.log("home: loaded \(manager.homes.count) homes")
        }
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        MainActor.assumeIsolated { DevLog.shared.log("home: authorization \(status.rawValue)") }
    }
}
