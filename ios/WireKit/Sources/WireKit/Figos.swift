import Foundation

// figOS on a Watch Pro 2 (github.com/fmctools/figOS, boards/wp2): its apps are WebAssembly modules in WP2A packages of
// kind 3, installed through the stub's slot 0xFB; figOS lists and removes them through its console, one line per host
// message (MSG), answered by "@" lines as EVENTs (figOS boards/wp2/firmware/wasm.py is the reference host).

/// INFO for this slot: a kind-2 header ("figOS") when figOS runs; status 1 from any other stub.
public let figosSlot: UInt8 = 0xFC
/// BEGIN/DATA/END for this slot: a kind-3 package, kept as /NAND:/wp2apps/W.pkg till figOS installs it.
public let figosInstallSlot = 0xFB
public let kindShell = 2, kindWasm = 3
/// The console line and its 0xFF prefix in one MSG.
let figosLineMax = 127

/// Whether the watch runs figOS: INFO 0xFC answers a header of kind 2. A stub that doesn't know the slot answers
/// BAD_REQUEST (or nothing).
public func isFigos(_ s: Requester) async throws -> Bool {
    let r: Data
    do {
        r = try await s.call(Cmd.info, Data([figosSlot]), timeout: .seconds(4))
    } catch WireError.timeout {
        return false
    }
    return r.first == Status.ok.rawValue && parseHeader(Data(r.dropFirst()))?.kind == kindShell
}

/// A figOS app as `app list` says it.
public struct FigosApp: Equatable, Sendable {
    public var id: String
    public var name: String
    public var bytes: Int
    /// The u32 of its package header; 0 for an app installed without one (a list line with no ` v<version>`).
    public var version: UInt32
    public var running = false
    public var damaged = false

    public init(id: String, name: String, bytes: Int, version: UInt32, running: Bool = false, damaged: Bool = false) {
        (self.id, self.name, self.bytes, self.version, self.running, self.damaged) = (id, name, bytes, version, running, damaged)
    }
}

public enum FigosError: Error, Equatable {
    /// `@ERR …`: figOS refused the command (busy, unknown, malformed).
    case refused(String)
    /// `@APP not installed: <why>`
    case notInstalled(String)
    /// `@APP not removed: <why>`
    case notRemoved(String)
    /// The line doesn't fit one message.
    case lineTooLong
}

/// `@APP <id> "<name>" <bytes> bytes[ v<version>][, running][, damaged]`; nil for any other line.
public func parseFigosApp(_ line: String) -> FigosApp? {
    guard let m = line.wholeMatch(of: /@APP ([a-z0-9_-]+) "(.*)" (\d+) bytes(?: v(\d+))?((?:, [a-z]+)*)/),
          let bytes = Int(m.3) else { return nil }
    let version = m.4.map { UInt32($0) ?? 0 } ?? 0
    let flags = m.5.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    return FigosApp(id: String(m.1), name: String(m.2), bytes: bytes, version: version,
                    running: flags.contains("running"), damaged: flags.contains("damaged"))
}

/// One console line to figOS (MSG to the running app, 0xFF: figOS itself).
func figosSend(_ ch: Channel, _ line: String) async throws {
    let d = Data(line.utf8)
    guard !d.isEmpty, d.count <= figosLineMax else { throw FigosError.lineTooLong }
    try await ch.send(d)
}

/// figOS's "@" lines until one `done` accepts, which is returned; `@ERR` throws. Other lines (not "@", or answers
/// this command doesn't end on) go to `seen`.
func figosAnswer(_ ch: Channel, timeout: Duration, seen: (String) -> Void = { _ in },
                 _ done: (String) -> Bool) async throws -> String {
    let deadline = ContinuousClock.now + timeout
    while true {
        let left = deadline - ContinuousClock.now
        guard left > .zero else { throw WireError.timeout("no answer from figOS") }
        let line = String(decoding: try await ch.recv(timeout: left), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if done(line) { return line }
        if line.hasPrefix("@ERR") { throw FigosError.refused(String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)) }
        seen(line)
    }
}

/// The apps installed on figOS (`app list`).
public func figosList(_ ch: Channel, timeout: Duration = .seconds(15)) async throws -> [FigosApp] {
    try await figosSend(ch, "app list")
    var apps: [FigosApp] = []
    // "@OK app list", one "@APP …" per app, then "@APP <N> installed"
    _ = try await figosAnswer(ch, timeout: timeout, seen: { if let a = parseFigosApp($0) { apps.append(a) } }) {
        $0.wholeMatch(of: /@APP \d+ installed/) != nil
    }
    return apps
}

/// Removes an app and its data from figOS (`app remove <id>`).
public func figosRemove(_ ch: Channel, id: String, timeout: Duration = .seconds(15)) async throws {
    try await figosSend(ch, "app remove \(id)")
    let line = try await figosAnswer(ch, timeout: timeout) { $0.hasPrefix("@APP removed") || $0.hasPrefix("@APP not removed") }
    if line.hasPrefix("@APP not removed") { throw FigosError.notRemoved(why(line)) }
}

/// After END for 0xFB: figOS's word on the package, the app's id. Up to `timeout` (figOS installs within about a
/// second while it runs).
public func figosInstallOutcome(_ ch: Channel, timeout: Duration = .seconds(12)) async throws -> String {
    let line = try await figosAnswer(ch, timeout: timeout) {
        $0.hasPrefix("@APP installed ") || $0.hasPrefix("@APP not installed")
    }
    if line.hasPrefix("@APP not installed") { throw FigosError.notInstalled(why(line)) }
    return String(line.dropFirst("@APP installed ".count))
}

/// A kind-3 package into 0xFB, then figOS's outcome; returns the app's id. The session must already listen (the
/// stub sends EVENTs to a host that PINGs: `KSession.listen`).
public func figosInstall(_ s: some Requester & Channel, package: Data, progress: @Sendable (Double) -> Void,
                         timeout: Duration = .seconds(12)) async throws -> String {
    _ = try await install(s, package: package, progress: progress)
    return try await figosInstallOutcome(s, timeout: timeout)
}

private func why(_ line: String) -> String {
    line.firstIndex(of: ":").map { String(line[line.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
}

extension KSession {
    /// For figOS's answers: a PING now registers this host, and one every 250 ms while recv waits keeps it heard
    /// (the stub sends EVENTs only to a host that sent a frame in the last few seconds).
    public func listen() async throws {
        poll = .milliseconds(250)
        _ = try await ping()
    }
}
