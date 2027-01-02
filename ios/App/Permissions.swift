import SwiftUI
import UserNotifications
import WireKit

// The user's answers per watch app (docs/miniapp-rpc.md, "Permissions"): grants keyed by package name, pending asks,
// "Show text on the watch". A local notification asks, at most once a day per package and cap.
// ponytail: UserDefaults, a handful of packages; move to a file if this grows past that.

@MainActor @Observable final class Permissions {
    static let shared = Permissions()
    private static let key = "rpc-permissions"

    enum TranscriberOrder: String, Codable, CaseIterable, Sendable {
        case systemFirst
        case hostedFirst

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: value) ?? .systemFirst
        }
    }

    struct Store: Codable {
        /// package → cap → allowed
        var grants: [String: [String: Bool]] = [:]
        /// package → cap → last notified
        var asked: [String: [String: Date]] = [:]
        var showText: Set<String> = []
        /// package → speech recognition priority order
        var transcriberOrder: [String: TranscriberOrder] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            grants = try c.decodeIfPresent([String: [String: Bool]].self, forKey: .grants) ?? [:]
            asked = try c.decodeIfPresent([String: [String: Date]].self, forKey: .asked) ?? [:]
            showText = try c.decodeIfPresent(Set<String>.self, forKey: .showText) ?? []
            transcriberOrder = try c.decodeIfPresent([String: TranscriberOrder].self, forKey: .transcriberOrder) ?? [:]
        }
    }

    private(set) var store: Store
    /// The package whose ask notification was tapped: the Watch tab opens its page.
    var open: String?

    private init() {
        store = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Store.self, from: $0) }
            ?? Store()
        // Legacy upload grants must never authorize a new endpoint.
        for pkg in packages where caps(pkg).contains("groq") {
            store.grants[pkg]?["groq"] = nil
            store.asked[pkg]?["groq"] = nil
            Keychain.set("g|\(pkg)", nil)
            save()
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(store), forKey: Self.key)
    }

    var packages: [String] { Set(store.grants.keys).union(store.asked.keys).sorted() }

    struct Ask: Hashable { let package: String, cap: String }

    /// Asked and not answered.
    var pending: [Ask] {
        store.asked.flatMap { p, caps in caps.keys.filter { store.grants[p]?[$0] == nil }.map { Ask(package: p, cap: $0) } }
            .sorted { ($0.package, $0.cap) < ($1.package, $1.cap) }
    }

    func grants(_ package: String) -> [String: Bool] { store.grants[package] ?? [:] }

    /// Every cap the package asked for or has an answer for.
    func caps(_ package: String) -> [String] {
        Set(grants(package).keys).union(store.asked[package].map { Array($0.keys) } ?? []).sorted()
    }

    func isPending(_ package: String, _ cap: String) -> Bool {
        store.asked[package]?[cap] != nil && store.grants[package]?[cap] == nil
    }

    func pendingCount(_ package: String) -> Int { caps(package).filter { isPending(package, $0) }.count }

    /// Forgets every answer, the headers, the sign-ins, the Hosted key and the cookies: the next calls ask again.
    func reset(_ package: String) {
        for cap in caps(package) where cap.hasPrefix("http:") {
            setHeaders(package, String(cap.dropFirst(5)), [])
            Logins.shared.set(package, String(cap.dropFirst(5)), nil)
        }
        setEndpoint(package, nil)
        PhoneServices.shared.clearCookies(package)
        Jobs.shared.clear(package)
        Task { await Documents.shared.reset(package) }
        store.grants[package] = nil
        store.asked[package] = nil
        store.showText.remove(package)
        store.transcriberOrder[package] = nil
        save()
    }

    /// `write`: http.request, which can change data on the host.
    func ask(_ package: String, _ cap: String, write: Bool = false, now: Date = .now) {
        if let last = store.asked[package]?[cap], now.timeIntervalSince(last) < 86_400 { return }
        store.asked[package, default: [:]][cap] = now
        save()
        let n = UNMutableNotificationContent()
        n.title = write ? String(localized: "\(package) wants to read and change data on \(String(cap.dropFirst(5)))")
            : String(localized: "\(package) wants \(Self.label(cap))")
        n.body = String(localized: "Allow or deny it in FMC Companion.")
        n.userInfo = ["package": package]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "ask-\(package)-\(cap)", content: n,
                                                                    trigger: nil))
    }

    /// Allow also asks for the OS permission the cap needs.
    func set(_ package: String, _ cap: String, _ allowed: Bool) {
        store.grants[package, default: [:]][cap] = allowed
        save()
        if allowed { Task { await PhoneServices.shared.requestOS(cap) } }
    }

    /// The headers the user set for the app's requests to `host`: in the Keychain, never logged or sent to the watch.
    func headers(_ package: String, _ host: String) -> [HTTPHeader] {
        Keychain.get("h|\(package)|\(host)").flatMap { try? JSONDecoder().decode([HTTPHeader].self, from: Data($0.utf8)) } ?? []
    }

    func setHeaders(_ package: String, _ host: String, _ list: [HTTPHeader]) {
        // a token set by hand takes over from a sign-in
        if list.contains(where: { $0.name.lowercased() == "authorization" }) { Logins.shared.set(package, host, nil) }
        let json = try? JSONEncoder().encode(list)
        Keychain.set("h|\(package)|\(host)", list.isEmpty ? nil : json.flatMap { String(data: $0, encoding: .utf8) })
    }

    /// One header from the app's settings page; an empty value removes it. The host then shows on the app's page as
    /// waiting for an answer: the user can allow it before the watch asks, and Reset finds its headers.
    func setHeader(_ package: String, _ host: String, _ h: HTTPHeader) {
        let others = headers(package, host).filter { $0.name.caseInsensitiveCompare(h.name) != .orderedSame }
        setHeaders(package, host, h.value.isEmpty ? others : others + [h])
        guard !h.value.isEmpty, !caps(package).contains("http:\(host)") else { return }
        store.asked[package, default: [:]]["http:\(host)"] = .now
        save()
    }

    struct SpeechEndpoint: Codable, Equatable {
        let url: URL
        let model: String
        let token: String

        var valid: Bool {
            url.scheme == "https" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil &&
            url.query == nil && url.fragment == nil && !model.isEmpty && !token.isEmpty &&
            (model + token).rangeOfCharacter(from: .controlCharacters) == nil
        }
    }

    func endpoint(_ package: String) -> SpeechEndpoint? {
        guard let raw = Keychain.get("speech|\(package)"),
              let value = try? JSONDecoder().decode(SpeechEndpoint.self, from: Data(raw.utf8)),
              value.valid else { return nil }
        return value
    }

    func setEndpoint(_ package: String, _ value: SpeechEndpoint?) {
        guard value?.valid != false else { return }
        let data = value.flatMap { try? JSONEncoder().encode($0) }
        Keychain.set("speech|\(package)", data.map { String(decoding: $0, as: UTF8.self) })
        Keychain.set("g|\(package)", nil)
    }

    func transcriberOrder(_ package: String) -> TranscriberOrder {
        store.transcriberOrder[package] ?? .systemFirst
    }

    func setTranscriberOrder(_ package: String, _ order: TranscriberOrder) {
        store.transcriberOrder[package] = order
        save()
    }

    func showText(_ package: String) -> Bool { store.showText.contains(package) }

    func setShowText(_ package: String, _ on: Bool) {
        if on { store.showText.insert(package) } else { store.showText.remove(package) }
        save()
    }

    static func label(_ cap: String) -> String {
        switch cap {
        case "calendar": String(localized: "your calendar")
        case "reminders": String(localized: "your reminders")
        case "location": String(localized: "your approximate location")
        case "weather": String(localized: "the weather where you are")
        case "notifications": String(localized: "your notifications")
        case "notify": String(localized: "to send you notifications")
        case "transcription": String(localized: "to transcribe watch recordings on this phone")
        case "hosted": String(localized: "to send your voice to your speech provider for transcription")
        case "documents": String(localized: "to read and write files in a folder you choose")
        case "home": String(localized: "to see and control your Home accessories")
        case "home.secure": String(localized: "to lock, unlock and open your doors, garage doors and windows")
        default: cap.hasPrefix("http:") ? String(localized: "the web: \(String(cap.dropFirst(5)))") : cap
        }
    }
}

/// Watch apps' background jobs (job.set), per package, in UserDefaults. Not secret: an http job's URL and body are
/// what the app sent; the headers stay in the Keychain.
@MainActor @Observable final class Jobs {
    static let shared = Jobs()
    private static let key = "rpc-jobs"
    private static let outcomesKey = "rpc-job-outcomes"
    private(set) var all: [String: [RefreshJob]]

    /// What became of a job's last run, or of another push the phone makes for an app (Weather's card, `card`): shown
    /// under it on the app's page.
    struct Outcome: Codable, Equatable {
        var at: Date
        var text: String
    }
    /// "package#job id" → the last outcome
    private(set) var outcomes: [String: Outcome]
    /// "package#job id" → how many times the job was replaced or deleted. A run carries the count from its start, and
    /// what it finishes with is dropped if the job changed meanwhile, so an old run can't speak for the new job.
    private var generations: [String: Int] = [:]

    private init() {
        all = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: [RefreshJob]].self, from: $0) } ?? [:]
        outcomes = UserDefaults.standard.data(forKey: Self.outcomesKey).flatMap { try? JSONDecoder().decode([String: Outcome].self, from: $0) } ?? [:]
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key) }

    /// The job's count now, for a run to carry (see `generations`).
    func generation(_ package: String, _ id: Int) -> Int { generations["\(package)#\(id)"] ?? 0 }

    /// `generation`: the count the run started with; nil for a push that isn't a job (Weather's card).
    func record(_ package: String, _ id: String, _ text: String, at: Date = .now, generation: Int? = nil) {
        if let generation, generation != generations["\(package)#\(id)"] ?? 0 { return }
        outcomes["\(package)#\(id)"] = Outcome(at: at, text: text)
        UserDefaults.standard.set(try? JSONEncoder().encode(outcomes), forKey: Self.outcomesKey)
    }

    func outcome(_ package: String, _ id: String) -> Outcome? { outcomes["\(package)#\(id)"] }

    /// The line under a job: its last run and what became of it, or why it hasn't run.
    func status(_ package: String, _ job: RefreshJob) -> String {
        guard job.on else { return String(localized: "Off.") }
        guard let o = outcome(package, String(job.id)) else {
            return String(localized: "Not run yet. It runs while the phone is connected to the watch.")
        }
        return Self.line(o)
    }

    /// "Today 14:05: Sent to the watch."
    static func line(_ o: Outcome) -> String {
        let when = Calendar.current.isDateInToday(o.at) ? o.at.formatted(date: .omitted, time: .shortened)
            : o.at.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "\(when): \(o.text)")
    }

    func of(_ package: String) -> [RefreshJob] { (all[package] ?? []).sorted { $0.id < $1.id } }

    /// A new job with that id replaces the old one and runs soon; the user's switch stays as it was. What the old one
    /// did goes with it: the line says "Not run yet" until the new one runs.
    func set(_ package: String, _ job: RefreshJob) {
        var j = job
        j.on = all[package]?.first { $0.id == job.id }?.on ?? true
        j.last = nil
        all[package] = (all[package] ?? []).filter { $0.id != job.id } + [j]
        save()
        generations["\(package)#\(job.id)", default: 0] += 1
        outcomes["\(package)#\(job.id)"] = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(outcomes), forKey: Self.outcomesKey)
    }

    func delete(_ package: String, _ id: Int) {
        all[package]?.removeAll { $0.id == id }
        save()
        generations["\(package)#\(id)", default: 0] += 1
        outcomes["\(package)#\(id)"] = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(outcomes), forKey: Self.outcomesKey)
    }

    func clear(_ package: String) {
        all[package] = nil
        save()
        outcomes = outcomes.filter { !$0.key.hasPrefix(package + "#") }
        UserDefaults.standard.set(try? JSONEncoder().encode(outcomes), forKey: Self.outcomesKey)
    }

    func setOn(_ package: String, _ id: Int, _ on: Bool) {
        guard let i = all[package]?.firstIndex(where: { $0.id == id }) else { return }
        all[package]![i].on = on
        save()
    }

    func ran(_ package: String, _ id: Int, at: Date, generation: Int? = nil) {
        if let generation, generation != generations["\(package)#\(id)"] ?? 0 { return }
        guard let i = all[package]?.firstIndex(where: { $0.id == id }) else { return }
        all[package]![i].last = at
        save()
    }

    /// "Every 30 min: GET api.example.com/rate"
    static func label(_ j: RefreshJob) -> String {
        let what = switch j.kind {
        case .http: parseHTTPCall(j.spec).map { "\($0.method) \($0.url.absoluteString.replacingOccurrences(of: "https://", with: ""))" } ?? String(localized: "Web request")
        case .weather: String(localized: "Weather")
        case .calendar: String(localized: "Calendar")
        }
        let into = j.target == .widget ? String(localized: " → widget") : ""
        let every = j.minutes % 60 == 0 ? String(localized: "\(j.minutes / 60) h") : String(localized: "\(j.minutes) min")
        return String(localized: "Every \(every): \(what)\(into)")
    }
}

#if DEBUG
extension Permissions {
    /// Screenshots (`-apps asks`): an ask as the service records it, without the notification or saving it.
    func demoAsk(_ package: String, _ cap: String) { store.asked[package, default: [:]][cap] = .now }
}
#endif
