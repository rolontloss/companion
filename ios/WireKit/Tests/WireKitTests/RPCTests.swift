import Foundation
import Testing
@testable import WireKit

/// rpc-vectors.json: the byte layouts of docs/miniapp-rpc.md, shared with Android and the watch apps.
struct RPCVectors: Decodable {
    struct Req: Decodable { let hex: String; let id: UInt8?; let method: UInt8?; let args: String?; let rpc: Bool?; let bad: Bool? }
    struct Cut: Decodable { let text: String; let max: Int; let hex: String }
    struct Cal: Decodable {
        struct In: Decodable {
            let day: Int, start: Int, duration: Int, all_day: Bool, tentative: Bool, color: UInt16, title: String
            let show: Bool
        }
        let `in`: In; let hex: String
    }
    struct CalDate: Decodable {
        let tz: String, now: String, start: String, end: String, day: Int, start_min: Int, duration: Int
    }
    struct Loc: Decodable {
        struct In: Decodable { let lat: Double, lon: Double, age_min: Int, place: String }
        let `in`: In; let hex: String
    }
    struct Weather: Decodable {
        struct In: Decodable {
            let kind: String; let temp: Double?; let code: Int?; let wind: Double?; let humidity: Int?; let age_min: Int?
            let day: Int?; let min: Double?; let max: Double?; let precip: Int?
            struct Hour: Decodable { let temp: Double; let code: Int; let precip: Int; let night: Bool }
            let hour: Int?; let hours: [Hour]?
        }
        let `in`: In; let hex: String
    }
    struct WeatherArgs: Decodable { let args: String; let days: Int?; let hours: Int?; let bad: Bool? }
    let weather_args: [WeatherArgs]
    struct Http: Decodable {
        struct In: Decodable { let code: Int; let body: String }
        let `in`: In; let records: [String]
    }
    struct HttpReq: Decodable {
        struct R: Decodable { let method: String, url: String, body: String }
        let note: String; let messages: [String]; let request: R?; let bad: Bool?
    }
    struct Storage: Decodable {
        struct Key: Decodable { let key: String; let ok: Bool }
        struct Put: Decodable { let note: String; let messages: [String]; let key: String; let value: String }
        struct Get: Decodable { let value: String; let records: [String] }
        let keys: [Key]; let put: [Put]; let get: [Get]; let quota: Int
    }
    struct Notif: Decodable {
        struct In: Decodable { let age_min: Int, app: String, text: String, show: Bool }
        let `in`: In; let hex: String
    }
    struct Audio: Decodable {
        struct Adpcm: Decodable { let note: String; let pcm: String; let block: String; let decoded: String }
        struct Wav: Decodable { let note: String; let pcm: String; let wav: String }
        struct Multipart: Decodable { let note: String; let model: String; let boundary: String; let wav: String; let body: String }
        struct Transcript: Decodable { let note: String; let text: String; let records: [String] }
        let adpcm: [Adpcm]; let wav: [Wav]; let multipart: [Multipart]; let transcript: [Transcript]
    }
    struct Reply: Decodable { let id: UInt8; let status: UInt8; let records: [String]; let messages: [String] }
    let requests: [Req]
    let audio: Audio
    let utf8_cut: [Cut]
    let calendar: [Cal]
    let calendar_dates: [CalDate]
    let location: [Loc]
    let weather: [Weather]
    let http: [Http]
    let http_request: [HttpReq]
    let storage: Storage
    struct Battery: Decodable { struct In: Decodable { let level: Int; let charging: Bool }; let `in`: In; let hex: String }
    let battery: [Battery]
    struct Notify: Decodable {
        struct A: Decodable { let title: String; let body: String; let sound: Bool; let find: Bool }
        let args: String; let alert: A?; let bad: Bool?
    }
    let notify: [Notify]
    struct Reminders: Decodable {
        struct ID: Decodable { let id: String; let short: UInt32 }
        struct In: Decodable { let id: String; let day: Int?; let minute: Int?; let color: UInt16; let title: String; let show: Bool }
        struct Rec: Decodable { let `in`: In; let hex: String }
        struct OrderIn: Decodable { let title: String; let day: Int?; let minute: Int?; let list: String }
        struct Order: Decodable { let `in`: [OrderIn]; let titles: [String] }
        struct ListIn: Decodable { let id: String; let name: String; let color: UInt16; let count: Int; let show: Bool }
        struct List: Decodable { let `in`: ListIn; let hex: String }
        let ids: [ID]; let records: [Rec]; let order: Order; let lists: [List]
    }
    let reminders: Reminders
    struct Media: Decodable {
        struct In: Decodable { let playing: Bool; let position: Int?; let duration: Int?; let app: String; let title: String; let artist: String }
        let `in`: In; let hex: String
    }
    let media: [Media]
    struct Job: Decodable {
        struct J: Decodable { let id: Int; let minutes: Int; let kind: Int; let target: Int; let spec: String; let cap: String }
        let payload: String; let job: J?; let bad: Bool?; let note: String?
    }
    let jobs: [Job]
    let changed: String
    let changed_figos: String
    struct Time: Decodable { let time: Double; let offset: Int; let hex: String }
    let time_figos: [Time]
    struct Find: Decodable { let ring: String, stop: String, bad: [String] }
    let find_figos: Find
    struct Callers: Decodable { let messages: [String]; let packages: [String?]; let note: String }
    let callers: [Callers]
    let notifications: [Notif]
    let replies: [Reply]

    static let shared: RPCVectors = {
        let url = Bundle.module.url(forResource: "rpc-vectors", withExtension: "json")!
        return try! JSONDecoder().decode(RPCVectors.self, from: Data(contentsOf: url))
    }()
}

private let rv = RPCVectors.shared

@Test func rpcRequests() {
    for r in rv.requests {
        let got = parseRequest(hex(r.hex))
        if r.rpc == false {
            #expect(got == nil, "\(r.hex)")
        } else if r.bad == true {
            #expect(got == .bad(id: hex(r.hex)[3]), "\(r.hex)")
        } else {
            #expect(got == .call(id: r.id!, method: r.method!, args: hex(r.args!)), "\(r.hex)")
        }
    }
}

@Test func rpcChangedMessage() {
    #expect(rpcChanged == hex(rv.changed) && parseRequest(rpcChanged) == nil)
    #expect(figosChanged("agenda") == hex(rv.changed_figos) && parseRequest(figosChanged("agenda")) == nil)
}

@Test func rpcFigosTime() {
    for t in rv.time_figos {
        let m = figosTime(Date(timeIntervalSince1970: t.time), offset: t.offset)
        #expect(m == hex(t.hex) && parseRequest(m) == nil)
    }
}

@Test func rpcFigosFind() {
    let f = rv.find_figos
    #expect(parseFigosFind(hex(f.ring)) == true && parseFigosFind(hex(f.stop)) == false)
    #expect(figosFind(true) == hex(f.ring) && figosFind(false) == hex(f.stop))
    #expect(f.bad.allSatisfy { parseFigosFind(hex($0)) == nil })
}

@Test func figosTimeSchedule() {
    var c = FigosClock()
    let t = Date(timeIntervalSince1970: 1_798_012_800)
    #expect(c.due(now: t, offset: 3600))
    c.settle(sent: true, now: t, offset: 3600)
    #expect(!c.due(now: t + 60, offset: 3600))
    #expect(c.due(now: t + 60, offset: 7200)) // another time zone
    #expect(c.due(now: t - 60, offset: 3600)) // the phone's clock was set back
    #expect(c.due(now: t + 6 * 3600, offset: 3600))
    c.settle(sent: false, now: t, offset: 7200)
    #expect(!c.due(now: t + 299, offset: 7200) && c.due(now: t + 300, offset: 7200))
}

@Test func rpcFigosCallers() {
    for c in rv.callers {
        var caller = FigosCaller()
        #expect(c.messages.map { caller.package(of: hex($0)) } == c.packages, "\(c.note)")
    }
}

@Test func rpcUtf8Cut() {
    for c in rv.utf8_cut { #expect(utf8Cut(c.text, c.max) == hex(c.hex), "\(c.text)") }
    #expect(utf8Cut(String(repeating: "a", count: 65), 64).count == 64)
}

@Test func rpcCalendarRecords() {
    for c in rv.calendar {
        let i = c.in
        let e = CalendarEvent(day: i.day, start: i.start, duration: i.duration, allDay: i.all_day,
                              tentative: i.tentative, color: i.color, title: i.title)
        #expect(calendarRecord(e, show: i.show) == hex(c.hex), "\(i.title)")
    }
}

@Test func rpcCalendarDates() {
    for c in rv.calendar_dates {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: c.tz)!
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let e = CalendarEvent(start: f.date(from: c.start)!, end: f.date(from: c.end)!, allDay: false,
                              now: f.date(from: c.now)!, calendar: cal, tentative: false, color: 0, title: "")
        #expect([e.day, e.start, e.duration] as [Int] == [c.day, c.start_min, c.duration], "\(c.tz) \(c.start)")
    }
}

@Test func rpcAllDaySpansDays() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 28))!
    // EventKit's end of a 2-day all-day event over the DST change: 23:59:59 of the second day
    let end = cal.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 23, minute: 59, second: 59))!
    let e = CalendarEvent(start: start, end: end, allDay: true, now: start, calendar: cal, tentative: false, color: 0,
                          title: "")
    #expect([e.day, e.start, e.duration] as [Int] == [0, 0, 2880])
}

@Test func rpcLocationWeatherNotifications() {
    for l in rv.location {
        #expect(locationRecord(LocationFix(lat: l.in.lat, lon: l.in.lon, ageMin: l.in.age_min, place: l.in.place))
            == hex(l.hex))
    }
    for w in rv.weather {
        let i = w.in
        let got: Data? = switch i.kind {
        case "now": weatherRecord(WeatherNow(temp: i.temp!, code: i.code!, wind: i.wind!, humidity: i.humidity!,
                                             ageMin: i.age_min!))
        case "hours": weatherRecord(WeatherHours(hour: i.hour!, hours: i.hours!.map {
            WeatherHour(temp: $0.temp, code: $0.code, precip: $0.precip, night: $0.night) }), limit: 24)
        default: weatherRecord(WeatherDay(day: i.day!, min: i.min!, max: i.max!, code: i.code!, precip: i.precip!))
        }
        #expect(got == hex(w.hex), "\(i.kind)")
    }
    for a in rv.weather_args {
        let got = weatherArgs(hex(a.args))
        if a.bad == true { #expect(got == nil, "\(a.args)") } else {
            #expect(got?.days == a.days && got?.hours == a.hours, "\(a.args)")
        }
    }
    let two = WeatherHours(hour: 23, hours: (0..<30).map { WeatherHour(temp: Double($0), code: 0, precip: 0, night: false) })
    #expect(weatherRecord(two, limit: 2) == Data([2, 23, 0, 0, 0, 1, 0, 0]), "cut to the hours asked")
    #expect(weatherRecord(two, limit: 30)?.count == 2 + 24 * 3, "never over 24")
    #expect(weatherRecord(two, limit: 0) == nil && weatherRecord(WeatherHours(hour: 0, hours: []), limit: 5) == nil)
    #expect(weatherRecord(WeatherHours(hour: 0, hours: [WeatherHour(temp: -200, code: 0, precip: 130, night: true)]), limit: 1)
        == Data([2, 0, 0x80, 0, 0x80 | 100 as UInt8]), "temp and precip clamped")
}

@Test @MainActor func rpcWeatherHours() async throws {
    let h = FakeHost()
    h.given["weather.app"] = ["weather": true]
    let r = await ask(h, call(RPCMethod.weather, [3, 12]))
    #expect(r?.0 == .ok)
    #expect(r?.1.map { $0[0] } == [0, 2, 1, 1, 1], "current, hourly, then the days")
    #expect(r?.1[1].count == 2 + 12 * 3)
    #expect(await ask(h, call(RPCMethod.weather, [3]))?.1.map { $0[0] } == [0, 1, 1, 1], "no hours unless asked")
    #expect(await ask(h, call(RPCMethod.weather, [3, 25]))?.0 == .badRequest)
    h.noHours = true
    #expect(await ask(h, call(RPCMethod.weather, [1, 12]))?.1.map { $0[0] } == [0, 1], "the source has no hours")
    for n in rv.notifications {
        let i = n.in
        #expect(notificationRecord(PhoneNotification(ageMin: i.age_min, app: i.app, text: i.text), show: i.show)
            == hex(n.hex))
    }
}

@Test func rpcHttpRecords() throws {
    for h in rv.http {
        #expect(try httpRecords(code: h.in.code, body: hex(h.in.body)) == h.records.map(hex))
    }
    #expect(try httpRecords(code: 200, body: Data(count: 3751)).count == 32)
    #expect(throws: RPCStatus.tooLarge) { try httpRecords(code: 200, body: Data(count: 3752)) }
}

/// Each case to fresh parts: no reply before the last message, then the joined request or BAD_REQUEST.
@Test @MainActor func rpcHttpRequestVectors() {
    for c in rv.http_request {
        let parts = RequestParts()
        var joined: Data?
        var bad = false
        for (i, m) in c.messages.enumerated() {
            guard case .call(let id, let method, let args)? = parseRequest(hex(m)) else { bad = true; break }
            #expect(method == RPCMethod.httpRequest, "\(c.note)")
            do {
                joined = try parts.add("a", id: id, args: args)
                #expect((joined == nil) == (i < c.messages.count - 1), "\(c.note): reply only after the last part")
            } catch {
                #expect(i == c.messages.count - 1, "\(c.note): only the last message is refused")
                bad = true
            }
        }
        let call = joined.flatMap(parseHTTPCall)
        if c.bad == true {
            #expect(bad || call == nil, "\(c.note)")
        } else {
            #expect(call == HTTPCall(method: c.request!.method, url: URL(string: c.request!.url)!, body: hex(c.request!.body)),
                    "\(c.note)")
        }
    }
}

@Test func rpcRequestHeaders() {
    let auth = HTTPHeader(name: "Authorization", value: "Bearer x")
    let json = HTTPHeader(name: "Content-Type", value: "application/json")
    #expect(requestHeaders([auth], body: Data("{}".utf8)) == [auth, json])
    #expect(requestHeaders([auth], body: Data("[1]".utf8)) == [auth, json])
    #expect(requestHeaders([auth], body: Data("a=1".utf8)) == [auth])
    #expect(requestHeaders([], body: Data()) == [])
    let mine = HTTPHeader(name: "content-type", value: "text/plain")
    #expect(requestHeaders([mine], body: Data("{}".utf8)) == [mine], "the user's own Content-Type wins")
    #expect(requestHeaders([HTTPHeader(name: " ", value: "x")], body: Data()) == [], "unnamed rows dropped")
    #expect(requestHeaders([auth, HTTPHeader(name: "$key", value: "k")], body: Data()) == [auth], "a secret is no header")
}

// The same cases in Android's RpcTest.
@Test func rpcSecrets() throws {
    let key = HTTPHeader(name: "$key", value: "a+b/c=")
    let get = HTTPCall(method: "GET", url: URL(string: "https://api.example.com/v1/$key$/x?key=$key$&n=1")!)
    let got = try #require(withSecrets(get, [key]))
    #expect(got.url.absoluteString == "https://api.example.com/v1/a%2Bb%2Fc%3D/x?key=a%2Bb%2Fc%3D&n=1")
    let post = HTTPCall(method: "POST", url: URL(string: "https://api.example.com/q")!, body: Data(#"{"token":"$key$"}"#.utf8))
    #expect(try #require(withSecrets(post, [key])).body == Data(#"{"token":"a+b/c="}"#.utf8), "as is in a body")
    #expect(withSecrets(get, []) == get)
    #expect(withSecrets(get, [HTTPHeader(name: "X-Key", value: "v")]) == get, "headers fill nothing")
    let other = HTTPCall(method: "GET", url: URL(string: "https://api.example.com/?k=$other$")!)
    #expect(withSecrets(other, [key]) == other, "an unknown name stays")
    let moved = HTTPCall(method: "GET", url: URL(string: "https://$h$/x")!)
    #expect(withSecrets(moved, [HTTPHeader(name: "$h", value: "evil.example")]) == nil, "never to another host")
}

@Test func rpcReplies() {
    for r in rv.replies {
        #expect(replies(id: r.id, status: RPCStatus(rawValue: r.status)!, records: r.records.map(hex))
            == r.messages.map(hex))
    }
}

// MARK: dispatcher

@MainActor final class FakeHost: RPCHost {
    var given: [String: [String: Bool]] = [:]
    var asked: [String] = []
    var osOff: Set<String> = []
    var show = false
    var notificationsAvailable = false
    var events: [CalendarEvent] = []
    var slow = false

    func grants(_ package: String) -> [String: Bool] { given[package] ?? [:] }
    var writes: [Bool] = []
    let state = RPCState(storage: KeyValueStore(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("rpc-tests-\(UUID().uuidString)")))
    var calls: [HTTPCall] = []
    func ask(_ package: String, _ cap: String, write: Bool) { asked.append("\(package) \(cap)"); writes.append(write) }
    func osAllowed(_ cap: String) -> Bool { !osOff.contains(cap) }
    func showText(_ package: String) -> Bool { show }
    func calendar(fromDay: Int, days: Int) async throws -> [CalendarEvent] {
        if slow { try? await Task.sleep(for: .seconds(5)) }
        return events
    }
    func location() async throws -> LocationFix { throw RPCStatus.unavailable }
    var noHours = false
    func weather() async throws -> (now: WeatherNow, hours: WeatherHours?, days: [WeatherDay]) {
        (WeatherNow(temp: 1, code: 0, wind: 1, humidity: 50, ageMin: 0),
         noHours ? nil : WeatherHours(hour: 22, hours: (0..<48).map { WeatherHour(temp: Double($0), code: 3, precip: 10, night: $0 < 9) }),
         (0..<10).map { WeatherDay(day: $0, min: 0, max: 1, code: 0, precip: 0) })
    }
    var limits: [Int] = []
    var reply = Data("ok".utf8)
    func http(_ call: HTTPCall, package: String, limit: Int) async throws -> (code: Int, body: Data) {
        calls.append(call)
        limits.append(limit)
        if reply.count > limit { throw RPCStatus.tooLarge }
        return (200, reply)
    }
    var wavs: [Data] = []
    var transcript = "hello"
    var transcribeError: RPCStatus?
    func transcribe(_ package: String, wav: Data) async throws -> String {
        wavs.append(wav)
        if let transcribeError { throw transcribeError }
        return transcript
    }

    func notifications(limit: Int) async throws -> [PhoneNotification] { [] }
    func battery() async throws -> (level: Int, charging: Bool) { (57, true) }
    var alerts: [PhoneAlert] = []
    func notify(_ package: String, _ alert: PhoneAlert) async throws { alerts.append(alert) }
    var todo: [PhoneReminder] = []
    func reminders() async throws -> [PhoneReminder] { todo }
    func completeReminder(_ id: String) async throws { todo.removeAll { $0.id == id } }
    var lists: [PhoneReminderList] = []
    func reminderLists() async throws -> [PhoneReminderList] { lists }
    var jobs: [String: [RefreshJob]] = [:]
    func saveJob(_ package: String, _ job: RefreshJob) { jobs[package, default: []].removeAll { $0.id == job.id }; jobs[package]!.append(job) }
    func deleteJob(_ package: String, _ id: Int) { jobs[package]?.removeAll { $0.id == id } }
}

private func call(_ method: UInt8, _ args: [UInt8] = [], id: UInt8 = 1) -> Data {
    Data("R1Q".utf8) + [id, method] + args
}

/// (status, records) of the replies.
private func ask(_ host: FakeHost, _ m: Data, package: String? = "weather.app",
                 deadline: Duration = .seconds(7)) async -> (RPCStatus, [Data])? {
    guard let r = await answer(m, package: package, host: host, deadline: deadline) else { return nil }
    return (RPCStatus(rawValue: r[0][4])!, r[0][7...].isEmpty && r[0][6] == 0 ? [] : r.map { Data($0.dropFirst(7)) })
}

@Test @MainActor func documentsRequireGrantAndDispatch() async throws {
    let h = FakeHost()
    let req = call(RPCMethod.docList, [0, 0, 0, 0, 0, 0, 0, 0])
    #expect(await ask(h, req, package: "dictate")?.0 == .ask)
    h.given["dictate"] = ["documents": true]
    #expect(await ask(h, req, package: "dictate")?.0 == .badRequest)
    let caps = try #require(await ask(h, call(RPCMethod.caps), package: "dictate")?.1.first)
    for m in RPCMethod.docList...RPCMethod.docDelete {
        #expect(caps.contains(m))
    }

    // Multi-part docWrite: nothing before last part, dispatches on last part
    let part0 = call(RPCMethod.docWrite, [0, 2, 1, 2, 3], id: 9)
    let part1 = call(RPCMethod.docWrite, [1, 2, 4, 5], id: 9)
    #expect(await answer(part0, package: "dictate", host: h) == [])
    #expect(await ask(h, part1, package: "dictate")?.0 == .badRequest)
}

@Test @MainActor func rpcAsksDeniesAndRuns() async throws {
    let h = FakeHost()
    let cal = call(RPCMethod.calendar, [0, 1, 5])
    #expect(await ask(h, cal)?.0 == .ask)
    #expect(h.asked == ["weather.app calendar"])
    #expect(await ask(h, call(RPCMethod.caps))?.1 == [storageIDs])

    h.given["weather.app"] = ["calendar": false]
    #expect(await ask(h, cal)?.0 == .denied)
    #expect(h.asked.count == 1, "no new notification once answered")

    h.given["weather.app"] = ["calendar": true, "http:example.com": true]
    h.osOff = ["calendar"]
    #expect(await ask(h, cal)?.0 == .denied, "OS permission off")
    #expect(await ask(h, call(RPCMethod.caps))?.1 == [Data([RPCMethod.http, RPCMethod.httpRequest]) + storageIDs])

    h.osOff = []
    h.events = [
        CalendarEvent(day: 1, start: 0, duration: 1440, allDay: true, tentative: false, color: 0, title: "b"),
        CalendarEvent(day: 0, start: 600, duration: 30, allDay: false, tentative: false, color: 0, title: "a"),
        CalendarEvent(day: 1, start: 60, duration: 30, allDay: false, tentative: false, color: 0, title: "c"),
    ]
    let (s, records) = try #require(await ask(h, call(RPCMethod.calendar, [0, 9, 2])))
    #expect(s == .ok)
    #expect(records.map { $0[0] } == [0, 1], "sorted, all-day first in a day, cut to limit")
    #expect(records.allSatisfy { $0[5] & 4 != 0 && $0.count == 8 }, "text hidden by default")
    #expect(await ask(h, call(RPCMethod.caps))?.1 == [Data([RPCMethod.calendar, RPCMethod.http, RPCMethod.httpRequest]) + storageIDs])
}

@Test @MainActor func rpcBadRequests() async {
    let h = FakeHost()
    #expect(await ask(h, call(0x7F))?.0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.calendar, [0]))?.0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.http, Array("http://example.com/".utf8)))?.0 == .badRequest)
    #expect(await ask(h, Data("R1Q".utf8) + [3])?.0 == .badRequest)
    #expect(await ask(h, Data("R1P\u{1}\u{0}".utf8)) == nil)
    #expect(await ask(h, Data("hello".utf8)) == nil)
    #expect(await ask(h, call(RPCMethod.notifications, [3]))?.0 == .unavailable, "iOS has none")
    #expect(h.asked.isEmpty)
    #expect(await ask(h, call(RPCMethod.caps), package: nil)?.0 == .unavailable, "slot not read")
}

@Test @MainActor func rpcHttpWeatherAndDeadline() async throws {
    let h = FakeHost()
    let get = call(RPCMethod.http, Array("https://Example.com/a?b=1".utf8))
    #expect(await ask(h, get)?.0 == .ask)
    #expect(h.asked == ["weather.app http:example.com"])
    h.given["weather.app"] = ["http:example.com": true, "weather": true, "calendar": true]
    #expect(await ask(h, get)?.1 == [Data([200, 0, 2, 0]), Data("ok".utf8)])
    #expect(await ask(h, call(RPCMethod.weather, [3]))?.1.map { $0[0] } == [0, 1, 1, 1])
    #expect(await ask(h, call(RPCMethod.weather, [99]))?.1.count == 8, "days clamped to 7")
    h.slow = true
    #expect(await ask(h, call(RPCMethod.calendar, [0, 1, 1]), deadline: .milliseconds(200))?.0 == .unavailable)
}

@Test @MainActor func rpcHttpRequestDispatch() async throws {
    let h = FakeHost()
    let body = Data(#"{"a":1}"#.utf8)
    let payload = Data([1, 20]) + Data("https://example.com/".utf8) + body
    let one = call(RPCMethod.httpRequest, [0, 1] + Array(payload), id: 4)
    #expect(await ask(h, one)?.0 == .ask)
    #expect(h.asked == ["weather.app http:example.com"] && h.writes == [true], "the ask says it can change data")
    h.given["weather.app"] = ["http:example.com": true]
    #expect(await ask(h, one)?.1 == [Data([200, 0, 2, 0]), Data("ok".utf8)])
    #expect(h.calls == [HTTPCall(method: "POST", url: URL(string: "https://example.com/")!, body: body)])

    // two parts: nothing after the first, the reply after the second
    let a = call(RPCMethod.httpRequest, [0, 2] + Array(payload.prefix(10)), id: 5)
    let b = call(RPCMethod.httpRequest, [1, 2] + Array(payload.dropFirst(10)), id: 5)
    #expect(await answer(a, package: "weather.app", host: h) == [])
    #expect(await ask(h, b)?.0 == .ok)
    #expect(h.calls.count == 2 && h.calls[1].body == body)
    // a new id before the last part
    #expect(await answer(a, package: "weather.app", host: h) == [])
    #expect(await ask(h, call(RPCMethod.httpRequest, [1, 2] + Array(payload.dropFirst(10)), id: 6))?.0 == .badRequest)
    #expect(await ask(h, b)?.0 == .badRequest, "the dropped request doesn't come back")
    // parts are per package
    #expect(await answer(a, package: "weather.app", host: h) == [])
    #expect(await answer(a, package: "other.app", host: h) == [])
    #expect(await ask(h, b)?.0 == .ok)
}


private func samples(_ d: Data) -> [Int16] {
    (0..<(d.count / 2)).map { Int16(bitPattern: UInt16(d[2 * $0]) | UInt16(d[1 + 2 * $0]) << 8) }
}

@Test func rpcAudioVectors() {
    let a = rv.audio
    for v in a.adpcm {
        #expect(decodeADPCM(hex(v.block)) == samples(hex(v.decoded)), "\(v.note)")
    }
    #expect(decodeADPCM(Data([0, 0, 0])) == nil && decodeADPCM(Data([0, 0, 89, 0, 0])) == nil, "short or bad index")
    for v in a.wav { #expect(wavPCM16(samples(hex(v.pcm))) == hex(v.wav), "\(v.note)") }
    for v in a.multipart { #expect(hostedMultipart(wav: hex(v.wav), model: v.model, boundary: v.boundary) == hex(v.body), "\(v.note)") }
    for v in a.transcript { #expect(transcriptRecords(v.text) == v.records.map(hex), "\(v.note)") }
}

@Test @MainActor func rpcAudioDispatch() async throws {
    let h = FakeHost()
    let block = hex(rv.audio.adpcm[0].block)
    let pkg = "dictate.app"
    func chunk(_ seq: UInt16, _ b: Data, id: UInt8) -> Data {
        call(RPCMethod.audio, [1, UInt8(seq & 0xFF), UInt8(seq >> 8)] + Array(b), id: id)
    }
    func start(_ id: UInt8) -> Data { call(RPCMethod.audio, [0, 1], id: id) }
    var operations = [UInt8: Data]()
    @MainActor func begin(_ id: UInt8) async throws {
        let reply = try #require(await ask(h, start(id), package: pkg))
        #expect(reply.0 == .ok)
        let op = try #require(reply.1.first)
        #expect(op.count == 16)
        operations[id] = op
    }
    func step(_ id: UInt8, _ code: UInt8) -> Data {
        call(RPCMethod.audio, [code] + Array(operations[id] ?? Data()), id: id)
    }
    func finish(_ id: UInt8) -> Data { step(id, 2) }
    @MainActor func complete(_ id: UInt8) async throws -> (RPCStatus, [Data]) {
        let first = try #require(await ask(h, finish(id), package: pkg))
        #expect(first.0 == .ok && first.1 == [Data([speechPending])])
        for _ in 0..<200 {
            let result = try #require(await ask(h, step(id, 4), package: pkg))
            if result.0 != .ok || result.1 != [Data([speechPending])] { return result }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RPCStatus.unavailable
    }

    // a chunk with no open stream is ignored; start asks for transcription
    #expect(await answer(chunk(220, block, id: 2), package: pkg, host: h) == [])
    #expect(await ask(h, start(1), package: pkg)?.0 == .ask)
    #expect(h.asked == ["\(pkg) transcription"])
    h.given[pkg] = ["transcription": true, "hosted": false]
    try await begin(1)
    #expect(await ask(h, call(RPCMethod.audio, [0, 2], id: 1), package: pkg)?.0 == .badRequest, "format 1 only")
    try await begin(1)
    #expect(await answer(chunk(0, block, id: 1), package: pkg, host: h) == [])
    #expect(await answer(chunk(1, block, id: 9), package: pkg, host: h) == [], "not the open id")
    #expect(await ask(h, chunk(2, Data([0, 0, 89, 0, 0]), id: 1), package: pkg)?.0 == .badRequest, "index over 88")
    #expect(await ask(h, finish(1), package: pkg)?.0 == .notFound, "the bad chunk dropped the stream")
    #expect(await ask(h, finish(1), package: pkg)?.0 == .notFound, "no stream")

    // under 1 s is refused and dropped
    try await begin(3)
    for i in 0..<8 { #expect(await answer(chunk(UInt16(i), block, id: 3), package: pkg, host: h) == []) }
    #expect(await ask(h, finish(3), package: pkg)?.0 == .badRequest)
    #expect(await ask(h, finish(3), package: pkg)?.0 == .notFound)

    // a full stream: 35 blocks of 234 samples = 8190
    try await begin(4)
    for i in 0..<35 { #expect(await answer(chunk(UInt16(i), block, id: 4), package: pkg, host: h) == []) }
    let r = try await complete(4)
    #expect(r.0 == .ok && r.1 == [Data([speechFinal])] + transcriptRecords("hello"))
    #expect(h.wavs.count == 1)
    let decoded = decodeADPCM(block)!
    #expect(h.wavs[0] == wavPCM16((0..<35).flatMap { _ in decoded }), "8 kHz mono WAV")
    // a repeated finish returns the cached transcript without another upload
    #expect(await ask(h, finish(4), package: pkg)?.1 == [Data([speechFinal])] + transcriptRecords("hello"))
    #expect(h.wavs.count == 1)
    // a new start drops both the open stream and the cached transcript
    try await begin(5)
    #expect(await ask(h, finish(4), package: pkg)?.0 == .notFound)

    // a failed operation stays terminal until the next recording
    try await begin(6)
    for i in 0..<35 { #expect(await answer(chunk(UInt16(i), block, id: 6), package: pkg, host: h) == []) }
    h.transcribeError = .unavailable
    let failure = try await complete(6)
    #expect(failure.0 == .unavailable)
    h.transcribeError = nil
    #expect(await ask(h, finish(6), package: pkg)?.0 == .unavailable)
    #expect(h.wavs.count == 2)

    // the transcript becomes records; the key question is per package
    h.transcript = "one two"
    try await begin(7)
    for i in 0..<35 { #expect(await answer(chunk(UInt16(i), block, id: 7), package: pkg, host: h) == []) }
    let next = try await complete(7)
    #expect(next.1 == [Data([speechFinal])] + transcriptRecords("one two"))
    #expect(await ask(h, call(RPCMethod.caps), package: pkg)?.1 == [Data([RPCMethod.audio]) + storageIDs])
    h.given["other.app"] = ["transcription": false]
    #expect(await ask(h, start(10), package: "other.app")?.0 == .denied)
    h.given["other.app"] = nil
    #expect(await ask(h, start(11), package: "other.app")?.0 == .ask)

    // cancel clears the open stream and the cached transcript
    try await begin(8)
    #expect(await ask(h, step(8, 3), package: pkg)?.0 == .ok)
    #expect(await ask(h, finish(8), package: pkg)?.0 == .notFound)
    #expect(await answer(chunk(0, block, id: 8), package: pkg, host: h) == [], "cancelled: ignored")
    #expect(await ask(h, call(RPCMethod.audio, [3, 0], id: 8), package: pkg)?.0 == .badRequest, "cancel requires a 16-byte operation ID")

    // 60 s is the cap: 2052 blocks of 234 samples is 480168
    try await begin(9)
    for i in 0..<2051 {
        #expect(await answer(chunk(UInt16(i % 65536), block, id: 9), package: pkg, host: h) == [])
    }
    #expect(await ask(h, chunk(2051, block, id: 9), package: pkg)?.0 == .tooLarge)
    #expect(await ask(h, finish(9), package: pkg)?.0 == .notFound, "dropped after TOO_LARGE")
}


/// Methods every package may call, at the end of `caps`.
let storageIDs = Data(RPCMethod.free)

@Test @MainActor func rpcBattery() async {
    for b in rv.battery { #expect(batteryRecord(level: b.in.level, charging: b.in.charging) == hex(b.hex)) }
    let h = FakeHost()
    #expect(await ask(h, call(RPCMethod.battery))?.1 == [Data([57, 1])])
    #expect(h.asked.isEmpty, "no cap")
}

@Test @MainActor func rpcStorageVectors() async throws {
    let st = rv.storage
    #expect(st.quota == KeyValueStore.quota)
    for k in st.keys { #expect(((try? storageKey(hex(k.key))) != nil) == k.ok, "\(k.key)") }
    for g in st.get { #expect(valueRecords(hex(g.value)) == g.records.map(hex)) }
    let h = FakeHost()
    for c in st.put {
        for (i, m) in c.messages.enumerated() {
            let r = try #require(await answer(hex(m), package: "app", host: h))
            if i < c.messages.count - 1 { #expect(r.isEmpty, "\(c.note)") } else { #expect(r == replies(id: hex(m)[3], status: .ok, records: []), "\(c.note)") }
        }
        #expect(h.state.storage.get("app", c.key) == hex(c.value), "\(c.note)")
        let got = await ask(h, call(RPCMethod.storageGet, Array(c.key.utf8)), package: "app")
        #expect(got?.0 == .ok && got?.1 == (c.value.isEmpty ? [Data([0, 0])] : valueRecords(hex(c.value))), "\(c.note)")
    }
    #expect(await ask(h, call(RPCMethod.storageGet, Array("nope".utf8)), package: "app")?.1 == [], "missing: no records")
    #expect(await ask(h, call(RPCMethod.storageGet, Array("score".utf8)), package: "other")?.1 == [], "per package")
    #expect(await ask(h, call(RPCMethod.storageDelete, Array("score".utf8)), package: "app")?.0 == .ok)
    #expect(h.state.storage.get("app", "score") == nil)
    #expect(await ask(h, call(RPCMethod.storageGet, Array("a/b".utf8)), package: "app")?.0 == .badRequest)
    #expect(h.asked.isEmpty, "no cap")
}

@Test func rpcStorageQuota() throws {
    let s = KeyValueStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("quota-\(UUID().uuidString)"))
    try s.put("p", "a", Data(count: 40_000))
    #expect(throws: RPCStatus.tooLarge) { try s.put("p", "b", Data(count: 30_000)) }
    try s.put("p", "a", Data(count: 60_000)) // replacing counts the new size only
    #expect(s.used("p") == 60_001)
    try s.put("q", "b", Data(count: 30_000)) // another package has its own quota
    s.clear("p")
    #expect(s.get("p", "a") == nil && s.get("q", "b") != nil)
}

@Test @MainActor func rpcNotify() async {
    for n in rv.notify {
        let got = parseAlert(hex(n.args))
        if n.bad == true { #expect(got == nil, "\(n.args)") } else {
            let a = n.alert!
            #expect(got == PhoneAlert(title: a.title, body: a.body, sound: a.sound, find: a.find), "\(n.args)")
        }
    }
    let h = FakeHost()
    var t = Date(timeIntervalSince1970: 0)
    h.state.now = { t }
    let m = call(RPCMethod.notify, Array(hex(rv.notify[0].args)))
    #expect(await ask(h, m)?.0 == .ask)
    #expect(h.asked == ["weather.app notify"])
    h.given["weather.app"] = ["notify": true]
    #expect(await ask(h, m)?.0 == .ok)
    #expect(h.alerts.count == 1 && h.alerts[0].title == "Timer")
    t += 5
    #expect(await ask(h, m)?.0 == .unavailable, "one per 10 s")
    #expect(await ask(h, m, package: "other.app")?.0 == .ask, "per package")
    t += 6
    #expect(await ask(h, m)?.0 == .ok)
    #expect(await ask(h, call(RPCMethod.notify, [0, 9]))?.0 == .badRequest)
    #expect(await ask(h, call(RPCMethod.caps))?.1 == [Data([RPCMethod.notify]) + storageIDs])
}

@Test @MainActor func rpcReminders() async throws {
    let r = rv.reminders
    for i in r.ids { #expect(shortID(i.id) == i.short, "\(i.id)") }
    for c in r.records {
        let i = c.in
        #expect(reminderRecord(PhoneReminder(id: i.id, dueDay: i.day, dueMinute: i.minute, list: "", color: i.color,
                                             title: i.title), show: i.show) == hex(c.hex), "\(i.title)")
    }
    let order = r.order.in.map { PhoneReminder(id: $0.title, dueDay: $0.day, dueMinute: $0.minute, list: $0.list, color: 0, title: $0.title) }
    #expect(sortReminders(order).map(\.title) == r.order.titles)

    let h = FakeHost()
    h.todo = order
    #expect(await ask(h, call(RPCMethod.reminders, [3]))?.0 == .ask)
    h.given["weather.app"] = ["reminders": true]
    let got = try #require(await ask(h, call(RPCMethod.reminders, [3])))
    #expect(got.0 == .ok && got.1.count == 3 && got.1.allSatisfy { $0[7] & 4 != 0 }, "limit, text hidden by default")
    var id = Data()
    id.le(shortID("e"))
    #expect(await ask(h, call(RPCMethod.reminderDone, Array(id)))?.0 == .ok)
    #expect(!h.todo.contains { $0.title == "e" })
    #expect(await ask(h, call(RPCMethod.reminderDone, Array(id)))?.0 == .badRequest, "no such reminder now")
    #expect(await ask(h, call(RPCMethod.caps))?.1
        == [Data([RPCMethod.reminders, RPCMethod.reminderDone, RPCMethod.reminderLists]) + storageIDs])
}

@Test @MainActor func rpcReminderLists() async throws {
    for c in rv.reminders.lists {
        let i = c.in
        #expect(reminderListRecord(PhoneReminderList(id: i.id, name: i.name, color: i.color), count: i.count, show: i.show)
            == hex(c.hex), "\(i.name)")
    }
    let h = FakeHost()
    h.given["weather.app"] = ["reminders": true]
    h.lists = [PhoneReminderList(id: "w", name: "Work", color: 31), PhoneReminderList(id: "h", name: "Home", color: 2016),
               PhoneReminderList(id: "e", name: "Empty", color: 0)]
    h.todo = ["a", "b", "c"].map { PhoneReminder(id: $0, dueDay: nil, dueMinute: nil, list: "", color: 0, title: $0,
                                                 listID: $0 == "a" ? "w" : "h") }
    let got = try #require(await ask(h, call(RPCMethod.reminderLists)))
    #expect(got.0 == .ok)
    #expect(got.1.map { Array($0) }.map { "\($0[4])/\($0[5])/\($0.count)" } == ["0/4/8", "2/4/8", "1/4/8"],
            "by name: Empty, Home, Work; counts; names hidden")
    var arg = Data([20])
    arg.le(shortID("h"))
    let home = try #require(await ask(h, call(RPCMethod.reminders, Array(arg))))
    #expect(home.0 == .ok && home.1.count == 2, "one list's")
    arg = Data([20])
    arg.le(shortID("nope"))
    #expect(try #require(await ask(h, call(RPCMethod.reminders, Array(arg)))).1.isEmpty)
    h.given["weather.app"] = [:]
    #expect(await ask(h, call(RPCMethod.reminderLists))?.0 == .ask)
}

@Test @MainActor func rpcMedia() async {
    for m in rv.media {
        let i = m.in
        #expect(mediaRecord(NowPlaying(playing: i.playing, position: i.position, duration: i.duration, app: i.app,
                                       title: i.title, artist: i.artist)) == hex(m.hex), "\(i.title)")
    }
    let h = FakeHost()
    #expect(await ask(h, call(RPCMethod.media))?.0 == .unavailable, "iOS has no other apps' players")
    #expect(await ask(h, call(RPCMethod.mediaControl, [2]))?.0 == .unavailable)
    #expect(h.asked.isEmpty)
}

@Test @MainActor func rpcJobs() async throws {
    for c in rv.jobs {
        let got = parseJob(hex(c.payload))
        if c.bad == true { #expect(got == nil, "\(c.note ?? c.payload)") } else {
            let j = c.job!
            #expect(got == RefreshJob(id: j.id, minutes: j.minutes, kind: JobKind(rawValue: j.kind)!,
                                      target: PushKind(rawValue: j.target)!, spec: hex(j.spec)), "\(c.payload)")
            #expect(got?.cap == j.cap)
        }
    }
    var j = RefreshJob(id: 0, minutes: 15, kind: .weather, spec: Data([3]))
    let t0 = Date(timeIntervalSince1970: 1000)
    #expect(j.due(t0), "never run: due")
    j.last = t0
    #expect(!j.due(t0 + 14 * 60) && j.due(t0 + 15 * 60))
    j.on = false
    #expect(!j.due(t0 + 3600), "switched off")

    let h = FakeHost()
    let set = call(RPCMethod.jobSet, [0, 1] + Array(hex(rv.jobs[0].payload)), id: 3)
    #expect(await ask(h, set)?.0 == .ask, "the job asks for its cap")
    #expect(h.asked == ["weather.app http:api.example.com"])
    h.given["weather.app"] = ["http:api.example.com": true, "weather": true]
    #expect(await ask(h, set)?.0 == .ok)
    let job = try #require(h.jobs["weather.app"]?.first)
    #expect(try await runJob(job, package: "weather.app", host: h) == [Data([200, 0, 2, 0]), Data("ok".utf8)])
    #expect(try await runJob(RefreshJob(id: 1, minutes: 15, kind: .weather, spec: Data([2])), package: "weather.app", host: h).count == 3)
    h.given["weather.app"] = ["weather": true]
    await #expect(throws: RPCStatus.denied) { try await runJob(job, package: "weather.app", host: h) }
    #expect(await ask(h, call(RPCMethod.jobDelete, [0]))?.0 == .ok)
    #expect(h.jobs["weather.app"] == [])
}

/// WeatherKit starts a day at midnight at the place; the watch counts days on the phone's clock.
@Test func forecastDayOnPhoneClock() {
    func cal(_ id: String) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: id)!; return c }
    func midnight(_ day: Int, _ id: String) -> Date { cal(id).date(from: DateComponents(year: 2026, month: 11, day: day))! }
    let now = midnight(22, "America/New_York") + 10 * 3600 // 10:00 on the 22nd in New York
    for zone in ["America/New_York", "Europe/London", "Europe/Moscow", "America/Los_Angeles", "Pacific/Honolulu"] {
        let ny = cal("America/New_York")
        #expect(forecastDay(midnight(22, zone), now: now, calendar: ny) == 0, "\(zone)")
        #expect(forecastDay(midnight(23, zone), now: now, calendar: ny) == 1, "\(zone)")
    }
}

@Test @MainActor func speechCancellationIsScopedToTheOperation() {
    let streams = SpeechStreams()
    let first = streams.start("notes", requestId: 1)
    let task = Task { @MainActor in await Task.yield() }
    streams.attach("notes", operation: first, task: task)
    let second = streams.start("notes", requestId: 2)
    #expect(task.isCancelled)
    let next = Task { @MainActor in await Task.yield() }
    streams.attach("notes", operation: second, task: next)
    streams.cancel("notes", operation: first)
    #expect(!next.isCancelled)
    streams.cancel("notes", operation: second)
    #expect(next.isCancelled)
}
