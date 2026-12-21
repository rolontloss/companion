package tools.fmc.companion.wire

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** figOS's console: each line sent gets the scripted answers queued in [answers]; other lines can be queued too. */
class FakeConsole(private val answers: Map<String, List<String>> = emptyMap()) : Channel {
    val sent = mutableListOf<String>()
    val queue = ArrayDeque<String>()

    override suspend fun send(data: ByteArray) {
        val line = String(data)
        sent += line
        queue.addAll(answers[line].orEmpty())
    }

    override suspend fun recv(timeoutMs: Long): ByteArray =
        queue.removeFirstOrNull()?.toByteArray() ?: throw WireError.Timeout("no message")
}

/** figOS's shell header on 0xFC: kind 2, "figOS". */
private val shellHeader = Vectors.header.also { h ->
    h[6] = KIND_SHELL.toByte()
    "figOS".toByteArray().copyInto(h.apply { fill(0.toByte(), 8, 32) }, 8)
}

/** A figOS app package: the vector package as kind 3, its image size at 0x24 set to [size]. */
private fun wasmPackage(size: Long? = null) = hex(Vectors.pkg.getString("hex")).also { p ->
    p[6] = KIND_WASM.toByte()
    size?.let { v -> for (k in 0..3) p[36 + k] = (v shr (8 * k)).toByte() }
}

class FigosTest {
    @Test fun tellsFigosByTheShellSlot() {
        assertTrue(parseShellReply(bytes(0) + shellHeader))
        assertFalse(parseShellReply(bytes(Status.BAD_REQUEST.code)), "any other stub")
        assertFalse(parseShellReply(bytes(0)), "status 0, no header")
        assertFalse(parseShellReply(bytes(0) + Vectors.header), "an app's header, not the shell's")
        assertFalse(parseShellReply(ByteArray(0)))
    }

    @Test fun readLoaderOnFigosSkipsTheSlots() = runBlocking {
        val w = FakeWatch().apply { stub = bytes(0, 14, 0, 0, 0, 4) }
        w.used[2] = Vectors.header
        assertFalse(readLoader(w)!!.figos)
        w.used[SHELL_SLOT] = shellHeader
        val s = readLoader(w)!!
        assertTrue(s.figos)
        assertEquals(emptyMap(), s.apps, "figOS apps aren't in slots")
        assertNull(s.figosApps, "the list comes from the console")
    }

    @Test fun figosAppGoesToSlotFB() = runBlocking {
        val f = FakeInstaller().apply { used[SHELL_SLOT] = shellHeader; stub = bytes(0, 14, 0, 0, 0, 4) }
        assertEquals(FIGOS_SLOT, install(f, wasmPackage()) {})
        val begin = f.calls.first { it.first == Cmd.BEGIN }.second
        assertEquals(FIGOS_SLOT, begin.u8(0))
        assertTrue(f.calls.none { it.first == Cmd.INFO && it.second.u8(0) < 16 }, "no app slot is read")
    }

    @Test fun figosTakesFigosAppsOnly() = runBlocking {
        val figos = FakeInstaller().apply { used[SHELL_SLOT] = shellHeader }
        assertFailsWith<InstallError.FigosOnly> { install(figos, hex(Vectors.pkg.getString("hex"))) {} }
        assertFailsWith<InstallError.NeedsFigos> { install(FakeInstaller(), wasmPackage()) {} }
        assertFailsWith<InstallError.TooBig> { install(figos, wasmPackage(FIGOS_IMAGE_MAX + 1L)) {} }
        assertTrue(figos.calls.none { it.first == Cmd.BEGIN }, "nothing sent")
    }

    @Test fun parsesListLines() {
        assertEquals(FigosApp("tally", "Tally", 2048, 1049601, running = true),
            parseAppLine("""@APP tally "Tally" 2048 bytes v1049601, running"""))
        assertEquals(FigosApp("crash", "Crash \"me\"", 512, 0, damaged = true),
            parseAppLine("""@APP crash "Crash "me"" 512 bytes, damaged"""), "no v: v0")
        assertEquals(FigosApp("a-b_1", "Two words", 7, 3, running = true, damaged = true),
            parseAppLine("""@APP a-b_1 "Two words" 7 bytes v3, running, damaged"""))
        assertNull(parseAppLine("@APP 2 installed"))
        assertNull(parseAppLine("@OK app list"))
    }

    @Test fun listsOverTheConsole() = runBlocking {
        val c = FakeConsole(mapOf("app list" to listOf("@OK app list", """@APP tally "Tally" 2048 bytes v3""",
            """@APP old "Old" 100 bytes""", "@APP 2 installed")))
        c.queue += "not a console line"
        assertEquals(listOf(FigosApp("tally", "Tally", 2048, 3), FigosApp("old", "Old", 100, 0)), figosList(c))
        assertEquals(listOf("app list"), c.sent)
        assertEquals(emptyList(), figosList(FakeConsole(mapOf("app list" to listOf("@OK app list", "@APP 0 installed")))))
    }

    @Test fun removesAndReportsWhy() = runBlocking {
        figosRemove(FakeConsole(mapOf("app remove tally" to listOf("@OK app remove tally", "@APP removed tally"))), "tally")
        val e = assertFailsWith<FigosError.Failed> {
            figosRemove(FakeConsole(mapOf("app remove x" to listOf("@OK app remove x", "@APP not removed: no such app"))), "x")
        }
        assertEquals("no such app", e.why)
        assertFailsWith<FigosError.Refused> { figosRemove(FakeConsole(mapOf("app remove x" to listOf("@ERR busy"))), "x") }
        Unit
    }

    @Test fun waitsForTheInstallOutcome() = runBlocking {
        figosInstalled(FakeConsole().apply { queue += listOf("@APP 1 installed", "@APP installed tally") }, "tally")
        val e = assertFailsWith<FigosError.Failed> {
            figosInstalled(FakeConsole().apply { queue += "@APP not installed: bad module" }, "tally")
        }
        assertEquals("bad module", e.why)
        assertFailsWith<WireError.Timeout> { figosInstalled(FakeConsole(), "tally") }
        Unit
    }

    @Test fun consoleLineFitsOneMessage() = runBlocking {
        assertFailsWith<IllegalArgumentException> { figosCommand(FakeConsole(), "x".repeat(128)) { true } }
        Unit
    }
}
