import AVFoundation
import Foundation

// The owner's own call ringtone on a Watch 3 Pro (1.0.1.77), from a video or a sound file on the phone. The watch app
// "ringtone" (fmctools/apps, apps/ringtone) carries the sound inside its package: it copies the watch's sounds to its
// writable storage with this one in place of the call ring in use, reads every copy back, then points the sound
// manager at the copy and tells the phone (`Report`). That pointer lives in RAM, so after a restart the phone writes
// it again over the watch's debug shell (`switchCommands`), but only for the package that told it so (`afterConnect`).

public enum Ringtone {
    /// The watch app's package name.
    public static let package = "ringtone"
    public static let sampleRate = 16_000
    /// Seconds the owner can pick.
    public static let lengths: ClosedRange<Double> = 1...10
    /// A longer file is read up to here.
    public static let longestFile = 600.0
    /// The room the watch app keeps for the sound, behind its mark (apps/ringtone/src/sound.rs).
    public static let capacity = 48 * 1024
    static let mark = Data("RINGTONE".utf8)
    static let soundHeader = 16

    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: The sound

    /// The file's sound as one channel at the watch's rate, from -1 to 1.
    public static func samples(of file: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: file)
        let unreadable = Failure(message: String(localized: "The sound in that file couldn't be read."))
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw Failure(message: String(localized: "That file couldn't be opened."))
        }
        guard !tracks.isEmpty else { throw Failure(message: String(localized: "That video has no sound. Choose another one.")) }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { throw unreadable }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: longestFile, preferredTimescale: 600))
        guard reader.startReading() else { throw unreadable }
        var samples: [Float] = []
        while let piece = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(piece) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            var values = [Float](repeating: 0, count: count)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: &values)
            samples += values
        }
        guard reader.status == .completed else { throw unreadable }
        guard samples.count >= Int(lengths.lowerBound) * sampleRate else {
            throw Failure(message: String(localized: "That sound is shorter than one second."))
        }
        guard samples.contains(where: { abs($0) > 0.001 }) else {
            throw Failure(message: String(localized: "That sound is silent. Choose another one."))
        }
        return samples
    }

    /// The loudest moment in each of `count` equal parts, 0 to 1, for the drawing.
    public static func peaks(_ samples: [Float], count: Int) -> [Float] {
        guard count > 0, !samples.isEmpty else { return [] }
        let loudest = max(samples.reduce(0) { max($0, abs($1)) }, 0.001)
        return (0..<count).map { part in
            let first = part * samples.count / count
            let last = min(samples.count, max((part + 1) * samples.count / count, first + 1))
            return samples[first..<last].reduce(0) { max($0, abs($1)) } / loudest
        }
    }

    /// The chosen part, as loud as it goes without breaking up (at most 10 times louder), with soft ends.
    public static func clip(_ samples: [Float], start: Double, length: Double) -> [Float] {
        let first = min(max(0, Int(start * Double(sampleRate))), samples.count)
        let last = min(samples.count, first + Int(length * Double(sampleRate)))
        var part = Array(samples[first..<last])
        let loudest = part.reduce(0) { max($0, abs($1)) }
        guard loudest > 0, part.count > 1 else { return part }
        let gain = min(0.9 / loudest, 10)
        let (rise, fall) = (sampleRate / 100, sampleRate / 20)
        for index in part.indices {
            let ends = min(1, Float(index) / Float(rise), Float(part.count - 1 - index) / Float(fall))
            part[index] *= gain * ends
        }
        return part
    }

    /// AAC-LC in ADTS frames, 16 kHz, one channel, about 24 kbit/s: the watch's own sounds before they are stored.
    public static func aac(_ samples: [Float]) throws -> Data {
        let failed = Failure(message: String(localized: "The sound couldn't be converted for the watch."))
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue),
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard !samples.isEmpty,
              let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let to = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: from, to: to),
              let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0] else { throw failed }
        converter.bitRate = 24_000
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        final class Given: @unchecked Sendable { var done = false }
        let given = Given()
        var out = Data()
        while true {
            let packets = AVAudioCompressedBuffer(format: to, packetCapacity: 16, maximumPacketSize: converter.maximumOutputPacketSize)
            var error: NSError?
            let status = converter.convert(to: packets, error: &error) { _, state in
                if given.done {
                    state.pointee = .endOfStream
                    return nil
                }
                given.done = true
                state.pointee = .haveData
                return input
            }
            guard error == nil, status != .error else { throw failed }
            for index in 0..<Int(packets.packetCount) {
                guard let packet = packets.packetDescriptions?[index] else { throw failed }
                out += frameHeader(Int(packet.mDataByteSize))
                out += Data(bytes: packets.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))
            }
            if status == .endOfStream || (status == .inputRanDry && packets.packetCount == 0) { break }
        }
        guard !out.isEmpty else { throw failed }
        return out
    }

    /// The seven bytes before each frame: as the watch's own sounds have them (no checksum), with this frame's length.
    static func frameHeader(_ size: Int) -> Data {
        let length = size + 7
        return Data([0xFF, 0xF1, 0x60, 0x40 | UInt8(length >> 11 & 3), UInt8(length >> 3 & 0xFF), UInt8(length & 7) << 5 | 0x1F, 0xFC])
    }

    /// How the watch stores a sound (".act"): its two-byte mark, then each pair of bytes swapped and changed.
    public static func stored(_ aac: Data) -> Data {
        var bytes = [UInt8](aac)
        if bytes.count % 2 == 1 { bytes.append(0) }
        var out = Data(storedMark)
        out.reserveCapacity(bytes.count + 2)
        for index in stride(from: 0, to: bytes.count, by: 2) {
            out.append(bytes[index + 1] ^ 0x14)
            out.append(bytes[index] ^ 0x08)
        }
        return out
    }

    /// The first two bytes of every sound in the watch's own folder.
    static let storedMark: [UInt8] = [0xB6, 0xF9]

    /// The AAC frames back from a stored sound (`stored` undone), for checks.
    public static func clear(_ stored: Data) -> Data {
        let bytes = [UInt8](stored.dropFirst(2))
        var out = Data()
        for index in stride(from: 0, to: bytes.count - 1, by: 2) {
            out.append(bytes[index + 1] ^ 0x08)
            out.append(bytes[index] ^ 0x14)
        }
        return out
    }

    // MARK: The watch app

    /// The watch app's package with `sound` (a stored sound) in its place, re-signed: the image CRC at 0x30 over the
    /// image and relocations (header 0x24 and 0x2C), then the header CRC at 0x34.
    public static func package(_ package: Data, with sound: Data) throws -> Data {
        let broken = Failure(message: String(localized: "The watch's Ringtone app couldn't be prepared."))
        guard sound.count <= capacity else {
            throw Failure(message: String(localized: "That sound is too long for the watch. Choose a shorter part."))
        }
        var p = [UInt8](package)
        let m = [UInt8](mark)
        guard !sound.isEmpty, p.count > headerSize + m.count else { throw broken }
        let hits = (headerSize...p.count - m.count).filter { i in p[i] == m[0] && Array(p[i..<i + m.count]) == m }
        guard hits.count == 1, hits[0] + soundHeader + capacity <= p.count else { throw broken }
        let at = hits[0]
        func word(_ o: Int) -> Int { (0..<4).reduce(0) { $0 | Int(p[o + $1]) << (8 * $1) } }
        func put(_ v: UInt32, at o: Int) { for k in 0..<4 { p[o + k] = UInt8(v >> (8 * k) & 0xFF) } }
        put(UInt32(sound.count), at: at + 8)
        put(crc32(sound), at: at + 12)
        p.replaceSubrange(at + soundHeader..<at + soundHeader + sound.count, with: sound)
        let image = word(0x24) + 4 * word(0x2C)
        guard p.count >= headerSize + image, at + soundHeader + capacity <= headerSize + image else { throw broken }
        put(crc32(Data(p[headerSize..<headerSize + image])), at: 0x30)
        put(crc32(Data(p[..<0x34])), at: 0x34)
        return Data(p)
    }

    /// The image CRC in a package's header (offset 0x30), which the loader lists for each slot: it tells this
    /// package, with this sound, from any other.
    public static func packageCRC(_ package: Data) -> UInt32? { parseHeader(package)?.crc }

    /// What the watch app says, every few seconds while it is open and after each change (apps/ringtone sound.rs).
    public struct Report: Equatable, Sendable {
        public enum State: UInt8, Sendable {
            /// Saved; the watch rings with its own ring.
            case off = 0
            /// Saved, every copy read back, and the watch rings with the owner's sound.
            case on = 1
            case notSaved = 2
            /// The watch's software isn't 1.0.1.77; the app touched nothing.
            case unsupported = 3
            /// The package has no sound (installed from the store page, not from here).
            case noSound = 4
            /// The copies are deleted and the watch rings with its own ring.
            case removed = 5
        }

        public enum Failure: UInt8, Sendable {
            case none = 0, readStock = 1, write = 2, check = 3
        }

        public var state: State
        public var failure: Failure
        /// The call ring the sound replaces, 1 to 5; 0 when there is none.
        public var ring: UInt8
        /// CRC-32 of the stored sound.
        public var crc: UInt32

        public init(state: State, failure: Failure = .none, ring: UInt8 = 1, crc: UInt32) {
            (self.state, self.failure, self.ring, self.crc) = (state, failure, ring, crc)
        }

        /// "r2", state, failure, ring, CRC (little endian); nil for anything else.
        public init?(_ message: Data) {
            let b = [UInt8](message)
            guard b.count == 9, b[0] == UInt8(ascii: "r"), b[1] == UInt8(ascii: "2"),
                  let state = State(rawValue: b[2]), let failure = Failure(rawValue: b[3]), b[4] <= 5 else { return nil }
            self.init(state: state, failure: failure, ring: b[4],
                      crc: UInt32(b[5]) | UInt32(b[6]) << 8 | UInt32(b[7]) << 16 | UInt32(b[8]) << 24)
        }

        /// Why it isn't on, for the phone's screen; nil when it is on or simply off.
        public var problem: String? {
            switch (state, failure) {
            case (.unsupported, _):
                String(localized: "Ringtone works only on watch software 1.0.1.77. The watch kept its own ring.")
            case (.notSaved, .readStock):
                String(localized: "The watch couldn't read its own sounds, so it kept its own ring. Restart the watch, then open Ringtone on it again.")
            case (.notSaved, .write):
                String(localized: "The watch's storage is full or busy, so it kept its own ring. Restart the watch, then open Ringtone on it again.")
            case (.notSaved, _):
                String(localized: "A copy on the watch read back wrong, so it kept its own ring. Open Ringtone on the watch again.")
            case (.noSound, _):
                String(localized: "The Ringtone app on the watch has no sound in it. Put one on the watch from here.")
            default: nil
            }
        }
    }

    /// The app message that switches the open watch app back to the watch's own ring; it answers with a `Report`.
    public static let switchOffMessage = Data("o0".utf8)

    /// What the watch app last confirmed: its copies are in place for this sound, on 1.0.1.77 (it checks the
    /// firmware before it writes), in this package on a watch with this stub.
    public struct Confirmation: Codable, Equatable, Sendable {
        public var crc: UInt32
        public var packageCRC: UInt32
        public var stub: UInt32
        public var ring: UInt8
        /// The owner wants it on: false after "Use the Watch's Own Ring".
        public var on: Bool

        public init(crc: UInt32, packageCRC: UInt32, stub: UInt32, ring: UInt8, on: Bool) {
            (self.crc, self.packageCRC, self.stub, self.ring, self.on) = (crc, packageCRC, stub, ring, on)
        }
    }

    public enum AfterConnect: Equatable, Sendable {
        case nothing
        /// The confirmed package is still there on the same stub: its copies are too (they are on the same storage).
        case switchOn
        /// The confirmed package is gone while it was on: the watch still points at the copies until a restart.
        case appRemoved
        /// Another Ringtone package or another stub: the confirmation no longer holds.
        case forget
    }

    /// What to do when the phone reaches the watch (after a restart the watch rings with its own ring).
    public static func afterConnect(_ state: LoaderState, confirmed: Confirmation?) -> AfterConnect {
        guard let confirmed else { return .nothing }
        guard state.stub.model == modelWp3, state.stub.version == confirmed.stub else { return .forget }
        guard let app = state.apps.values.first(where: { $0.name == package }) else {
            return confirmed.on ? .appRemoved : .forget
        }
        guard app.crc == confirmed.packageCRC else { return .forget }
        return confirmed.on ? .switchOn : .nothing
    }

    // MARK: Switching after a restart

    /// Watch 3 Pro 1.0.1.77: the sound manager, whose first word is the sounds folder record in use.
    static let soundManager: UInt32 = 0x3801_A578
    /// The firmware's own record, "/NAND:K/".
    static let stockRecord: UInt32 = 0x1021_53A8
    /// Where the watch app keeps its record: the end of the stub's 4 KiB RAM, 0x3871ECC0 + 0xF80.
    static let ownRecord: UInt32 = 0x3871_FC40

    /// The watch's debug shell lines that point it at the copied sounds (`own`) or back at its own. The same words,
    /// in the same order, as the watch app writes: the folder text and the record first, the manager's word last.
    /// The shell answers nothing to them. Only after `afterConnect` says so: on another firmware these addresses mean
    /// something else.
    public static func switchCommands(own: Bool) -> [String] {
        var words: [(UInt32, UInt32)] = []
        if own {
            let text = [UInt8]("/NAND:/tone_".utf8) + [0, 0, 0, 0]
            for k in 0..<4 {
                let o = 4 * k
                words.append((ownRecord + 16 + UInt32(o), UInt32(text[o]) | UInt32(text[o + 1]) << 8 | UInt32(text[o + 2]) << 16 | UInt32(text[o + 3]) << 24))
            }
            for (k, v) in [2, 0x1021_5290, 0x23, ownRecord + 16].enumerated() {
                words.append((ownRecord + 4 * UInt32(k), v))
            }
        }
        words.append((soundManager, own ? ownRecord : stockRecord))
        return words.map { String(format: "dbg mww 0x%08x 0x%08x", $0.0, $0.1) }
    }
}
