import CoreLocation
import EventKit
import Speech
import UIKit
import UserNotifications
import WeatherKit
import WireKit

// The phone's side of the miniapp services (docs/miniapp-rpc.md, "Methods"): EventKit, CoreLocation, WeatherKit,
// URLSession. Grants come from Permissions; the byte layouts and the dispatcher live in WireKit (RPC.swift).

@MainActor final class PhoneServices: NSObject, RPCHost {
    static let shared = PhoneServices()

    private var events = EKEventStore()
    private let locations = CLLocationManager()
    private var fix: CheckedContinuation<Void, Never>?
    /// rounded coordinate → locality
    private var places: [String: String] = [:]
    /// `located`: from a fresh fix, or one that was asked for. Otherwise only the card reuses it.
    private var cached: (at: Date, located: Bool, now: CurrentWeather, hours: [HourWeather], days: [DayWeather])?

    override init() {
        super.init()
        locations.delegate = self
        locations.desiredAccuracy = kCLLocationAccuracyReduced
    }

    // MARK: grants

    func grants(_ package: String) -> [String: Bool] { Permissions.shared.grants(package) }
    func ask(_ package: String, _ cap: String, write: Bool) { Permissions.shared.ask(package, cap, write: write) }
    let state = RPCState(storage: PhoneServices.storage)

    /// Watch apps' key/value stores (storage, 0x60–0x62): Application Support, kept out of backups.
    static let storage: KeyValueStore = {
        var dir = URL.applicationSupportDirectory.appending(path: "storage", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
        return KeyValueStore(root: dir)
    }()
    /// "package|host" → the cookies the host set for that app's requests.
    /// ponytail: in memory, gone with the process; Keychain if apps need a login to outlive that.
    private var cookies: [String: [HTTPCookie]] = [:]

    func saveJob(_ package: String, _ job: RefreshJob) { Jobs.shared.set(package, job) }
    func deleteJob(_ package: String, _ id: Int) { Jobs.shared.delete(package, id) }

    func clearCookies(_ package: String) { cookies = cookies.filter { !$0.key.hasPrefix("\(package)|") } }
    func showText(_ package: String) -> Bool { Permissions.shared.showText(package) }
    let notificationsAvailable = false

    func osAllowed(_ cap: String) -> Bool {
        switch cap {
        case "calendar": EKEventStore.authorizationStatus(for: .event) == .fullAccess
        case "reminders": EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        case "location", "weather": [.authorizedWhenInUse, .authorizedAlways].contains(locations.authorizationStatus)
        case "notifications": false
        // ponytail: the system drops a notification the user turned off; no sync read of that here
        case "notify": true
        case "transcription", "hosted": true // speech permission or guarded Hosted key checked in transcribe
        case "documents": true // folder selection checked in Documents
        case "home", "home.secure": HomeService.shared.authorized
        default: cap.hasPrefix("http:")
        }
    }

    /// Allow on the Permissions screen: the OS prompt for what the cap needs.
    func requestOS(_ cap: String) async {
        switch cap {
        case "calendar":
            _ = try? await events.requestFullAccessToEvents()
            events = EKEventStore() // a store made before the grant sees no calendars
        case "reminders":
            _ = try? await events.requestFullAccessToReminders()
            events = EKEventStore()
        case "location", "weather":
            if locations.authorizationStatus == .notDetermined { locations.requestWhenInUseAuthorization() }
        case "notify":
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        case "transcription":
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                _ = await requestSpeechAuthorization()
            }
        case "home", "home.secure":
            HomeService.shared.start()
        default: break
        }
    }

    // MARK: services

    func homeRooms() async throws -> (HomeState, [HomeRoom]) { try await HomeService.shared.rooms() }
    func homeControls(room: UInt16) async throws -> (HomeState, [HomeControl]) { try await HomeService.shared.controls(room: room) }
    func homeScenes() async throws -> (HomeState, [HomeScene]) { try await HomeService.shared.scenes() }
    func homeControl(_ id: UInt16) -> HomeControl? { HomeService.shared.control(id) }
    func homeScene(_ id: UInt16) -> HomeScene? { HomeService.shared.scene(id) }
    func homeSet(_ id: UInt16, _ write: HomeWrite, package: String) async throws -> (HomeState, HomeControl) {
        try await HomeService.shared.set(id, write, package: package)
    }
    func homeRun(_ id: UInt16, package: String) async throws -> HomeState { try await HomeService.shared.run(id, package: package) }

    func calendar(fromDay: Int, days: Int) async throws -> [CalendarEvent] {
        let cal = Calendar.current, now = Date.now
        let start = cal.date(byAdding: .day, value: fromDay, to: cal.startOfDay(for: now))!
        let end = cal.date(byAdding: .day, value: days, to: start)!
        return events.events(matching: events.predicateForEvents(withStart: start, end: end, calendars: nil)).map { e in
            var (r, g, b) = (CGFloat(0), CGFloat(0), CGFloat(0))
            UIColor(cgColor: e.calendar.cgColor).getRed(&r, green: &g, blue: &b, alpha: nil)
            return CalendarEvent(start: e.startDate, end: e.endDate, allDay: e.isAllDay, now: now, calendar: cal,
                                 tentative: e.status == .tentative || e.availability == .tentative,
                                 color: rgb565(r, g, b), title: e.title ?? "")
        }
    }

    func reminders() async throws -> [PhoneReminder] {
        let store = events, cal = Calendar.current, today = cal.startOfDay(for: .now)
        let found: [EKReminder] = await withCheckedContinuation { c in
            store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) {
                nonisolated(unsafe) let r = $0 ?? []
                c.resume(returning: r)
            }
        }
        return found.map { r in
            var (red, green, blue) = (CGFloat(0), CGFloat(0), CGFloat(0))
            UIColor(cgColor: r.calendar.cgColor).getRed(&red, green: &green, blue: &blue, alpha: nil)
            let due = r.dueDateComponents.flatMap { cal.date(from: $0) }
            let timed = r.dueDateComponents?.hour != nil
            return PhoneReminder(id: r.calendarItemIdentifier,
                                 dueDay: due.flatMap { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: $0)).day },
                                 dueMinute: timed ? due.map { cal.component(.hour, from: $0) * 60 + cal.component(.minute, from: $0) } : nil,
                                 list: r.calendar.title, color: rgb565(red, green, blue), title: r.title ?? "",
                                 listID: r.calendar.calendarIdentifier)
        }
    }

    func reminderLists() async throws -> [PhoneReminderList] {
        events.calendars(for: .reminder).map { c in
            var (red, green, blue) = (CGFloat(0), CGFloat(0), CGFloat(0))
            UIColor(cgColor: c.cgColor).getRed(&red, green: &green, blue: &blue, alpha: nil)
            return PhoneReminderList(id: c.calendarIdentifier, name: c.title, color: rgb565(red, green, blue))
        }
    }

    func completeReminder(_ id: String) async throws {
        guard let r = events.calendarItem(withIdentifier: id) as? EKReminder else { throw RPCStatus.badRequest }
        r.isCompleted = true
        try events.save(r, commit: true)
    }

    func location() async throws -> LocationFix {
        let loc = try await lastLocation()
        return LocationFix(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                           ageMin: Int(-loc.timestamp.timeIntervalSinceNow / 60), place: await locality(loc))
    }

    func weather() async throws -> (now: WeatherNow, hours: WeatherHours?, days: [WeatherDay]) {
        try await fetchForecast(locate: true)
        guard let forecast = forecast() else { throw RPCStatus.unavailable }
        return forecast
    }

    /// Weather's card from the same forecast, a stale copy when there's no new one. It never asks for a location
    /// fix: it runs in the background, so the last known one has to do.
    func weatherCardRecord() async -> Data? {
        try? await fetchForecast(locate: false)
        let time = Date.now // one for both, or they could fall on either side of an hour
        guard let w = forecast(at: time) else { return nil }
        let hours = w.hours.flatMap { weatherRecord($0, limit: 4) }
        let fahrenheit = Self.storage.get(weatherPackage, weatherUnitKey)?.first == 1 // the unit Weather shows
        return weatherCard([weatherRecord(w.now)] + (hours.map { [$0] } ?? []),
                           hour: Calendar.current.component(.hour, from: time), fahrenheit: fahrenheit)
    }

    private func fetchForecast(locate: Bool) async throws {
        if let cached, -cached.at.timeIntervalSinceNow <= 30 * 60, cached.located || !locate { return }
        let loc: CLLocation
        if locate {
            loc = try await lastLocation()
        } else {
            guard let last = locations.location else { throw RPCStatus.unavailable }
            loc = last
        }
        let (now, hourly, daily) = try await withDeadline(.seconds(6)) {
            try await WeatherService.shared.weather(for: loc, including: .current, .hourly, .daily)
        }
        cached = (.now, locate || -loc.timestamp.timeIntervalSinceNow <= 15 * 60, now, Array(hourly), Array(daily))
    }

    /// The cached forecast as of `time`.
    private func forecast(at time: Date = .now) -> (now: WeatherNow, hours: WeatherHours?, days: [WeatherDay])? {
        guard let cached else { return nil }
        let cal = Calendar.current
        let c = cached.now
        let now = WeatherNow(temp: c.temperature.converted(to: .celsius).value, code: wmo(c.condition),
                             wind: c.wind.speed.converted(to: .metersPerSecond).value,
                             humidity: Int((c.humidity * 100).rounded()),
                             ageMin: Int(-cached.at.timeIntervalSinceNow / 60))
        let days = cached.days.compactMap { d -> WeatherDay? in
            let day = forecastDay(d.date, now: time, calendar: cal)
            guard day >= 0 else { return nil }
            return WeatherDay(day: day, min: d.lowTemperature.converted(to: .celsius).value,
                              max: d.highTemperature.converted(to: .celsius).value, code: wmo(d.condition),
                              precip: Int((d.precipitationChance * 100).rounded()))
        }
        let hours = cached.hours.map { h in
            (start: h.date, hour: WeatherHour(temp: h.temperature.converted(to: .celsius).value, code: wmo(h.condition),
                                              precip: Int((h.precipitationChance * 100).rounded()), night: !h.isDaylight))
        }
        return (now, currentHours(hours, now: time, calendar: cal), days)
    }

    /// With the user's headers for (package, host) and its cookie jar; neither goes to the watch or the log.
    /// ponytail: cookies set on a redirect's own response are not kept.
    func http(_ call: HTTPCall, package: String) async throws -> (code: Int, body: Data) {
        try await http(call, package: package, limit: httpBodyMax)
    }

    /// `limit`: the longest body, what the watch takes unless a settings page asks.
    func http(_ call: HTTPCall, package: String, limit: Int) async throws -> (code: Int, body: Data) {
        let bearer = try await Logins.shared.bearer(package, call.host)
        let user = Permissions.shared.headers(package, call.host)
        guard let filled = withSecrets(call, user) else { throw RPCStatus.badRequest }
        var req = URLRequest(url: filled.url, timeoutInterval: 6)
        req.httpMethod = call.method
        req.setValue("FMC-Companion", forHTTPHeaderField: "User-Agent")
        if !filled.body.isEmpty { req.httpBody = filled.body }
        for h in requestHeaders(user, body: call.body) {
            req.setValue(h.value, forHTTPHeaderField: h.name)
        }
        if let bearer { req.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        let key = "\(package)|\(call.host)", path = filled.url.path.isEmpty ? "/" : filled.url.path
        let jar = (cookies[key] ?? []).filter { ($0.expiresDate ?? .distantFuture) > .now && path.hasPrefix($0.path) }
        for (k, v) in HTTPCookie.requestHeaderFields(with: jar) { req.setValue(v, forHTTPHeaderField: k) }
        let r = try await withDeadline(.seconds(6)) { [req] in
            let (bytes, response) = try await Self.http.bytes(for: req, delegate: SameHost())
            var body = Data()
            for try await b in bytes {
                body.append(b)
                if body.count > limit { throw RPCStatus.tooLarge }
            }
            let http = response as? HTTPURLResponse
            let fields = (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) {
                if let k = $1.key as? String, let v = $1.value as? String { $0[k] = v }
            }
            return (http?.statusCode ?? 0, body, fields, http?.url ?? req.url!)
        }
        if r.0 == 401, let bearer { Logins.shared.refused(package, call.host, bearer) }
        let set = HTTPCookie.cookies(withResponseHeaderFields: r.2, for: r.3)
        if !set.isEmpty {
            cookies[key] = (cookies[key] ?? []).filter { c in !set.contains { $0.name == c.name && $0.path == c.path } } + set
        }
        return (r.0, r.1)
    }

    func documents(_ package: String, _ method: UInt8, _ args: Data) async throws -> [Data] {
        try await Documents.shared.handle(package, method: method, args: args)
    }

    func transcribe(_ package: String, wav: Data) async throws -> String {
        try await SpeechService.transcribe(package, wav: wav)
    }

    func notifications(limit: Int) async throws -> [PhoneNotification] { throw RPCStatus.unavailable }

    /// A local notification with the default sound, or none. "Find my phone" is the same with its sound on: critical
    /// alerts need Apple's entitlement and iOS gives a background app no way to play its own audio.
    func notify(_ package: String, _ alert: PhoneAlert) async throws {
        let app = StoreApps.shared.listing(package)?.name ?? package
        let n = UNMutableNotificationContent()
        n.title = alert.find ? String(localized: "Find my phone") : alert.title.isEmpty ? app : alert.title
        n.body = alert.find && alert.body.isEmpty ? String(localized: "\(app) on your watch is looking for this phone.") : alert.body
        if alert.sound || alert.find { n.sound = .default }
        n.userInfo = ["package": package]
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "notify-\(package)-\(UUID().uuidString)", content: n, trigger: nil))
    }

    /// figOS's own find-phone tile: the notification above on, or taken away. Whether it's out with its sound.
    func find(_ on: Bool) async -> Bool {
        let c = UNUserNotificationCenter.current(), id = "find-phone"
        c.removeDeliveredNotifications(withIdentifiers: [id])
        guard on, await c.notificationSettings().soundSetting == .enabled else { return false }
        let n = UNMutableNotificationContent()
        n.title = String(localized: "Find my phone")
        n.body = String(localized: "\("figOS") on your watch is looking for this phone.")
        n.sound = .default
        return (try? await c.add(UNNotificationRequest(identifier: id, content: n, trigger: nil))) != nil
    }

    func battery() async throws -> (level: Int, charging: Bool) {
        let d = UIDevice.current
        d.isBatteryMonitoringEnabled = true
        guard d.batteryLevel >= 0 else { throw RPCStatus.unavailable } // the simulator, or unknown
        return (Int((d.batteryLevel * 100).rounded()), d.batteryState == .charging || d.batteryState == .full)
    }

    private static let http: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 6
        return URLSession(configuration: c)
    }()

    // MARK: location

    /// The last known fix; a fresh one first when it is over 15 min old and one comes within 3 s (foreground, or
    /// whatever When In Use allows in the background).
    private func lastLocation() async throws -> CLLocation {
        if osAllowed("location"), locations.location.map({ -$0.timestamp.timeIntervalSinceNow > 15 * 60 }) ?? true {
            await refresh(within: .seconds(3))
        }
        guard let loc = locations.location else { throw RPCStatus.unavailable }
        return loc
    }

    /// Called when the app comes to the foreground, too.
    func refresh(within limit: Duration) async {
        guard osAllowed("location"), fix == nil else { return }
        locations.requestLocation()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: limit)
            self?.settle()
        }
        await withCheckedContinuation { fix = $0 }
        timer.cancel()
    }

    private func settle() {
        fix?.resume()
        fix = nil
    }

    /// ponytail: CLGeocoder (deprecated in iOS 26 for MapKit's reverse geocoding, still works); cached per 0.1°.
    private func locality(_ loc: CLLocation) async -> String {
        let key = String(format: "%.1f,%.1f", loc.coordinate.latitude, loc.coordinate.longitude)
        if let p = places[key] { return p }
        let place = (try? await withDeadline(.seconds(2)) {
            try await CLGeocoder().reverseGeocodeLocation(loc).first?.locality ?? ""
        }) ?? ""
        if !place.isEmpty { places[key] = place }
        return place
    }
}

extension PhoneServices: CLLocationManagerDelegate {
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        MainActor.assumeIsolated { settle() }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { settle() }
    }
}

/// Redirects only within the URL's host; a redirect elsewhere answers with its 3xx.
private final class NoSpeechRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest) async -> URLRequest? { nil }
}

final class SameHost: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                    newRequest: URLRequest) async -> URLRequest? {
        let from = task.originalRequest?.url
        guard let to = newRequest.url, to.scheme == "https", to.host?.lowercased() == from?.host?.lowercased()
        else { return nil }
        return newRequest
    }
}

/// WeatherKit's condition as the WMO code Open-Meteo gives (the code table in docs/miniapp-rpc.md).
/// ponytail: nearest code by eye; wind-only conditions read as mostly clear.
func wmo(_ c: WeatherCondition) -> Int {
    switch c {
    case .clear, .hot, .frigid: 0
    case .mostlyClear, .breezy, .windy: 1
    case .partlyCloudy: 2
    case .mostlyCloudy, .cloudy: 3
    case .foggy, .haze, .smoky, .blowingDust: 45
    case .drizzle: 53
    case .freezingDrizzle: 56
    case .sunShowers: 80
    case .rain: 63
    case .heavyRain: 65
    case .freezingRain, .sleet, .wintryMix: 67
    case .flurries, .sunFlurries: 71
    case .snow, .blowingSnow: 73
    case .heavySnow, .blizzard: 75
    case .isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms, .tropicalStorm, .hurricane: 95
    case .hail: 96
    case .strongStorms: 99
    @unknown default: 3
    }
}

private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
    await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { status in
            continuation.resume(returning: status)
        }
    }
}

private func recognizeSpeech(url: URL) async throws -> String {
    guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
        throw RPCStatus.unavailable
    }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.shouldReportPartialResults = false
    request.requiresOnDeviceRecognition = true
    let state = SpeechRecognitionState()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            if Task.isCancelled {
                continuation.resume(throwing: RPCStatus.unavailable)
                return
            }
            state.setContinuation(continuation)
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    let nsError = error as NSError
                    let status: RPCStatus = nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1700
                        ? .denied : .unavailable
                    state.finish(.failure(status))
                    return
                }
                if let result, result.isFinal {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    state.finish(.success(text))
                }
            }
            state.setTask(task)
        }
    } onCancel: {
        state.cancel()
    }
}

private final class SpeechRecognitionState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var task: SFSpeechRecognitionTask?
    private var cancelled = false

    func setContinuation(_ c: CheckedContinuation<String, Error>) {
        let alreadyCancelled = lock.withLock {
            if cancelled { return true }
            continuation = c
            return false
        }
        if alreadyCancelled { c.resume(throwing: CancellationError()) }
    }

    func setTask(_ t: SFSpeechRecognitionTask) {
        let shouldCancel = lock.withLock {
            task = t
            return cancelled
        }
        if shouldCancel { t.cancel() }
    }

    func finish(_ result: Result<String, Error>) {
        let c = lock.withLock { () -> CheckedContinuation<String, Error>? in
            defer { continuation = nil }
            return continuation
        }
        c?.resume(with: result)
    }

    func cancel() {
        let (t, c) = lock.withLock { () -> (SFSpeechRecognitionTask?, CheckedContinuation<String, Error>?) in
            cancelled = true
            defer { continuation = nil }
            return (task, continuation)
        }
        t?.cancel()
        c?.resume(throwing: RPCStatus.unavailable)
    }
}

// MARK: - Speech providers

@MainActor private protocol SpeechProvider {
    func recognize(_ package: String, wav: Data) async throws -> String
}

@MainActor private enum SpeechService {
    static func transcribe(_ package: String, wav: Data) async throws -> String {
        let permissions = Permissions.shared
        var providers: [any SpeechProvider] = [DeviceSpeech()]
        if permissions.grants(package)["hosted"] == true, let config = permissions.endpoint(package) {
            providers.append(WhisperSpeech(config: config))
        }
        if permissions.transcriberOrder(package) == .hostedFirst { providers.reverse() }
        var failure: Error = RPCStatus.unavailable
        for provider in providers {
            try Task.checkCancellation()
            guard permissions.grants(package)["transcription"] == true else { throw RPCStatus.denied }
            do { return try await provider.recognize(package, wav: wav) }
            catch { failure = error }
        }
        throw failure
    }
}

// The generic RPC timeout permits detached work. Speech must stop its children on cancellation.
private func speechDeadline<T: Sendable>(
    _ limit: Duration, _ work: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        defer { group.cancelAll() }
        group.addTask {
            try Task.checkCancellation()
            return try await work()
        }
        group.addTask {
            try await Task.sleep(for: limit)
            throw RPCStatus.unavailable
        }
        guard let value = try await group.next() else { throw CancellationError() }
        return value
    }
}

@MainActor private func logTranscribe(_ package: String, engine: String, status: RPCStatus) {
    let i = Int(status.rawValue)
    let label = i < DevLog.statuses.count ? DevLog.statuses[i] : "\(i)"
    DevLog.shared.log("\(package) audio.transcribe [\(engine)] → \(label)")
}

@MainActor private struct DeviceSpeech: SpeechProvider {
    func recognize(_ package: String, wav: Data) async throws -> String {
        var auth = SFSpeechRecognizer.authorizationStatus()
        if auth == .notDetermined {
            auth = await requestSpeechAuthorization()
        }
        try Task.checkCancellation()
        guard auth == .authorized else {
            logTranscribe(package, engine: "system", status: .denied)
            throw RPCStatus.denied
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            logTranscribe(package, engine: "system", status: .unavailable)
            throw RPCStatus.unavailable
        }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-\(UUID().uuidString).wav")
        do {
            try wav.write(to: tempURL, options: .atomic)
        } catch {
            logTranscribe(package, engine: "system", status: .unavailable)
            throw RPCStatus.unavailable
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            let text = try await speechDeadline(.seconds(20)) {
                try await recognizeSpeech(url: tempURL)
            }
            logTranscribe(package, engine: "system", status: .ok)
            return text
        } catch let status as RPCStatus {
            logTranscribe(package, engine: "system", status: status)
            throw status
        } catch {
            logTranscribe(package, engine: "system", status: .unavailable)
            throw RPCStatus.unavailable
        }
    }
}

@MainActor private struct WhisperSpeech: SpeechProvider {
    let config: Permissions.SpeechEndpoint

    private static let hosted: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    func recognize(_ package: String, wav: Data) async throws -> String {
        guard Permissions.shared.grants(package)["transcription"] == true,
              Permissions.shared.grants(package)["hosted"] == true,
              let provider = Permissions.shared.endpoint(package), provider == config else {
            logTranscribe(package, engine: "hosted", status: .denied)
            throw RPCStatus.denied
        }
        var req = URLRequest(url: provider.url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("FMC-Companion", forHTTPHeaderField: "User-Agent")
        req.setValue("Bearer \(provider.token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(hostedBoundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = hostedMultipart(wav: wav, model: provider.model)
        let code: Int
        let body: Data
        do {
            (code, body) = try await speechDeadline(.seconds(25)) { [req, session = Self.hosted] in
                let (bytes, response) = try await session.bytes(for: req, delegate: NoSpeechRedirect())
                var body = Data()
                for try await b in bytes {
                    body.append(b)
                    if body.count > 8192 { throw RPCStatus.unavailable }
                }
                return ((response as? HTTPURLResponse)?.statusCode ?? 0, body)
            }
        } catch let status as RPCStatus {
            logTranscribe(package, engine: "hosted", status: status)
            throw status
        } catch {
            logTranscribe(package, engine: "hosted", status: .unavailable)
            throw RPCStatus.unavailable
        }
        switch code {
        case 200..<300:
            let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            logTranscribe(package, engine: "hosted", status: .ok)
            return text
        case 401, 403:
            logTranscribe(package, engine: "hosted", status: .denied)
            throw RPCStatus.denied
        case 413:
            logTranscribe(package, engine: "hosted", status: .tooLarge)
            throw RPCStatus.tooLarge
        default:
            logTranscribe(package, engine: "hosted", status: .unavailable)
            throw RPCStatus.unavailable
        }
    }
}
