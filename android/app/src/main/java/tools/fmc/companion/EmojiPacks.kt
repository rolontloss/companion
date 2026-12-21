package tools.fmc.companion

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import tools.fmc.companion.wire.EMOJI_STUB
import tools.fmc.companion.wire.EmojiError
import tools.fmc.companion.wire.EmojiPack
import tools.fmc.companion.wire.InstallError
import tools.fmc.companion.wire.emojiRefusal
import tools.fmc.companion.wire.installEmoji
import tools.fmc.companion.wire.removeEmoji
import java.net.URLEncoder

// Emoji packs from the store (fmc.tools `emoji_packs`), as ios/App/Emoji.swift: a font for the stock notifications'
// emoji, over the install commands into slot 0xFD (wire/Emoji.kt, cmf-watch-sdk docs/emoji.md). Watch Pro 2, stub 15
// and up; it shows after the watch restarts. ~2.7 KB an emoji at 128 B a request: a 1.4 MB pack takes minutes, so it
// runs in the view model's scope, which leaving the page doesn't cancel.

object EmojiPacks {
    var packs by mutableStateOf<List<EmojiPack>>(emptyList())
        private set
    var loaded by mutableStateOf(false)
        private set
    /** What is going to the watch: a pack's slug, or [REMOVING]. */
    var busy by mutableStateOf<String?>(null)
        private set
    var progress by mutableStateOf(0.0)
        private set
    private var job: Job? = null
    /** [firmware]: the dialog offers the Firmware page. */
    class Failure(val title: String, val message: String, val firmware: Boolean = false)
    var error by mutableStateOf<Failure?>(null)
    /** Sent: the dialog that offers the restart says this. */
    var sent by mutableStateOf<String?>(null)
    const val REMOVING = "-"
    // ponytail: a 1.4 MB pack is ~11,000 requests; kRun's 4 min suits app packages, not this
    private const val TIMEOUT_MS = 30 * 60_000L

    fun pack(slug: String) = packs.firstOrNull { it.slug == slug }

    suspend fun load(force: Boolean = false) {
        if (loaded && !force) return
        val filter = URLEncoder.encode("published = true", "UTF-8")
        val body = runCatching { http("GET", "$FMC/api/collections/emoji_packs/records?filter=$filter&perPage=200&sort=name") }.getOrNull() ?: return
        packs = runCatching { EmojiPack.page(body) }.getOrNull() ?: return
        loaded = true
    }

    /** Why this watch can't take [pack], as known before connecting (null: unknown or fine). */
    fun refusal(pack: EmojiPack?, model: AppModel): EmojiError? =
        model.loader?.let { emojiRefusal(it.stub, pack?.stub ?: EMOJI_STUB) }
            ?: if (lastWatchDevice == "watch_pro_2") null else EmojiError.WrongModel

    fun text(e: EmojiError) = when (e) {
        EmojiError.WrongModel -> str(R.string.emoji_wrong_model)
        is EmojiError.StubTooOld -> str(R.string.emoji_stub_too_old, e.need, e.have)
    }

    private fun failure(title: String, e: EmojiError) = Failure(title, text(e), e != EmojiError.WrongModel)

    fun install(context: Context, model: AppModel, pack: EmojiPack) =
        run(context, model, pack.slug, str(R.string.couldnt_install_app, pack.name), pack.stub) { session ->
            installEmoji(session, download(pack.fileUrl(FMC)), pack.stub) { progress = it }
            Analytics.track("emoji_installed", mapOf("pack" to pack.slug))
            str(R.string.emoji_installed_restart, pack.name)
        }

    fun remove(context: Context, model: AppModel) =
        run(context, model, REMOVING, str(R.string.couldnt_restore_emoji), EMOJI_STUB) { session ->
            removeEmoji(session)
            Analytics.track("emoji_removed")
            str(R.string.emoji_removed_restart)
        }

    fun cancel() { job?.cancel() }

    fun restart(context: Context, model: AppModel) = model.viewModelScope.launch {
        try { kRun(context, model) { it.reboot() } }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = Failure(str(R.string.couldnt_restart_watch), e.message.toString()) }
    }

    private fun run(context: Context, model: AppModel, what: String, failed: String, need: Long,
                    body: suspend (tools.fmc.companion.wire.KSession) -> String) {
        if (busy != null) return
        busy = what
        progress = 0.0
        job = model.viewModelScope.launch {
            try {
                if (model.loader == null) model.check().join()
                val loader = model.loader
                if (loader == null) {
                    val stock = model.phase is Phase.Checked
                    error = Failure(failed, str(if (stock) R.string.emoji_needs_patched else R.string.connect_failed_install), stock)
                    return@launch
                }
                emojiRefusal(loader.stub, need)?.let { error = failure(failed, it); return@launch }
                var said = ""
                kRun(context, model, TIMEOUT_MS) { said = body(it) }
                sent = said
            } catch (e: CancellationException) {
                DevLog.log(context, "emoji: $what cancelled")
            } catch (e: EmojiError) {
                error = failure(failed, e)
            } catch (_: InstallError.Busy) {
                error = Failure(failed, str(R.string.loader_busy_stub6))
            } catch (e: Exception) {
                error = Failure(failed, e.message.toString())
            } finally {
                busy = null
                job = null
            }
        }
    }
}

/** The Store's Emoji shelf: one row a pack. */
fun LazyListScope.emojiShelf(open: (String) -> Unit) {
    item("emoji") {
        LaunchedEffect(Unit) { EmojiPacks.load() }
        val packs = EmojiPacks.packs
        if (packs.isNotEmpty()) Column(Modifier.padding(top = 20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.emoji), Modifier.padding(horizontal = 20.dp), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            packs.forEach { pack ->
                Surface({ open("emoji:${pack.slug}") }, Modifier.fillMaxWidth().padding(horizontal = 16.dp), shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surface) {
                    Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        EmojiTile(48.dp)
                        Column(Modifier.weight(1f)) {
                            Text(pack.name, fontWeight = FontWeight.SemiBold)
                            Text(pack.summary, style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                        Icon(Icons.Default.KeyboardArrowRight, null, tint = Fmc.secondary)
                    }
                }
            }
        }
    }
}

@Composable
private fun EmojiTile(side: Dp) = Box(Modifier.size(side).background(Color(0xFFFF9F0A), CircleShape), contentAlignment = Alignment.Center) {
    Text("☺", color = Color.White, fontSize = (side.value * 0.55f).sp)
}

/** A pack's page: what it is, the full licence, Install (with progress and Cancel) and Restore stock emoji. */
@Composable
fun EmojiPackScreen(model: AppModel, slug: String, firmware: () -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    LaunchedEffect(Unit) { EmojiPacks.load() }
    val pack = EmojiPacks.pack(slug)
    var restoring by remember { mutableStateOf(false) }
    EmojiPacks.error?.let { e ->
        AlertDialog({ EmojiPacks.error = null }, title = { Text(e.title) }, text = { Text(e.message) },
            confirmButton = { TextButton({ EmojiPacks.error = null }) { Text(stringResource(R.string.ok)) } },
            dismissButton = if (e.firmware) {
                { TextButton({ EmojiPacks.error = null; firmware() }) { Text(stringResource(R.string.open_firmware)) } }
            } else null)
    }
    EmojiPacks.sent?.let { said ->
        AlertDialog({ EmojiPacks.sent = null }, title = { Text(stringResource(R.string.restart_watch_q)) }, text = { Text(said) },
            confirmButton = { TextButton({ EmojiPacks.sent = null; EmojiPacks.restart(context, model) }) { Text(stringResource(R.string.restart_now)) } },
            dismissButton = { TextButton({ EmojiPacks.sent = null }) { Text(stringResource(R.string.later)) } })
    }
    if (restoring) AlertDialog({ restoring = false }, title = { Text(stringResource(R.string.restore_stock_emoji_q)) },
        text = { Text(stringResource(R.string.restore_stock_emoji_text)) },
        confirmButton = { TextButton({ restoring = false; EmojiPacks.remove(context, model) }) { Text(stringResource(R.string.restore), color = Fmc.danger) } },
        dismissButton = { TextButton({ restoring = false }) { Text(stringResource(R.string.cancel)) } })
    Column {
        Bar(pack?.name.orEmpty(), back)
        if (pack == null) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                if (EmojiPacks.loaded) Text(stringResource(R.string.no_such_emoji_pack), color = Fmc.secondary) else CircularProgressIndicator()
            }
            return@Column
        }
        val refusal = EmojiPacks.refusal(pack, model)
        val busy = EmojiPacks.busy
        LazyColumn {
            item {
                Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    EmojiTile(96.dp)
                    Column(Modifier.weight(1f).heightIn(min = 96.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(pack.name, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                        if (pack.summary.isNotEmpty()) Text(pack.summary, color = Fmc.secondary, style = MaterialTheme.typography.bodyMedium, maxLines = 3)
                        Spacer(Modifier.weight(1f))
                        if (busy == pack.slug) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            LinearProgressIndicator({ EmojiPacks.progress.toFloat() }, Modifier.weight(1f))
                            Text("${(EmojiPacks.progress * 100).toInt()}%", style = MaterialTheme.typography.bodySmall, color = Fmc.secondary)
                            TextButton({ EmojiPacks.cancel() }) { Text(stringResource(R.string.cancel)) }
                        } else Button({ EmojiPacks.install(context, model, pack) }, enabled = busy == null && refusal == null) {
                            Text(stringResource(R.string.install), fontWeight = FontWeight.Bold)
                        }
                    }
                }
                Column(Modifier.padding(horizontal = 32.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(refusal?.let { EmojiPacks.text(it) } ?: stringResource(R.string.emoji_footer),
                        style = MaterialTheme.typography.bodySmall, color = Fmc.secondary)
                    if (refusal is EmojiError.StubTooOld) TextButton(firmware, contentPadding = PaddingValues(0.dp)) { Text(stringResource(R.string.open_firmware)) }
                }
            }
            if (pack.description.isNotEmpty()) item {
                Section(stringResource(R.string.description)) { SelectionContainer { com.mikepenz.markdown.m3.Markdown(pack.description) } }
            }
            item {
                Section(stringResource(R.string.information)) {
                    val rows = buildList {
                        add(stringResource(R.string.emoji) to "${pack.glyphs}")
                        add(stringResource(R.string.size) to android.text.format.Formatter.formatShortFileSize(context, pack.size))
                        if (pack.version.isNotEmpty()) add(stringResource(R.string.version) to pack.version)
                        if (pack.author.isNotEmpty()) add(stringResource(R.string.author) to pack.author)
                        add(stringResource(R.string.requirements) to stringResource(R.string.emoji_requirements, maxOf(pack.stub, EMOJI_STUB)))
                    }
                    rows.forEachIndexed { i, (k, v) ->
                        if (i > 0) HorizontalDivider()
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { Text(k); Text(v, Modifier.weight(1f), color = Fmc.secondary, textAlign = androidx.compose.ui.text.style.TextAlign.End) }
                    }
                    if (pack.source.isNotEmpty()) {
                        HorizontalDivider()
                        Row(Modifier.fillMaxWidth().clickable { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(pack.source))) },
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(stringResource(R.string.source_code), Modifier.weight(1f))
                            Icon(painterResource(R.drawable.ic_open_in_new), null, tint = Fmc.secondary)
                        }
                    }
                }
            }
            if (pack.licence.isNotEmpty()) item {
                Section(stringResource(R.string.licence)) { SelectionContainer { Text(pack.licence, style = MaterialTheme.typography.bodySmall) } }
            }
            item {
                Section(footer = stringResource(R.string.restore_stock_emoji_footer)) {
                    if (busy == EmojiPacks.REMOVING) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text(stringResource(R.string.restoring_stock_emoji), color = Fmc.secondary)
                    } else Text(stringResource(R.string.restore_stock_emoji),
                        Modifier.fillMaxWidth().clickable(enabled = busy == null && refusal == null) { restoring = true },
                        color = if (busy == null && refusal == null) Fmc.danger else Fmc.secondary)
                }
            }
            item { Spacer(Modifier.height(24.dp)) }
        }
    }
}
