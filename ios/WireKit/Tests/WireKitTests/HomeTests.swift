import Foundation
import Testing
@testable import WireKit

// Home (docs/miniapp-rpc.md, "0xA0–0xA4 Home"): the records against the `home` vectors of rpc-vectors.json (made by
// tools/home-vectors.py from the doc alone), and the dispatcher's caps, confirm and hidden names.

private func vectors() throws -> [String: Any] {
    let url = try #require(Bundle.module.url(forResource: "rpc-vectors", withExtension: "json"))
    let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    return try #require(all["home"] as? [String: Any])
}

private func list(_ v: [String: Any], _ key: String) -> [[String: Any]] { v[key] as? [[String: Any]] ?? [] }

@Test func homeRecordsMatchTheVectors() throws {
    let v = try vectors()
    for h in list(v, "head") {
        let s = HomeState(live: h["live"] as! Bool, fahrenheit: h["fahrenheit"] as! Bool)
        #expect(homeHead(s, hidden: h["hidden"] as! Bool, count: h["count"] as! Int) == hex(h["hex"] as! String))
    }
    for r in list(v, "rooms") {
        let i = r["in"] as! [String: Any]
        let room = HomeRoom(id: UInt16(i["id"] as! Int), count: i["count"] as! Int, on: i["on"] as! Int, name: i["name"] as! String)
        #expect(homeRoomRecord(room, show: i["show"] as! Bool) == hex(r["hex"] as! String))
    }
    let kinds = ["light", "switch", "outlet", "fan", "thermostat", "lock", "garage", "door", "window", "blind",
                 "temperature", "humidity", "contact", "motion", "leak", "smoke"]
    for c in list(v, "controls") {
        let i = c["in"] as! [String: Any]
        let kind = try #require(HomeKind(rawValue: UInt8(kinds.firstIndex(of: i["kind"] as! String)! + 1)))
        var ctl = HomeControl(id: UInt16(i["id"] as! Int), kind: kind, name: i["name"] as! String)
        ctl.on = i["on"] as! Bool
        ctl.reachable = i["reachable"] as! Bool
        ctl.known = i["known"] as! Bool
        ctl.switchable = i["switchable"] as! Bool
        ctl.attention = i["attention"] as! Bool
        ctl.level = i["level"] as? Int
        (ctl.now, ctl.min, ctl.max, ctl.step, ctl.state) =
            (i["now"] as! Int, i["min"] as! Int, i["max"] as! Int, i["step"] as! Int, i["state"] as! Int)
        #expect(homeControlRecord(ctl, show: i["show"] as! Bool) == hex(c["hex"] as! String), "\(i)")
    }
    for s in list(v, "scenes") {
        let i = s["in"] as! [String: Any]
        let scene = HomeScene(id: UInt16(i["id"] as! Int), secure: i["secure"] as! Bool, name: i["name"] as! String)
        #expect(homeSceneRecord(scene, show: i["show"] as! Bool) == hex(s["hex"] as! String))
    }
    for a in list(v, "set_args") {
        let got = parseHomeSet(hex(a["hex"] as! String))
        #expect((got != nil) == (a["ok"] as! Bool), "\(a)")
        guard let got else { continue }
        #expect(Int(got.id) == a["id"] as! Int && got.confirm == a["confirm"] as! Bool)
        let value = a["value"] as! Int
        #expect(got.write == (a["what"] as! Int == 0 ? .power(value == 1) : .level(value)))
    }
    for a in list(v, "scene_args") {
        let got = parseHomeScene(hex(a["hex"] as! String))
        #expect((got != nil) == (a["ok"] as! Bool), "\(a)")
        if let got { #expect(Int(got.id) == a["id"] as! Int && got.confirm == a["confirm"] as! Bool) }
    }
}

@Test func homeIDsAreKeptAndNeverReused() {
    var ids = HomeIDs()
    #expect(ids.id("a") == 1 && ids.id("b") == 2 && ids.id("a") == 1)
    #expect(ids.key(2) == "b" && ids.key(9) == nil)
    let round = try? JSONDecoder().decode(HomeIDs.self, from: JSONEncoder().encode(ids))
    #expect(round == ids)
}

@MainActor private final class HomeHost: RPCHost {
    func transcribe(_ package: String, wav: Data) async throws -> String { throw RPCStatus.unavailable }
    var given: [String: Bool] = [:]
    var asked: [String] = []
    var show = false
    var live = true
    var sets: [(UInt16, HomeWrite)] = []
    var runs: [UInt16] = []
    var refuse: RPCStatus?
    let state = RPCState(storage: KeyValueStore(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("home-tests-\(UUID().uuidString)")))
    let notificationsAvailable = false

    var lamp: HomeControl = {
        var c = HomeControl(id: 12, kind: .light, name: "Floor Lamp")
        (c.switchable, c.level, c.max, c.step) = (true, 40, 100, 1)
        return c
    }()
    var lock: HomeControl = {
        var c = HomeControl(id: 15, kind: .lock, name: "Front Door")
        c.switchable = true
        return c
    }()
    let sensor = HomeControl(id: 18, kind: .temperature, name: "Porch")
    var st: HomeState { HomeState(live: live, fahrenheit: true) }

    func grants(_ package: String) -> [String: Bool] { given }
    func ask(_ package: String, _ cap: String, write: Bool) { asked.append(cap) }
    func osAllowed(_ cap: String) -> Bool { true }
    func showText(_ package: String) -> Bool { show }
    func calendar(fromDay: Int, days: Int) async throws -> [CalendarEvent] { [] }
    func location() async throws -> LocationFix { throw RPCStatus.unavailable }
    func weather() async throws -> (now: WeatherNow, hours: WeatherHours?, days: [WeatherDay]) { throw RPCStatus.unavailable }
    func http(_ call: HTTPCall, package: String, limit: Int) async throws -> (code: Int, body: Data) { throw RPCStatus.unavailable }
    func notifications(limit: Int) async throws -> [PhoneNotification] { [] }
    func battery() async throws -> (level: Int, charging: Bool) { (1, false) }
    func notify(_ package: String, _ alert: PhoneAlert) async throws {}
    func reminders() async throws -> [PhoneReminder] { [] }
    func completeReminder(_ id: String) async throws {}
    func reminderLists() async throws -> [PhoneReminderList] { [] }
    func saveJob(_ package: String, _ job: RefreshJob) {}
    func deleteJob(_ package: String, _ id: Int) {}

    func homeRooms() async throws -> (HomeState, [HomeRoom]) {
        (st, (1...40).map { HomeRoom(id: UInt16($0), count: 1, on: 0, name: "Room \($0)") })
    }
    func homeControls(room: UInt16) async throws -> (HomeState, [HomeControl]) {
        (st, room == 1 ? [lamp, lock, sensor] : [])
    }
    func homeScenes() async throws -> (HomeState, [HomeScene]) {
        (st, [HomeScene(id: 40, secure: true, name: "Good Night"), HomeScene(id: 41, secure: false, name: "Movie")])
    }
    func homeControl(_ id: UInt16) -> HomeControl? { [lamp, lock, sensor].first { $0.id == id } }
    func homeScene(_ id: UInt16) -> HomeScene? { [HomeScene(id: 40, secure: true, name: ""), HomeScene(id: 41, secure: false, name: "")].first { $0.id == id } }
    func homeSet(_ id: UInt16, _ write: HomeWrite, package: String) async throws -> (HomeState, HomeControl) {
        if let refuse { throw refuse }
        sets.append((id, write))
        var c = homeControl(id)!
        switch write {
        case .power(let on): c.on = on
        case .level(let v): c.level = v
        }
        return (st, c)
    }
    func homeRun(_ id: UInt16, package: String) async throws -> HomeState {
        if let refuse { throw refuse }
        runs.append(id)
        return st
    }
}

private func call(_ method: UInt8, _ args: [UInt8] = []) -> Data { Data("R1Q".utf8) + [1, method] + args }

private func ask(_ h: HomeHost, _ m: Data) async -> (RPCStatus, [Data]) {
    let r = await answer(m, package: "home", host: h)!
    return (RPCStatus(rawValue: r[0][4])!, r[0][6] == 0 ? [] : r.map { Data($0.dropFirst(7)) })
}

@Test @MainActor func homeAsksThenAnswersWithAHead() async {
    let h = HomeHost()
    #expect(await ask(h, call(RPCMethod.homeRooms)).0 == .ask)
    #expect(h.asked == ["home"])
    h.given = ["home": true]
    let caps = await ask(h, call(RPCMethod.caps)).1
    #expect(caps.first?.prefix(5) == Data([0xB0, 0xB1, 0xB2, 0xB3, 0xB4]))

    let (s, rooms) = await ask(h, call(RPCMethod.homeRooms))
    #expect(s == .ok)
    #expect(rooms.count == 32, "the head and 31 rooms: an answer has at most 32 records")
    #expect(rooms[0] == Data([1 | 2 | 4, 31]), "live, °F, names hidden")
    #expect(rooms[1] == Data([1, 0, 1, 0]), "no name while Show text is off")
    h.show = true
    h.live = false
    let named = await ask(h, call(RPCMethod.homeRooms)).1
    #expect(named[0] == Data([2, 31]) && named[1] == Data([1, 0, 1, 0]) + Data("Room 1".utf8))

    let (_, controls) = await ask(h, call(RPCMethod.homeControls, [1, 0]))
    #expect(controls.count == 4 && controls[0][1] == 3)
    #expect(await ask(h, call(RPCMethod.homeControls, [9, 0])).1 == [Data([2, 0])], "a room it doesn't know: the head alone")
    #expect(await ask(h, call(RPCMethod.homeControls, [1])).0 == .badRequest)
}

@Test @MainActor func homeWritesNeedTheRightArgsAndASecureConfirm() async {
    let h = HomeHost()
    h.given = ["home": true]
    // the lamp: on, then 50 %
    let (s, r) = await ask(h, call(RPCMethod.homeSet, [12, 0, 0, 1, 0, 0]))
    #expect(s == .ok && r.count == 2 && r[1][3] & 1 == 1)
    #expect(await ask(h, call(RPCMethod.homeSet, [12, 0, 1, 50, 0, 0])).0 == .ok)
    #expect(h.sets.map(\.1) == [.power(true), .level(50)])
    // a sensor can't be switched, an unknown id, a bad what
    #expect(await ask(h, call(RPCMethod.homeSet, [18, 0, 0, 1, 0, 0])).0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.homeSet, [99, 0, 0, 1, 0, 0])).0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.homeSet, [15, 0, 1, 1, 0, 1])).0 == .badRequest, "a lock has no level")
    // the lock: no confirm is refused, then home.secure is asked on its own
    #expect(await ask(h, call(RPCMethod.homeSet, [15, 0, 0, 1, 0, 0])).0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.homeSet, [15, 0, 0, 1, 0, 1])).0 == .ask)
    #expect(h.asked == ["home.secure"])
    h.given["home.secure"] = false
    #expect(await ask(h, call(RPCMethod.homeSet, [15, 0, 0, 1, 0, 1])).0 == .denied)
    h.given["home.secure"] = true
    #expect(await ask(h, call(RPCMethod.homeSet, [15, 0, 0, 1, 0, 1])).0 == .ok)
    #expect(h.sets.count == 3)
    // the phone's refusals pass through as they are
    for status in [RPCStatus.openPhone, .unknown, .unavailable] {
        h.refuse = status
        #expect(await ask(h, call(RPCMethod.homeSet, [12, 0, 0, 0, 0, 0])) == (status, []))
    }
}

@Test @MainActor func homeScenesRunAndSecureOnesConfirm() async {
    let h = HomeHost()
    h.given = ["home": true]
    let (_, scenes) = await ask(h, call(RPCMethod.homeScenes))
    #expect(scenes.count == 3 && scenes[1] == Data([40, 0, 4]))
    #expect(await ask(h, call(RPCMethod.homeScene, [41, 0, 0])).1 == [Data([1 | 2 | 4, 0])])
    #expect(await ask(h, call(RPCMethod.homeScene, [40, 0, 0])).0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.homeScene, [40, 0, 1])).0 == .ask)
    h.given["home.secure"] = true
    #expect(await ask(h, call(RPCMethod.homeScene, [40, 0, 1])).0 == .ok)
    #expect(h.runs == [41, 40])
}
