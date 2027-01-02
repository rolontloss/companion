import AVFoundation
import Foundation
import Testing
@testable import WireKit

/// A package as the apps build lays one out: a 64-byte header, then an image with the Ringtone app's empty place.
private func fakePackage(relocations: Int = 3) -> Data {
    var image = Data((0..<100).map { UInt8($0) })
    image += Data("RINGTONE".utf8) + Data(count: 8 + Ringtone.capacity) + Data([1, 2, 3, 4])
    var header = Data("WP2A".utf8) + Data(count: 60)
    func put(_ v: Int, at o: Int) { for k in 0..<4 { header[o + k] = UInt8(v >> (8 * k) & 0xFF) } }
    put(image.count, at: 0x24)
    put(relocations, at: 0x2C)
    // the relocation table, then a trailer the image CRC leaves out (widget icons, say)
    return header + image + Data(repeating: 0x55, count: 4 * relocations) + Data("WP2Wtrailer".utf8)
}

private func le32(_ d: Data, _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(d[d.startIndex + o + $1]) << (8 * $1) } }

@Test func ringtoneGoesIntoThePackage() throws {
    let base = fakePackage()
    let sound = Ringtone.stored(Data([0xFF, 0xF1, 0x60, 0x40, 0x01, 0x7F, 0xFC, 0x21]))
    let out = try Ringtone.package(base, with: sound)
    #expect(out.count == base.count)
    let at = out.range(of: Data("RINGTONE".utf8))!.lowerBound
    #expect(le32(out, at + 8) == UInt32(sound.count))
    #expect(le32(out, at + 12) == crc32(sound))
    #expect(out[(at + 16)..<(at + 16 + sound.count)] == sound)
    let image = Int(le32(out, 0x24)) + 4 * Int(le32(out, 0x2C))
    #expect(le32(out, 0x30) == crc32(out[64..<(64 + image)]))
    #expect(le32(out, 0x34) == crc32(out[..<0x34]))
    // what the loader lists for the slot: another sound, another package CRC
    #expect(Ringtone.packageCRC(out) == le32(out, 0x30))
    #expect(Ringtone.packageCRC(try Ringtone.package(base, with: Ringtone.stored(Data([0xFF, 0xF1, 0x60, 0x40, 2])))) != Ringtone.packageCRC(out))
    // only the sound's place and the two CRCs change
    let changed = (0..<out.count).filter { out[$0] != base[$0] }
    #expect(changed.allSatisfy { (0x30..<0x38).contains($0) || ((at + 8)..<(at + 16 + sound.count)).contains($0) })
    #expect(out.suffix(11) == Data("WP2Wtrailer".utf8))
}

@Test func ringtonePackageRefusals() {
    #expect(throws: Ringtone.Failure.self) { try Ringtone.package(fakePackage(), with: Data(count: Ringtone.capacity + 1)) }
    #expect(throws: Ringtone.Failure.self) { try Ringtone.package(fakePackage(), with: Data()) }
    // a package without the place, or with two
    #expect(throws: Ringtone.Failure.self) { try Ringtone.package(Data(count: 200), with: Data([1, 2])) }
    let twice = fakePackage() + Data("RINGTONE".utf8)
    #expect(throws: Ringtone.Failure.self) { try Ringtone.package(twice, with: Data([1, 2])) }
}

@Test func storedSoundRoundTrips() {
    let aac = Data([0xFF, 0xF1, 0x60, 0x40, 0x01, 0x7F, 0xFC, 0x21, 0x42])
    let stored = Ringtone.stored(aac)
    #expect(stored.prefix(2) == Data([0xB6, 0xF9]))
    #expect(stored.count == 2 + 10)
    // the first pair: FF F1 is kept as F1^14, FF^08
    #expect(stored[2] == 0xF1 ^ 0x14 && stored[3] == 0xFF ^ 0x08)
    #expect(Ringtone.clear(stored) == aac + Data([0]))
}

/// The bytes apps/ringtone sound.rs `report` makes (its host test report_for_the_phone).
@Test func reportFromTheWatchApp() {
    let on = Ringtone.Report(Data("r2".utf8) + Data([1, 0, 3, 0x26, 0x39, 0xF4, 0xCB]))
    #expect(on == Ringtone.Report(state: .on, ring: 3, crc: 0xCBF4_3926))
    #expect(on?.problem == nil)
    #expect(Ringtone.Report(Data("r2".utf8) + Data([2, 3, 1, 0, 0, 0, 0]))?.failure == .check)
    #expect(Ringtone.Report(Data("r2".utf8) + Data([3, 0, 0, 0, 0, 0, 0]))?.problem?.contains("1.0.1.77") == true)
    #expect(Ringtone.Report(Data("r2".utf8) + Data([5, 0, 0, 0, 0, 0, 0]))?.state == .removed)
    // every reason not to save has its own words
    let reasons = Set([Ringtone.Report.Failure.readStock, .write, .check].compactMap {
        Ringtone.Report(state: .notSaved, failure: $0, crc: 0).problem
    })
    #expect(reasons.count == 3)
    // the old report, other apps' words, a short one, an unknown state or a ring past 5
    #expect(Ringtone.Report(Data("r1".utf8) + Data([1, 0x26, 0x39, 0xF4, 0xCB])) == nil)
    #expect(Ringtone.Report(Data("n1".utf8) + Data([1, 0, 1, 0, 0, 0, 0])) == nil)
    #expect(Ringtone.Report(Data("r2".utf8) + Data([1, 0, 1, 0, 0, 0])) == nil)
    #expect(Ringtone.Report(Data("r2".utf8) + Data([9, 0, 1, 0, 0, 0, 0])) == nil)
    #expect(Ringtone.Report(Data("r2".utf8) + Data([1, 0, 6, 0, 0, 0, 0])) == nil)
}

/// After a restart the phone switches only for the package that confirmed its copies, on the same stub.
@Test func switchAfterConnectOnlyForTheConfirmedPackage() {
    let confirmed = Ringtone.Confirmation(crc: 7, packageCRC: 0xAB, stub: 24, ring: 1, on: true)
    func state(model: UInt8 = modelWp3, stub: UInt32 = 24, app: PackageHeader? = PackageHeader(kind: 0, name: "ringtone", version: 1, crc: 0xAB)) -> LoaderState {
        LoaderState(stub: Stub(version: stub, abiMinor: 3, model: model), loader: nil, apps: app.map { [3: $0] } ?? [:])
    }
    #expect(Ringtone.afterConnect(state(), confirmed: confirmed) == .switchOn)
    #expect(Ringtone.afterConnect(state(), confirmed: nil) == .nothing)
    // switched off by the owner: nothing to do
    var off = confirmed
    off.on = false
    #expect(Ringtone.afterConnect(state(), confirmed: off) == .nothing)
    // the app deleted while on, or while off
    #expect(Ringtone.afterConnect(state(app: nil), confirmed: confirmed) == .appRemoved)
    #expect(Ringtone.afterConnect(state(app: nil), confirmed: off) == .forget)
    // another Ringtone package (sent again and not opened yet), another stub, another watch
    #expect(Ringtone.afterConnect(state(app: PackageHeader(kind: 0, name: "ringtone", version: 1, crc: 0xAC)), confirmed: confirmed) == .forget)
    #expect(Ringtone.afterConnect(state(stub: 25), confirmed: confirmed) == .forget)
    #expect(Ringtone.afterConnect(state(model: modelWp2), confirmed: confirmed) == .forget)
}

/// The lines the cmf-watch-sdk emulator run switched the sounds with (ringtone emulator proof).
@Test func switchCommandsAsProven() {
    #expect(Ringtone.switchCommands(own: true) == [
        "dbg mww 0x3871fc50 0x4e414e2f", "dbg mww 0x3871fc54 0x742f3a44", "dbg mww 0x3871fc58 0x5f656e6f",
        "dbg mww 0x3871fc5c 0x00000000",
        "dbg mww 0x3871fc40 0x00000002", "dbg mww 0x3871fc44 0x10215290", "dbg mww 0x3871fc48 0x00000023",
        "dbg mww 0x3871fc4c 0x3871fc50",
        "dbg mww 0x3801a578 0x3871fc40",
    ])
    #expect(Ringtone.switchCommands(own: false) == ["dbg mww 0x3801a578 0x102153a8"])
}

@Test func clipIsLoudWithSoftEnds() {
    let samples = (0..<(3 * Ringtone.sampleRate)).map { Float(sin(Double($0) * 0.2)) * 0.1 }
    let part = Ringtone.clip(samples, start: 1, length: 1.5)
    #expect(part.count == 3 * Ringtone.sampleRate / 2)
    #expect(abs(part.map(abs).max()! - 0.9) < 0.01)
    #expect(part.first == 0 && part.last == 0)
    // past the end: what there is
    #expect(Ringtone.clip(samples, start: 2.5, length: 5).count == Ringtone.sampleRate / 2)
    #expect(Ringtone.peaks(samples, count: 8).count == 8)
}

private func writeWav(_ samples: [Float], rate: Double = 44_100) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    for c in 0..<2 { for i in samples.indices { buffer.floatChannelData![c][i] = samples[i] } }
    try file.write(from: buffer)
    return url
}

/// A made-up tone through the whole phone side: read, cut, AAC frames the watch takes, and back.
@Test func toneConvertsForTheWatch() async throws {
    let tone = (0..<(3 * 44_100)).map { Float(sin(2 * Double.pi * 440 * Double($0) / 44_100)) * 0.3 }
    let wav = try writeWav(tone)
    defer { try? FileManager.default.removeItem(at: wav) }
    let samples = try await Ringtone.samples(of: wav)
    #expect(abs(Double(samples.count) / 16_000 - 3) < 0.05)
    let aac = try Ringtone.aac(Ringtone.clip(samples, start: 0.5, length: 2))
    // ADTS frames back to back, each with the watch's header and its own length, to the last byte
    var at = 0, frames = 0
    let b = [UInt8](aac)
    while at < b.count {
        #expect(Array(b[at..<at + 4]) == [0xFF, 0xF1, 0x60, 0x40])
        at += Int(b[at + 3] & 3) << 11 | Int(b[at + 4]) << 3 | Int(b[at + 5]) >> 5
        frames += 1
    }
    #expect(at == b.count)
    #expect(frames >= 2 * 16_000 / 1024)
    let stored = Ringtone.stored(aac)
    #expect(stored.count < Ringtone.capacity)
    // Apple's own decoder reads it back as about 2 s of sound
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".aac")
    try aac.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let back = try await Ringtone.samples(of: file)
    #expect(abs(Double(back.count) / 16_000 - 2) < 0.2)
}

@Test func silenceAndNonSoundAreRefused() async throws {
    let silent = try writeWav([Float](repeating: 0, count: 2 * 44_100))
    defer { try? FileManager.default.removeItem(at: silent) }
    await #expect(throws: Ringtone.Failure(message: "That sound is silent. Choose another one.")) { try await Ringtone.samples(of: silent) }
    let short = try writeWav([Float](repeating: 0.2, count: 22_050))
    defer { try? FileManager.default.removeItem(at: short) }
    await #expect(throws: Ringtone.Failure(message: "That sound is shorter than one second.")) { try await Ringtone.samples(of: short) }
    let text = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".txt")
    try Data("not a sound".utf8).write(to: text)
    defer { try? FileManager.default.removeItem(at: text) }
    await #expect(throws: Ringtone.Failure.self) { try await Ringtone.samples(of: text) }
}
