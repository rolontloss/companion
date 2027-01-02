import CoreLocation
import Foundation
import MapKit
import UIKit
import UserNotifications
import WireKit

// Turn by turn for the Vela Nav watch app (fmctools/apps apps/vela-nav). Apple's MapKit plans the route (no key, no
// account), the phone follows it with GPS and sends the watch the next turn, the road, the distances and the line
// in Vela Nav's own protocol (WireKit VelaNav.swift). Location runs only while a drive is on; then the app keeps
// running locked (UIBackgroundModes location), which also keeps the watch link up.
//
// What crosses BLE is what Vela itself sends: the turn, road names, and the route and your position in metres from
// where the drive started, never latitude and longitude, never the destination's name. Home and Work stay on the
// phone.

/// A place kept on the phone for the watch's Home and Work buttons.
struct SavedPlace: Codable, Equatable {
    var name: String
    var lat: Double
    var lon: Double

    var item: MKMapItem {
        let item: MKMapItem
        if #available(iOS 26, *) {
            item = MKMapItem(location: CLLocation(latitude: lat, longitude: lon), address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)))
        }
        item.name = name
        return item
    }
}

@MainActor @Observable final class Navigator: NSObject, CLLocationManagerDelegate {
    static let shared = Navigator()
    /// The watch app the turns go to.
    nonisolated static let package = "vela-nav"

    enum Mode: String, CaseIterable, Identifiable {
        case drive = "Drive", walk = "Walk"
        var id: String { rawValue }
    }

    /// Whether the watch gets what this screen shows.
    enum WatchLink: Equatable {
        /// Vela Nav is open on the watch and took the last message
        case receiving
        case notConnected
        case notInstalled
        /// installed, but not open (or it hasn't spoken since the link came up)
        case notOpen
        /// a call or an alert covers Vela Nav
        case busy
        /// not known yet (the app list wasn't read)
        case unknown
    }

    var mode: Mode = .drive
    private(set) var active = false
    private(set) var destinationName = ""
    /// What it is doing or what went wrong, for the screen.
    var status: String?
    /// Why there is no position yet (location off, approximate, a weak fix), for the screen.
    private(set) var locationProblem: String?
    /// The location problem is one Settings fixes.
    private(set) var settingsFix = false
    /// The last state sent and its road, for the screen.
    private(set) var current: DriveState?
    private(set) var road = ""
    private(set) var results: [MKMapItem] = []
    private(set) var searching = false
    private(set) var watch: WatchLink = .unknown
    /// Set when the Directions tab should come to the front (the start notification was tapped).
    var showTab = false

    var home: SavedPlace? { didSet { save("nav.home", home); owed.owe(places: true); kick() } }
    var work: SavedPlace? { didSet { save("nav.work", work); owed.owe(places: true); kick() } }

    private let manager = CLLocationManager()
    private var session: CLBackgroundActivitySession?
    private var destination: MKMapItem?
    private var follower: Follower?
    private var encoder = VelaEncoder()
    private var routeId: UInt8 = 0
    private var frameTag = 0
    private var lastSent = Date.distantPast
    private var lastRoadSent = ""
    private var rerouting = false
    private var reroutedAt = Date.distantPast
    private var arrivedAt: Date?
    /// How the last start from the watch went (`P`'s status).
    private var startStatus: StartStatus = .idle
    /// What the watch is still owed; the one sender takes it, newest only (no backlog after a pause).
    private var owed = VelaOwed()
    private let wake: AsyncStream<Void>.Continuation
    /// Vela Nav spoke since the link came up and took our last message: only then do states and the heartbeat go
    /// (messages go to whichever app is open, and one that never reads its inbox would hold the link for 10 s).
    private var appOpen = false

    override init() {
        let (stream, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.wake = wake
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
        home = load("nav.home")
        work = load("nav.work")
        owed = VelaOwed()
        Task { [weak self] in
            for await _ in stream { await self?.flush() }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    // MARK: places

    func search(_ text: String) async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; return }
        searching = true
        defer { searching = false }
        do {
            results = try await lookup(q)
            status = results.isEmpty ? String(localized: "Nothing found") : nil
        } catch {
            results = []
            status = String(localized: "Search failed: \(error.localizedDescription)")
        }
    }

    /// Places matching `query`, nearest first around where the phone is.
    func lookup(_ query: String) async throws -> [MKMapItem] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let here = manager.location {
            req.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        return try await MKLocalSearch(request: req).start().mapItems
    }

    func place(_ item: MKMapItem) -> SavedPlace {
        let c: CLLocationCoordinate2D
        if #available(iOS 26, *) { c = item.location.coordinate } else { c = item.placemark.coordinate }
        return SavedPlace(name: item.name ?? String(localized: "Place"), lat: c.latitude, lon: c.longitude)
    }

    static func subtitle(_ item: MKMapItem) -> String {
        if #available(iOS 26, *) { return item.address?.shortAddress ?? item.address?.fullAddress ?? "" }
        return item.placemark.title ?? ""
    }

    // MARK: a drive

    /// Plans the route from here and starts following it.
    func start(to item: MKMapItem) async {
        status = String(localized: "Finding a route\u{2026}")
        setStart(.starting)
        guard await locationAllowed() else {
            status = nil
            setStart(.failed)
            return
        }
        destination = item
        destinationName = item.name ?? String(localized: "Destination")
        // location first: MapKit plans from here, and a started update keeps the app running when locked
        beginUpdates()
        guard let route = await plan(to: item) else {
            setStart(.failed)
            if !active { endUpdates() }
            return
        }
        load(route)
        active = true
        arrivedAt = nil
        current = nil
        setStart(.idle)
        status = nil
        owed.owe(snapshot: true)
        kick()
    }

    /// The watch's Home or Work button. In the foreground (or with a drive running) it starts at once; in the
    /// background iOS won't start location, so a notification asks for one tap and the watch says so.
    func start(home isHome: Bool) {
        guard let p = isHome ? home : work else { setStart(.failed); return }
        if UIApplication.shared.applicationState == .active || session != nil {
            Task { await start(to: p.item) }
            return
        }
        setStart(.onPhone)
        let content = UNMutableNotificationContent()
        content.title = isHome ? String(localized: "Drive home") : String(localized: "Drive to work")
        content.body = String(localized: "Tap to start the directions on your watch.")
        content.userInfo = ["nav.start": isHome ? "home" : "work"]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "nav.start", content: content, trigger: nil))
    }

    /// The start notification was tapped: the app is in front now.
    func startFromNotification(_ kind: String) {
        showTab = true
        guard let p = kind == "home" ? home : work else { return }
        Task { await start(to: p.item) }
    }

    func stop() {
        guard active || follower != nil else { return }
        active = false
        follower = nil
        destination = nil
        current = nil
        road = ""
        endUpdates()
        // no drive: the watch drops the line
        owed.owe(state: true)
        kick()
    }

    private func plan(to item: MKMapItem) async -> MKRoute? {
        let req = MKDirections.Request()
        req.source = MKMapItem.forCurrentLocation()
        req.destination = item
        req.transportType = mode == .walk ? .walking : .automobile
        do {
            guard let r = try await MKDirections(request: req).calculate().routes.first else {
                status = String(localized: "No route there.")
                return nil
            }
            return r
        } catch {
            status = String(localized: "No route: \(error.localizedDescription)")
            return nil
        }
    }

    private func load(_ r: MKRoute) {
        var c = [CLLocationCoordinate2D](repeating: .init(), count: r.polyline.pointCount)
        r.polyline.getCoordinates(&c, range: NSRange(location: 0, length: c.count))
        var f = Follower(route: NavRoute(coords: c.map { ($0.latitude, $0.longitude) },
                                         steps: r.steps.map { ($0.distance, $0.instructions) },
                                         seconds: r.expectedTravelTime))
        f.imperial = Locale.current.measurementSystem == .us
        follower = f
        routeId &+= 1
        frameTag += 1
        lastRoadSent = ""
    }

    // MARK: following

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let loc = l.last else { return }
        Task { @MainActor in self.update(loc) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        let code = (error as? CLError)?.code
        Task { @MainActor in
            switch code {
            case .denied?: self.checkLocation()
            case .locationUnknown?: self.locationProblem = String(localized: "Looking for your location\u{2026}")
            default: self.locationProblem = String(localized: "Location failed: \(error.localizedDescription)")
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in
            self.authWaiters.forEach { $0.resume() }
            self.authWaiters = []
            self.checkLocation()
        }
    }

    /// The fixes a drive takes: within 100 m.
    static let goodFix = 100.0

    private func update(_ loc: CLLocation) {
        guard active, var f = follower, loc.horizontalAccuracy >= 0 else { return }
        guard loc.horizontalAccuracy < Self.goodFix else {
            if current == nil || Date.now.timeIntervalSince(loc.timestamp) < 5 {
                locationProblem = manager.accuracyAuthorization == .reducedAccuracy
                    ? Self.approximate
                    : String(localized: "Weak GPS signal (within \(Int(loc.horizontalAccuracy)) m). Waiting for a better fix\u{2026}")
            }
            return
        }
        locationProblem = nil
        var (s, r) = f.update(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                              courseDeg: loc.course >= 0 && loc.speed > 1 ? loc.course : -1)
        follower = f
        if Navigator.clock24 { s.flags.insert(.clock24) }
        if s.maneuver == .offRoute { reroute() }
        if f.arrived, arrivedAt == nil {
            arrivedAt = .now
            status = String(localized: "Arrived")
        }
        let changed = current.map { $0.maneuver != s.maneuver } ?? true
        current = s
        road = r
        // the watch wants about one a second; a new turn goes at once
        if changed || Date.now.timeIntervalSince(lastSent) >= 1 {
            owed.owe(state: true)
            kick()
        }
    }

    private func reroute() {
        guard !rerouting, let dest = destination, Date.now.timeIntervalSince(reroutedAt) > 10 else { return }
        rerouting = true
        reroutedAt = .now
        status = String(localized: "Off the route: finding a new one\u{2026}")
        Task {
            defer { rerouting = false }
            guard active, let r = await plan(to: dest) else { return }
            load(r)
            status = nil
            owed.owe(snapshot: true)
            kick()
        }
    }

    /// Every second: the watch's link for the screen; a state while standing still (the watch counts the phone gone
    /// after 6 s without one), the idle heartbeat without a drive, and the end of an arrived drive.
    private func tick() {
        refreshLink()
        if active {
            if Date.now.timeIntervalSince(lastSent) >= 1.5 { owed.owe(state: true) }
            if let t = arrivedAt, Date.now.timeIntervalSince(t) > 30 { stop() }
        } else if Date.now.timeIntervalSince(lastSent) >= 2.5 {
            owed.owe(state: true)
        }
        kick()
    }

    private func refreshLink() {
        let rpc = RPCListener.shared
        if !rpc.connected {
            appOpen = false
            watch = .notConnected
        } else if rpc.installed(Self.package) == false {
            appOpen = false
            watch = .notInstalled
        } else if !appOpen, watch == .receiving || watch == .notConnected || watch == .notInstalled || watch == .unknown {
            watch = rpc.installed(Self.package) == nil ? .unknown : .notOpen
        }
    }

    // MARK: the watch

    /// A message from Vela Nav (RPCListener hands over the `n1` ones of the app `package`): it is open.
    func receive(_ m: Data) {
        appOpen = true
        watch = .receiving
        switch VelaAsk.parse(m) {
        case .snapshot: owed.owe(snapshot: true)
        case .start(let isHome): start(home: isHome)
        case nil: break
        }
        kick()
    }

    private func kick() { wake.yield() }

    /// Sends what is owed, newest only, while Vela Nav is open.
    private func flush() async {
        while appOpen, let batch = owed.take() {
            let messages = build(batch)
            let result = await RPCListener.shared.sendToApp(Self.package, messages)
            switch result {
            case .sent:
                watch = .receiving
            case .noWatch, .notInstalled, .notOpen, .busy, .failed:
                // it asks for everything again when it hears from us after this (a gap in seq, or RESUME)
                appOpen = false
                watch = switch result {
                case .noWatch: .notConnected
                case .notInstalled: .notInstalled
                case .busy: .busy
                default: .notOpen
                }
            }
        }
    }

    /// The messages for a batch, numbered now: `seq` goes out in the order the watch gets them.
    private func build(_ batch: VelaOwed.Batch) -> [Data] {
        lastSent = .now
        let (h, w, st) = (home != nil, work != nil, startStatus)
        switch batch {
        case .snapshot:
            guard active, let f = follower else {
                return [encoder.places(home: h, work: w, status: st), encoder.state(Navigator.idle(snapshot: true))]
            }
            var s = current ?? DriveState(flags: [.active], maneuver: .none, distM: 0, remainingM: Int(f.route.length),
                                          remainingS: Int(f.route.seconds), x: 0, y: 0, courseDeg: 0, progress: 0)
            s.flags.insert(.snapshot)
            lastRoadSent = road
            return [encoder.places(home: h, work: w, status: st)]
                + encoder.route(id: routeId, points: f.line(), frameTag: frameTag)
                + [encoder.text(road), encoder.state(s)]
        case .update(let places, let state):
            var out = places ? [encoder.places(home: h, work: w, status: st)] : []
            if state {
                if active, let s = current {
                    if road != lastRoadSent {
                        lastRoadSent = road
                        out.append(encoder.text(road))
                    }
                    out.append(encoder.state(s))
                } else if active {
                    // planned, no good fix yet: the watch keeps hearing us
                    out.append(encoder.state(DriveState(flags: [.active], maneuver: .none, distM: 0,
                                                        remainingM: Int(follower?.route.length ?? 0), remainingS: 0,
                                                        x: 0, y: 0, courseDeg: 0, progress: 0)))
                } else {
                    out.append(encoder.state(Navigator.idle(snapshot: false)))
                }
            }
            return out
        }
    }

    private func setStart(_ v: StartStatus) {
        startStatus = v
        owed.owe(places: true)
        kick()
    }

    static func idle(snapshot: Bool) -> DriveState {
        DriveState(flags: snapshot ? [.snapshot] : [], maneuver: .none, distM: 0, remainingM: 0, remainingS: 0, x: 0,
                   y: 0, courseDeg: 0, progress: 0)
    }

    static var clock24: Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }

    // MARK: location

    private static let approximate = String(localized: "Precise Location is off for FMC Companion, so the phone only knows roughly where you are. Turn on Precise Location in Settings to get directions.")

    private var authWaiters: [CheckedContinuation<Void, Never>] = []

    /// Asks for location the first time Directions opens, and says what is in the way.
    func prepareLocation() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        checkLocation()
    }

    private func checkLocation() {
        switch manager.authorizationStatus {
        case .denied, .restricted:
            locationProblem = String(localized: "Location is off for FMC Companion. Turn it on in Settings to get directions.")
            settingsFix = true
        case .authorizedWhenInUse, .authorizedAlways:
            if manager.accuracyAuthorization == .reducedAccuracy {
                locationProblem = Self.approximate
                settingsFix = true
            } else {
                if settingsFix { locationProblem = nil }
                settingsFix = false
            }
        default:
            break
        }
    }

    private func locationAllowed() async -> Bool {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { c in
                authWaiters.append(c)
                manager.requestWhenInUseAuthorization()
            }
        }
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else {
            checkLocation()
            return false
        }
        // approximate location gives fixes kilometres wide: ask for precise for this drive
        if manager.accuracyAuthorization == .reducedAccuracy {
            _ = try? await manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Directions")
        }
        checkLocation()
        return manager.accuracyAuthorization == .fullAccuracy
    }

    private func beginUpdates() {
        manager.activityType = mode == .walk ? .fitness : .automotiveNavigation
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        if session == nil { session = CLBackgroundActivitySession() }
        manager.startUpdatingLocation()
    }

    private func endUpdates() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        session?.invalidate()
        session = nil
        locationProblem = nil
        checkLocation()
    }

    // MARK: storage

    private func save(_ key: String, _ p: SavedPlace?) {
        UserDefaults.standard.set(p.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    private func load(_ key: String) -> SavedPlace? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedPlace.self, from: $0) }
    }
}
