package tools.fmc.companion.wire

import java.io.ByteArrayOutputStream

// audio.transcribe (docs/miniapp-rpc.md, 0x42): IMA ADPCM blocks from the watch's microphone → PCM16 WAV → Groq's
// transcription API. The codec, WAV, multipart body and transcript records are pure; AudioStreams is the per-package
// stream state the dispatcher keeps. Vectors: rpc-vectors.json (`audio`).

/** Smallest and largest ADPCM block a chunk carries: header 3 bytes + at least one code byte, at most 120 bytes. */
const val AUDIO_BLOCK_MIN = 4
const val AUDIO_BLOCK_MAX = 120
/** 1 s at 8 kHz; the shortest stream `finish` takes. */
const val AUDIO_SAMPLES_MIN = 8_000
/** 60 s at 8 kHz; a stream may not pass it. */
const val AUDIO_SAMPLES_MAX = 480_000
/** Transcript records per answer: 24 × 121 bytes = 2904 bytes of UTF-8. */
const val TRANSCRIPT_MAX_RECORDS = 24
/** The multipart boundary of the Groq request; fixed so the body has a vector. */
const val GROQ_BOUNDARY = "----FMCCompanionAudio7MA4YWxkTrZu0gW"

private val STEPS = intArrayOf(
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
    107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
    876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871,
    5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623,
    27086, 29794, 32767,
)
private val INDEX = intArrayOf(-1, -1, -1, -1, 2, 4, 6, 8)

/** Decodes one IMA ADPCM block (`predictor:i16` LE, `index:u8` 0–88, then 4-bit codes, low nibble first) into its
 *  samples; null for a block with no code byte or an index over 88 (cmf-watch-sdk `adpcm.rs`). */
fun decodeAdpcm(block: ByteArray): ShortArray? {
    if (block.size < AUDIO_BLOCK_MIN || block.u8(2) > 88) return null
    var predictor = ((block[0].toInt() and 0xFF) or (block[1].toInt() shl 8)).toShort().toInt()
    var index = block.u8(2)
    val out = ShortArray((block.size - 3) * 2)
    var o = 0
    fun decode(code: Int): Short {
        val step = STEPS[index]
        var diff = step shr 3
        if (code and 4 != 0) diff += step
        if (code and 2 != 0) diff += step shr 1
        if (code and 1 != 0) diff += step shr 2
        predictor += if (code and 8 != 0) -diff else diff
        predictor = predictor.coerceIn(-32768, 32767)
        index = (index + INDEX[code and 7]).coerceIn(0, 88)
        return predictor.toShort()
    }
    for (i in 3 until block.size) {
        val b = block.u8(i)
        out[o++] = decode(b and 0x0F)
        out[o++] = decode(b shr 4)
    }
    return out
}

/** Mono PCM16 WAV: 44-byte RIFF header and the samples little-endian. */
fun wavPcm16(samples: ShortArray, rate: Int = 8000): ByteArray {
    val bytes = samples.size * 2
    val d = ByteArrayOutputStream(44 + bytes)
    fun le16(v: Int) { d.write(v and 0xFF); d.write((v shr 8) and 0xFF) }
    fun le32(v: Int) { le16(v and 0xFFFF); le16((v ushr 16) and 0xFFFF) }
    d.write("RIFF".toByteArray()); le32(36 + bytes)
    d.write("WAVE".toByteArray()); d.write("fmt ".toByteArray())
    le32(16); le16(1); le16(1); le32(rate); le32(rate * 2); le16(2); le16(16)
    d.write("data".toByteArray()); le32(bytes)
    for (s in samples) { d.write(s.toInt() and 0xFF); d.write((s.toInt() shr 8) and 0xFF) }
    return d.toByteArray()
}

/** The multipart body of Groq's `/openai/v1/audio/transcriptions`: the WAV as `file`, the fixed model and format. */
fun groqMultipart(wav: ByteArray, boundary: String = GROQ_BOUNDARY): ByteArray {
    val d = ByteArrayOutputStream()
    fun part(name: String, value: ByteArray, extra: String = "", type: String? = null) {
        d.write("--$boundary\r\n".toByteArray())
        d.write("Content-Disposition: form-data; name=\"$name\"$extra\r\n".toByteArray())
        if (type != null) d.write("Content-Type: $type\r\n".toByteArray())
        d.write("\r\n".toByteArray())
        d.write(value)
        d.write("\r\n".toByteArray())
    }
    part("file", wav, "; filename=\"audio.wav\"", "audio/wav")
    part("model", "whisper-large-v3-turbo".toByteArray())
    part("response_format", "text".toByteArray())
    part("temperature", "0".toByteArray())
    d.write("--$boundary--\r\n".toByteArray())
    return d.toByteArray()
}

/** The transcript's records: UTF-8 in at most 121-byte pieces, cut on code points, at most [maxRecords]; empty text
 *  gives no records. */
fun transcriptRecords(text: String, maxRecords: Int = TRANSCRIPT_MAX_RECORDS): List<ByteArray> {
    val out = mutableListOf<ByteArray>()
    val current = ByteArrayOutputStream()
    var i = 0
    while (i < text.length) {
        val cp = text.codePointAt(i)
        i += Character.charCount(cp)
        val u = String(Character.toChars(cp)).toByteArray()
        if (current.size() + u.size > RECORD_MAX) {
            out += current.toByteArray()
            current.reset()
            if (out.size == maxRecords) return out
        }
        current.write(u)
    }
    if (current.size() > 0) out += current.toByteArray()
    return out
}

/** Open audio.transcribe streams and the last finished transcript, one per package. */
class AudioStreams {
    private class Open(val id: Int, val blocks: MutableList<ByteArray>, var samples: Int)
    private val open = mutableMapOf<String, Open>()
    private val done = mutableMapOf<String, Pair<Int, List<ByteArray>>>()

    @Synchronized fun isOpen(pkg: String, id: Int) = open[pkg]?.id == id

    /** A new stream; drops an open one and the package's cached transcript. */
    @Synchronized fun start(pkg: String, id: Int) {
        done.remove(pkg)
        open[pkg] = Open(id, mutableListOf(), 0)
    }

    /** Takes a chunk of the open stream; a chunk whose [id] is not its own is ignored. A bad block (under 4 or over
     *  120 bytes, header index over 88) is `BAD_REQUEST`, and one that would pass 60 s is `TOO_LARGE`; both drop the
     *  open stream. [seq] is not required to be consecutive: each block carries its own state. */
    @Synchronized fun chunk(pkg: String, id: Int, seq: Int, block: ByteArray) {
        val o = open[pkg]
        if (o == null || o.id != id) return
        if (block.size < AUDIO_BLOCK_MIN || block.size > AUDIO_BLOCK_MAX || block.u8(2) > 88) {
            open.remove(pkg)
            throw RpcError(RpcStatus.BAD_REQUEST)
        }
        val samples = (block.size - 3) * 2
        if (o.samples + samples > AUDIO_SAMPLES_MAX) {
            open.remove(pkg)
            throw RpcError(RpcStatus.TOO_LARGE)
        }
        o.blocks += block
        o.samples += samples
    }

    @Synchronized fun cached(pkg: String, id: Int): List<ByteArray>? = done[pkg]?.takeIf { it.first == id }?.second

    @Synchronized fun pending(pkg: String, id: Int): Pair<List<ByteArray>, Int>? =
        open[pkg]?.takeIf { it.id == id }?.let { it.blocks to it.samples }

    /** The upload succeeded: drops the open stream and caches its transcript for a repeated finish. */
    @Synchronized fun finish(pkg: String, id: Int, records: List<ByteArray>) {
        open.remove(pkg)
        done[pkg] = id to records
    }

    @Synchronized fun drop(pkg: String, id: Int) {
        if (open[pkg]?.id == id) open.remove(pkg)
    }

    @Synchronized fun cancel(pkg: String) {
        open.remove(pkg)
        done.remove(pkg)
    }
}
