import CoreLocation
import Foundation
import MapKit
import UIKit
import WireKit

// Turn by turn for the Vela Nav watch app (fmctools/apps apps/vela-nav). Apple's MapKit plans the route (no key, no
// account), the phone follows it with GPS and sends the watch the next turn, the road, the distances and the line
// in Vela Nav's own protocol (WireKit VelaNav.swift). Location runs only while a drive is on; then the app keeps
// running locked (UIBackgroundModes location), which also keeps the watch link up.
//
// What crosses BLE is what Vela itself sends: the turn, road names, and positions in metres from the drive's start,
// never latitude and longitude, never the destination's name. Home and Work stay on the phone.

/// A place kept on the phone for the watch's Home and Work buttons.
struct SavedPlace: Codable, Equatable {
    var name: String
    var lat: Double
    var lon: Double

    var item: MKMapItem {
        let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let item: MKMapItem
        if #available(iOS 26, *) {
            item = MKMapItem(location: CLLocation(latitude: lat, longitude: lon), address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: c))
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

    var mode: Mode = .drive
    private(set) var active = false
    private(set) var destinationName = ""
    /// What it is doing or what went wrong, for the screen.
    var status: String?
    /// The last state sent and its road, for the screen.
    private(set) var current: DriveState?
    private(set) var road = ""
    private(set) var results: [MKMapItem] = []
    private(set) var searching = false

    var home: SavedPlace? { didSet { save("nav.home", home) } }
    var work: SavedPlace? { didSet { save("nav.work", work) } }

    private let manager = CLLocationManager()
    private var session: AnyObject?  // CLBackgroundActivitySession while a drive is on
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
    private var ticker: Task<Void, Never>?
    /// The start status the watch's Home/Work buttons see (0 idle, 1 starting, 2 could not plan it).
    private var startStatus: UInt8 = 0
    /// One sender: `seq` must reach the watch in order.
    private let outbox: AsyncStream<[Data]>.Continuation
    private let outboxStream: AsyncStream<[Data]>

    override init() {
        (outboxStream, outbox) = AsyncStream.makeStream(of: [Data].self)
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
        home = load("nav.home")
        work = load("nav.work")
        let stream = outboxStream
        Task.detached {
            for await batch in stream { await RPCListener.shared.sendToApp(Navigator.package, batch) }
        }
    }

    // MARK: places

    func search(_ text: String) async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        if let here = manager.location {
            req.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        searching = true
        defer { searching = false }
        do {
            results = try await MKLocalSearch(request: req).start().mapItems
            status = results.isEmpty ? "Nothing found" : nil
        } catch {
            results = []
            status = "Search failed: \(error.localizedDescription)"
        }
    }

    func place(_ item: MKMapItem) -> SavedPlace {
        let c: CLLocationCoordinate2D
        if #available(iOS 26, *) { c = item.location.coordinate } else { c = item.placemark.coordinate }
        return SavedPlace(name: item.name ?? "Place", lat: c.latitude, lon: c.longitude)
    }

    static func subtitle(_ item: MKMapItem) -> String {
        if #available(iOS 26, *) { return item.address?.shortAddress ?? item.address?.fullAddress ?? "" }
        return item.placemark.title ?? ""
    }

    // MARK: a drive

    /// Plans the route from here and starts following it.
    func start(to item: MKMapItem) async {
        status = "Finding a route\u{2026}"
        setStart(1)
        guard await locationAllowed() else {
            status = "Allow location for FMC Companion in Settings to get directions."
            setStart(2)
            return
        }
        destination = item
        destinationName = item.name ?? "Destination"
        // location first: MapKit plans from here, and a started update keeps the app running when locked
        beginUpdates()
        guard let route = await plan(to: item) else {
            setStart(2)
            if !active { endUpdates() }
            return
        }
        load(route)
        active = true
        arrivedAt = nil
        setStart(0)
        status = nil
        sendSnapshot()
        startTicker()
    }

    /// Starts a drive to Home or Work (the watch's buttons).
    func start(home isHome: Bool) {
        guard let p = isHome ? home : work else { setStart(2); return }
        Task { await start(to: p.item) }
    }

    func stop() {
        guard active || follower != nil else { return }
        active = false
        follower = nil
        destination = nil
        current = nil
        road = ""
        ticker?.cancel()
        ticker = nil
        endUpdates()
        // no drive: the watch drops the line
        emit { [$0.state(Navigator.idle(snapshot: false))] }
    }

    private func plan(to item: MKMapItem) async -> MKRoute? {
        let req = MKDirections.Request()
        req.source = MKMapItem.forCurrentLocation()
        req.destination = item
        req.transportType = mode == .walk ? .walking : .automobile
        do {
            guard let r = try await MKDirections(request: req).calculate().routes.first else {
                status = "No route there."
                return nil
            }
            return r
        } catch {
            status = "No route: \(error.localizedDescription)"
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

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in self.authWaiters.forEach { $0.resume() }; self.authWaiters = [] }
    }

    private func update(_ loc: CLLocation) {
        guard active, var f = follower, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 100 else { return }
        var (s, r) = f.update(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                              courseDeg: loc.course >= 0 && loc.speed > 1 ? loc.course : -1)
        follower = f
        if Navigator.clock24 { s.flags.insert(.clock24) }
        if s.maneuver == .offRoute { reroute() }
        if f.arrived, arrivedAt == nil {
            arrivedAt = .now
            status = "Arrived"
        }
        let changed = current.map { $0.maneuver != s.maneuver } ?? true
        current = s
        road = r
        // the watch wants about one a second; a new turn goes at once
        if changed || Date.now.timeIntervalSince(lastSent) >= 1 { sendState() }
    }

    private func reroute() {
        guard !rerouting, let dest = destination, Date.now.timeIntervalSince(reroutedAt) > 10 else { return }
        rerouting = true
        reroutedAt = .now
        status = "Off the route: finding a new one\u{2026}"
        Task {
            defer { rerouting = false }
            guard active, let r = await plan(to: dest) else { return }
            load(r)
            status = nil
            sendSnapshot()
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.active else { return }
                // standing still sends no fixes: the watch counts us gone after 6 s without a state
                if Date.now.timeIntervalSince(self.lastSent) >= 1.5 { self.sendState() }
                if let t = self.arrivedAt, Date.now.timeIntervalSince(t) > 30 { self.stop() }
            }
        }
    }

    // MARK: the watch

    /// A message from Vela Nav (RPCListener hands over the `n1` ones of the app `package`).
    func receive(_ m: Data) {
        switch VelaAsk.parse(m) {
        case .snapshot: sendSnapshot()
        case .start(let isHome): start(home: isHome)
        case nil: break
        }
    }

    private func sendState() {
        guard let s = current else { return }
        let r = road
        let roadChanged = r != lastRoadSent
        lastRoadSent = r
        lastSent = .now
        emit { e in (roadChanged ? [e.text(r)] : []) + [e.state(s)] }
    }

    /// Everything, as the watch asks for it: the shortcuts, the line, the road, and the state that ends it.
    private func sendSnapshot() {
        let places = (home != nil, work != nil, startStatus)
        guard active, let f = follower else {
            emit { e in [e.places(home: places.0, work: places.1, status: places.2), e.state(Navigator.idle(snapshot: true))] }
            return
        }
        let line = f.line()
        let (id, tag) = (routeId, frameTag)
        var s = current ?? DriveState(flags: [.active], maneuver: .none, distM: 0, remainingM: Int(f.route.length),
                                      remainingS: Int(f.route.seconds), x: 0, y: 0, courseDeg: 0, progress: 0)
        s.flags.insert(.snapshot)
        let r = road
        lastRoadSent = r
        lastSent = .now
        emit { e in
            [e.places(home: places.0, work: places.1, status: places.2)] + e.route(id: id, points: line, frameTag: tag)
                + [e.text(r), e.state(s)]
        }
    }

    private func setStart(_ v: UInt8) {
        startStatus = v
        let (h, w) = (home != nil, work != nil)
        emit { [$0.places(home: h, work: w, status: v)] }
    }

    /// Encodes on the main actor (one `seq` order) and queues for the one sender.
    private func emit(_ build: (inout VelaEncoder) -> [Data]) {
        outbox.yield(build(&encoder))
    }

    static func idle(snapshot: Bool) -> DriveState {
        DriveState(flags: snapshot ? [.snapshot] : [], maneuver: .none, distM: 0, remainingM: 0, remainingS: 0, x: 0,
                   y: 0, courseDeg: 0, progress: 0)
    }

    static var clock24: Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }

    // MARK: location

    private var authWaiters: [CheckedContinuation<Void, Never>] = []

    private func locationAllowed() async -> Bool {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { c in
                authWaiters.append(c)
                manager.requestWhenInUseAuthorization()
            }
        }
        return [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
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
        (session as? CLBackgroundActivitySession)?.invalidate()
        session = nil
    }

    // MARK: storage

    private func save(_ key: String, _ p: SavedPlace?) {
        UserDefaults.standard.set(p.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    private func load(_ key: String) -> SavedPlace? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedPlace.self, from: $0) }
    }
}
