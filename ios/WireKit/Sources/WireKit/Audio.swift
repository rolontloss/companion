import Foundation

// audio.transcribe (docs/miniapp-rpc.md, 0x42): IMA ADPCM blocks from the watch's microphone → PCM16 WAV → Groq's
// transcription API. The codec, WAV, multipart body and transcript records are pure; AudioStreams is the per-package
// stream state the dispatcher keeps. Vectors: rpc-vectors.json (`audio`).

/// Smallest and largest ADPCM block a chunk carries: header 3 bytes + at least one code byte, at most 120 bytes.
public let audioBlockMin = 4
public let audioBlockMax = 120
/// 1 s at 8 kHz; the shortest stream `finish` takes.
public let audioSamplesMin = 8_000
/// 60 s at 8 kHz; a stream may not pass it.
public let audioSamplesMax = 480_000
/// Transcript records per answer: 24 × 121 bytes = 2904 bytes of UTF-8.
public let transcriptMaxRecords = 24
/// The multipart boundary of the Groq request; fixed so the body has a vector.
public let groqBoundary = "----FMCCompanionAudio7MA4YWxkTrZu0gW"

private let adpcmSteps: [Int] = [
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
    107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
    876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871,
    5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623,
    27086, 29794, 32767,
]
private let adpcmIndex: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8]

/// Decodes one IMA ADPCM block (`predictor:i16` LE, `index:u8` 0–88, then 4-bit codes, low nibble first) into its
/// samples; nil for a block with no code byte or an index over 88 (cmf-watch-sdk `adpcm.rs`).
public func decodeADPCM(_ block: Data) -> [Int16]? {
    let b = [UInt8](block)
    guard b.count >= audioBlockMin, b[2] <= 88 else { return nil }
    var predictor = Int(Int16(bitPattern: UInt16(b[0]) | UInt16(b[1]) << 8))
    var index = Int(b[2])
    var out: [Int16] = []
    out.reserveCapacity((b.count - 3) * 2)
    func decode(_ code: UInt8) -> Int16 {
        let c = Int(code)
        let step = adpcmSteps[index]
        var diff = step >> 3
        if c & 4 != 0 { diff += step }
        if c & 2 != 0 { diff += step >> 1 }
        if c & 1 != 0 { diff += step >> 2 }
        predictor += c & 8 != 0 ? -diff : diff
        predictor = min(max(predictor, -32768), 32767)
        index = min(max(index + adpcmIndex[c & 7], 0), 88)
        return Int16(predictor)
    }
    for byte in b[3...] {
        out.append(decode(byte & 0x0F))
        out.append(decode(byte >> 4))
    }
    return out
}

private extension Data {
    mutating func appendLE16(_ v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8(v >> 8))
    }

    mutating func appendLE32(_ v: UInt32) {
        appendLE16(UInt16(v & 0xFFFF))
        appendLE16(UInt16(v >> 16))
    }
}

/// Mono PCM16 WAV: 44-byte RIFF header and the samples little-endian.
public func wavPCM16(_ samples: [Int16], rate: Int = 8000) -> Data {
    let bytes = samples.count * 2
    var d = Data(capacity: 44 + bytes)
    d.append(Data("RIFF".utf8))
    d.appendLE32(UInt32(36 + bytes))
    d.append(Data("WAVE".utf8))
    d.append(Data("fmt ".utf8))
    d.appendLE32(16)
    d.appendLE16(1) // PCM
    d.appendLE16(1) // mono
    d.appendLE32(UInt32(rate))
    d.appendLE32(UInt32(rate * 2)) // byte rate
    d.appendLE16(2) // block align
    d.appendLE16(16) // bits per sample
    d.append(Data("data".utf8))
    d.appendLE32(UInt32(bytes))
    for s in samples { d.appendLE16(UInt16(bitPattern: s)) }
    return d
}

/// The multipart body of Groq's `/openai/v1/audio/transcriptions`: the WAV as `file`, the fixed model and format.
public func groqMultipart(wav: Data, boundary: String = groqBoundary) -> Data {
    var d = Data()
    func part(_ name: String, _ value: Data, extra: String = "", type: String? = nil) {
        d.append(Data("--\(boundary)\r\n".utf8))
        d.append(Data("Content-Disposition: form-data; name=\"\(name)\"\(extra)\r\n".utf8))
        if let type { d.append(Data("Content-Type: \(type)\r\n".utf8)) }
        d.append(Data("\r\n".utf8))
        d.append(value)
        d.append(Data("\r\n".utf8))
    }
    part("file", wav, extra: "; filename=\"audio.wav\"", type: "audio/wav")
    part("model", Data("whisper-large-v3-turbo".utf8))
    part("response_format", Data("text".utf8))
    part("temperature", Data("0".utf8))
    d.append(Data("--\(boundary)--\r\n".utf8))
    return d
}

/// The transcript's records: UTF-8 in at most 121-byte pieces, cut on code points, at most `maxRecords`; empty text
/// gives no records.
public func transcriptRecords(_ text: String, maxRecords: Int = transcriptMaxRecords) -> [Data] {
    var out: [Data] = []
    var current = Data()
    for c in text.unicodeScalars {
        let u = Data(String(c).utf8)
        if current.count + u.count > 121 {
            out.append(current)
            current = Data()
            if out.count == maxRecords { return out }
        }
        current.append(u)
    }
    if !current.isEmpty { out.append(current) }
    return out
}

/// Open audio.transcribe streams and the last finished transcript, one per package.
@MainActor public final class AudioStreams {
    private struct Open { let id: UInt8; var blocks: [Data]; var samples: Int }
    private var open: [String: Open] = [:]
    private var done: [String: (id: UInt8, records: [Data])] = [:]
    public init() {}

    public func isOpen(_ package: String, id: UInt8) -> Bool { open[package]?.id == id }

    /// A new stream; drops an open one and the package's cached transcript.
    public func start(_ package: String, id: UInt8) {
        done[package] = nil
        open[package] = Open(id: id, blocks: [], samples: 0)
    }

    /// Takes a chunk of the open stream; a chunk whose `id` is not its own is ignored. A bad block (under 4 or over
    /// 120 bytes, header index over 88) is `BAD_REQUEST`, and one that would pass 60 s is `TOO_LARGE`; both drop the
    /// open stream. `seq` is not required to be consecutive: each block carries its own state.
    public func chunk(_ package: String, id: UInt8, seq: UInt16, block: Data) throws {
        guard var o = open[package], o.id == id else { return }
        let b = [UInt8](block)
        guard b.count >= audioBlockMin, b.count <= audioBlockMax, b[2] <= 88 else {
            open[package] = nil
            throw RPCStatus.badRequest
        }
        let samples = (b.count - 3) * 2
        guard o.samples + samples <= audioSamplesMax else {
            open[package] = nil
            throw RPCStatus.tooLarge
        }
        o.blocks.append(block)
        o.samples += samples
        open[package] = o
    }

    public func cached(_ package: String, id: UInt8) -> [Data]? {
        done[package].flatMap { $0.id == id ? $0.records : nil }
    }

    public func pending(_ package: String, id: UInt8) -> (blocks: [Data], samples: Int)? {
        guard let o = open[package], o.id == id else { return nil }
        return (o.blocks, o.samples)
    }

    /// The upload succeeded: drops the open stream and caches its transcript for a repeated finish.
    public func finish(_ package: String, id: UInt8, records: [Data]) {
        open[package] = nil
        done[package] = (id, records)
    }

    public func drop(_ package: String, id: UInt8) {
        if open[package]?.id == id { open[package] = nil }
    }

    public func cancel(_ package: String) {
        open[package] = nil
        done[package] = nil
    }
}
