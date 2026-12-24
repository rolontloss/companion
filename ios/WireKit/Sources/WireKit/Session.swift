import Foundation

// A session keyed with K (docs/abi-1.4.md) over a GATT link: no bind, no popup, next to Nothing X on the shared
// iOS connection. Mirrors link.Session.open_channel + channel.send/recv/ping of the Python host.

public enum Uuid {
    public static let shellWrite = "77D4FF01-2FE2-2334-0D35-9CCD078F529C"
    public static let shellNotify = "77D4FF02-2FE2-2334-0D35-9CCD078F529C"
    public static let cmdWrite = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let cmdNotify = "0000FFF1-0000-1000-8000-00805F9B34FB"
}

/// GATT as the session needs it. BLE in the app; a fake stub in the tests.
public protocol Link: AnyObject, Sendable {
    /// Writes a characteristic (the BLE side picks write-with-response for frames over MTU-3).
    func write(_ uuid: String, _ data: Data) async throws
    /// Called for every notification: (characteristic uuid, value).
    func onNotify(_ handler: @escaping @Sendable (String, Data) -> Void)
}

enum Cmd {
    static let info: UInt16 = 0x90A0, begin: UInt16 = 0x90A1, data: UInt16 = 0x90A2, end: UInt16 = 0x90A3
    static let delete: UInt16 = 0x90A4, msg: UInt16 = 0x90A5, ping: UInt16 = 0x90A7, event: UInt16 = 0xB0A6
    static let push: UInt16 = 0x90A8
    /// DATA on a Watch 3 Pro stub: its stock firmware handles 0x90A2 itself (Do Not Disturb sync).
    static let dataWp3: UInt16 = 0x90A9
    /// The notification apps the stub has seen, one per request (stub 39, NotificationIcons.swift).
    static let seen: UInt16 = 0x90AA
    /// The app pages a Watch 3 Pro stub keeps apart from the card list (stub 42, Pages.swift).
    static let pages: UInt16 = 0x90AB
}

public enum Status: UInt8 {
    case ok = 0, badRequest, io, sequence, crc, busy, invalid, noApp, full, paused
}

public actor KSession: Channel {
    let link: Link
    public let key: Data
    /// PING while recv waits (foreground); off when the stub sends app messages unsolicited.
    public var poll: Duration?
    private let frames = Inbox<(UInt16, Data)>()
    private let events = Inbox<Data>()
    private var parser = FrameParser()

    init(link: Link, key: Data, poll: Duration?) {
        (self.link, self.key, self.poll) = (link, key, poll)
    }

    /// Reads the pairing secret (or takes the cached one), subscribes and registers with one PING, so the stub
    /// sends this host the app's messages. `register: false` skips the PING: a stock watch never answers it, and
    /// `readLoader` tells stock firmware apart faster with INFO.
    public static func open(link: Link, secretHex: String? = nil, poll: Duration? = nil,
                            register: Bool = true) async throws
        -> (session: KSession, secretHex: String) {
        let shell = Inbox<Data>()
        let box = SessionBox()
        // one consumer keeps the notifications in order: a frame may span several
        let (stream, sink) = AsyncStream<(String, Data)>.makeStream()
        link.onNotify { uuid, value in sink.yield((uuid.uppercased(), value)) }
        Task {
            for await (uuid, value) in stream {
                if uuid == Uuid.shellNotify { await shell.put(value) }
                if uuid == Uuid.cmdNotify { await box.session?.feed(value) }
            }
        }
        var secret = secretHex
        var tries = 0
        while secret == nil {
            tries += 1
            try await link.write(Uuid.shellWrite, Data("AT GETSECRET\r\n".utf8))
            var reply = ""
            while !["OK", "ERROR", "FAIL"].contains(where: reply.contains) {
                guard let d = await shell.next(timeout: .seconds(6)) else { break }
                reply += String(decoding: d, as: UTF8.self)
            }
            let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("GETSECRET:"), t.hasSuffix(",OK") {
                secret = String(t.dropFirst("GETSECRET:".count).dropLast(",OK".count))
            } else if tries == 3 {
                throw WireError.timeout("no pairing secret from the watch shell")
            }
        }
        guard let secret, let key = channelKey(secretHex: secret) else { throw WireError.refused(0xFF) }
        let s = KSession(link: link, key: key, poll: poll)
        await box.set(s)
        if register { _ = try await s.ping() }
        return (s, secret)
    }

    func feed(_ value: Data) async {
        for f in parser.feed(value) where f.c1 == system {
            // another host's frames (Nothing X, the stock session) do not open with K: dropped where they are read
            if f.c2 == Cmd.event { await events.put(f.body) } else { await frames.put((f.c2, f.body)) }
        }
    }

    public func setPoll(_ p: Duration?) { poll = p }

    /// One system request; the reply that opens with K.
    func request(_ c2: UInt16, _ payload: Data, timeout: Duration = .seconds(6)) async throws -> Data {
        await frames.drain()
        try await link.write(Uuid.cmdWrite, frame(c2: c2, payload: payload, key: key))
        let deadline = ContinuousClock.now + timeout
        while true {
            let left = deadline - ContinuousClock.now
            guard left > .zero, let (got, body) = await frames.next(timeout: left) else {
                throw WireError.timeout(String(format: "no reply to %04X", c2))
            }
            if got == c2 | 0xA000, let plain = WireKit.open(key, body) { return plain }
        }
    }

    /// (running slot, flags): bit 0 ABI 1.1 app, bit 1 paused.
    public func ping() async throws -> (slot: UInt8, flags: UInt8) {
        let r = try await request(Cmd.ping, Data([0]))
        guard r.count == 3, r[r.startIndex] == Status.ok.rawValue else { throw WireError.refused(r.first ?? 0xFF) }
        return (r[r.startIndex + 1], r[r.startIndex + 2])
    }

    /// One message to the running app; FULL and PAUSED are retried for 10 s.
    public func send(_ data: Data) async throws { try await send(data, slot: 0xFF) }

    /// The same, to the app in `slot` only: NO_APP when another app runs.
    public func send(_ data: Data, slot: UInt8) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        var delay = Duration.milliseconds(20)
        while true {
            let r = try await request(Cmd.msg, Data([slot]) + data)
            switch Status(rawValue: r.first ?? 0xFF) {
            case .ok?: return
            case .noApp?: throw WireError.noApp
            case .full?, .paused?:
                guard ContinuousClock.now + delay < deadline else { throw WireError.refused(r[r.startIndex]) }
                try await Task.sleep(for: delay)
                delay = min(delay * 2, .milliseconds(500))
            default: throw WireError.refused(r.first ?? 0xFF)
            }
        }
    }

    public func recv(timeout: Duration) async throws -> Data {
        try await recvFrom(timeout: timeout).data
    }

    /// The next app message and the slot of the app that sent it (EVENT plain = seq ‖ slot ‖ data). Android:
    /// `recvFrom(timeoutMs): Pair<Int, ByteArray>`.
    public func recvFrom(timeout: Duration) async throws -> (slot: UInt8, data: Data) {
        let deadline = ContinuousClock.now + timeout
        while true {
            let left = deadline - ContinuousClock.now
            guard left > .zero else { throw WireError.timeout("no message") }
            if let body = await events.next(timeout: poll.map { min($0, left) } ?? left) {
                if let plain = WireKit.open(key, body), plain.count >= 3 {
                    return (plain[plain.startIndex + 1], Data(plain.dropFirst(2)))
                }
                continue
            }
            if poll != nil { _ = try? await ping() }
        }
    }

    /// Raw request for install (INFO, BEGIN, DATA, END, DELETE).
    public func call(_ c2: UInt16, _ payload: Data, timeout: Duration) async throws -> Data {
        try await request(c2, payload, timeout: timeout)
    }
}

actor SessionBox {
    var session: KSession?
    func set(_ s: KSession) { session = s }
}
