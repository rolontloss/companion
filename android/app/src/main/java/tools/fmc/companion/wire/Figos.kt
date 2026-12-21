package tools.fmc.companion.wire

// figOS on a Watch Pro 2 (github.com/fmctools/figOS, boards/wp2; cmf-watch-sdk docs/figos-apps.md): told apart by
// INFO on the shell slot, its apps installed as kind-3 packages through slot 0xFB, listed and removed with console
// lines over the stub's MSG/EVENT channel. The reference host is figOS boards/wp2/firmware/wasm.py.

/** INFO here answers a KIND_SHELL header ("figOS") on figOS; any other stub answers BAD_REQUEST. */
const val SHELL_SLOT = 0xFC
/** Where a figOS app package goes: the stub keeps it as /NAND:/wp2apps/W.pkg and figOS installs it from there. */
const val FIGOS_SLOT = 0xFB
const val KIND_SHELL = 2
const val KIND_WASM = 3
/** The largest .wasm image figOS takes. */
const val FIGOS_IMAGE_MAX = 128 * 1024
/** MSG's payload: 0xFF (the running app, figOS) and the line, 128 bytes in all. */
private const val LINE_MAX = 127

/** Whether the watch runs figOS: INFO 0xFC answers status 0 and a KIND_SHELL header. */
suspend fun isFigos(s: Requester): Boolean = parseShellReply(s.call(Cmd.INFO, bytes(SHELL_SLOT)))

fun parseShellReply(r: ByteArray): Boolean =
    r.isNotEmpty() && r.u8(0) == Status.OK.code && parseHeader(r.copyOfRange(1, r.size))?.kind == KIND_SHELL

/** One line of `app list`. [version]: the package header's u32, 0 for an app installed without one. */
data class FigosApp(val id: String, val name: String, val bytes: Long, val version: Long,
                    val running: Boolean = false, val damaged: Boolean = false)

private val listLine = Regex("""^@APP (\S+) "(.*)" (\d+) bytes(?: v(\d+))?((?:, [a-z]+)*)$""")
private val countLine = Regex("""^@APP (\d+) installed$""")

/** `@APP <id> "<name>" <bytes> bytes[ v<version>][, running][, damaged]`; null for any other line. */
fun parseAppLine(line: String): FigosApp? {
    val m = listLine.matchEntire(line) ?: return null
    val (id, name, size, version, flags) = m.destructured
    val f = flags.split(", ").filter { it.isNotEmpty() }
    return FigosApp(id, name, size.toLong(), version.toLongOrNull() ?: 0, "running" in f, "damaged" in f)
}

sealed class FigosError(message: String) : Exception(message) {
    /** `@ERR …`: busy, unknown or malformed. */
    data class Refused(val line: String) : FigosError(line.removePrefix("@ERR").trim().ifEmpty { "refused" })
    /** `@APP not installed: <why>` / `@APP not removed: <why>`. */
    data class Failed(val why: String) : FigosError(why)
}

/**
 * One console line to figOS and its answers, until [done] says the last one came. Only lines that start with `@`;
 * figOS runs one request at a time, so the caller waits for this before the next.
 */
suspend fun figosCommand(ch: Channel, line: String, timeoutMs: Long = 10_000, done: (String) -> Boolean): List<String> {
    val b = line.toByteArray()
    require(b.size <= LINE_MAX) { "console line over $LINE_MAX bytes" }
    ch.send(b)
    return figosAwait(ch, timeoutMs, done)
}

/** The answers until [done], `@ERR` thrown. [WireError.Timeout] after [timeoutMs] without the last one. */
suspend fun figosAwait(ch: Channel, timeoutMs: Long, done: (String) -> Boolean): List<String> {
    val deadline = System.currentTimeMillis() + timeoutMs
    val out = mutableListOf<String>()
    while (true) {
        val left = deadline - System.currentTimeMillis()
        if (left <= 0) throw WireError.Timeout("no answer from figOS")
        val text = String(ch.recv(left)).trimEnd('\n', '\r', '\u0000')
        if (!text.startsWith("@")) continue
        if (text.startsWith("@ERR")) throw FigosError.Refused(text)
        out += text
        if (done(text)) return out
    }
}

/** `app list`: the installed figOS apps, in figOS's order. */
suspend fun figosList(ch: Channel): List<FigosApp> =
    figosCommand(ch, "app list") { countLine.matches(it) }.mapNotNull(::parseAppLine)

/** `app remove <id>`: its data goes too. [FigosError.Failed] with figOS's reason. */
suspend fun figosRemove(ch: Channel, id: String) {
    val last = figosCommand(ch, "app remove $id") { it == "@APP removed $id" || it.startsWith("@APP not removed") }.last()
    if (last != "@APP removed $id") throw FigosError.Failed(last.removePrefix("@APP not removed:").trim())
}

/** After END for 0xFB: `@APP installed <id>`, else [FigosError.Failed]. figOS takes about a second. */
suspend fun figosInstalled(ch: Channel, id: String, timeoutMs: Long = 10_000) {
    val last = figosAwait(ch, timeoutMs) { it == "@APP installed $id" || it.startsWith("@APP not installed") }.last()
    if (last != "@APP installed $id") throw FigosError.Failed(last.removePrefix("@APP not installed:").trim())
}
