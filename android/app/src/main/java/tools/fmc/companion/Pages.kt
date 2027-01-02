package tools.fmc.companion

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import tools.fmc.companion.wire.AppFeatures
import tools.fmc.companion.wire.CardFormat
import tools.fmc.companion.wire.CardList
import tools.fmc.companion.wire.KSession
import tools.fmc.companion.wire.MAX_PAGES
import tools.fmc.companion.wire.MODEL_WP3
import tools.fmc.companion.wire.PAGES_STUB
import tools.fmc.companion.wire.PAGE_LIST_STUB
import tools.fmc.companion.wire.StockSession
import tools.fmc.companion.wire.UploadError
import tools.fmc.companion.wire.WireError
import tools.fmc.companion.wire.cards
import tools.fmc.companion.wire.setCards
import tools.fmc.companion.wire.declared
import tools.fmc.companion.wire.pages
import tools.fmc.companion.wire.readLoader
import tools.fmc.companion.wire.setStubPages
import tools.fmc.companion.wire.stubPages
import tools.fmc.companion.wire.withPages

// Watch apps as pages next to the face (wire/Pages.kt): which apps have one, and their order from the face. A Watch 3
// Pro with stub 69 or later runs several. From stub 70 the stub keeps them (PAGES, one per app slot), read and written
// over K like the apps themselves. On stub 69 they are cards in the widget list, shared with the watch's own 8, so this
// reads and writes that list over the stock session, as Widgets does (Nothing X closed). Edits stay on the phone until
// Save. Port of ios/App/Watch/Pages.swift.

/** An app on the watch that can have a page. */
data class PageApp(val slot: Int, val name: String) {
    val title get() = StoreApps.listing(name)?.name ?: name
}

object PagesModel {
    /** Stub 69: the card list as the watch last told it; null = not read yet, or a stub 70. */
    var onWatch by mutableStateOf<CardList?>(null)
        private set
    /** Stub 70: the pages the stub keeps, nearest the face first; null = not read yet, or a stub 69. */
    var listOnWatch by mutableStateOf<List<Int>?>(null)
        private set
    /** slot → app, for every app on the watch. */
    var apps by mutableStateOf<Map<Int, PageApp>>(emptyMap())
        private set
    /** The apps that declare a page, in slot order. */
    var pageApps by mutableStateOf<List<PageApp>>(emptyList())
        private set
    /** The pages, nearest the face first. */
    var order by mutableStateOf<List<Int>>(emptyList())
        private set
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set

    private val format = CardFormat.PRO3

    val loaded get() = onWatch != null || listOnWatch != null
    private val onWatchOrder get() = listOnWatch ?: onWatch?.let(format::pages) ?: emptyList()
    val changed get() = loaded && order != onWatchOrder
    /** Stub 69: the cards that aren't pages, widget screens and stock screens, share the 8 with the pages. */
    private val others get() = onWatch?.let { it.cards.size - format.pages(it).size } ?: 0
    val hasRoom get() = if (listOnWatch != null) order.size < MAX_PAGES else others + order.size < format.shown
    /** Apps that could get a page and have none. */
    val unused get() = pageApps.filter { it.slot !in order }

    fun app(slot: Int) = apps[slot] ?: PageApp(slot, str(R.string.pages_app_slot, slot + 1))

    fun add(slot: Int) { if (hasRoom && slot !in order) order = order + slot }
    fun remove(i: Int) { order = order.filterIndexed { j, _ -> j != i } }
    fun move(i: Int, by: Int) {
        val j = i + by
        if (j !in order.indices) return
        order = order.toMutableList().also { it[i] = order[j]; it[j] = order[i] }
    }
    fun undo() { order = onWatchOrder }

    private fun show(list: CardList) {
        onWatch = list
        listOnWatch = null
        order = format.pages(list)
    }

    private fun show(pages: List<Int>) {
        listOnWatch = pages
        onWatch = null
        order = pages
    }

    suspend fun read(context: Context, store: SecureStore, bind: Boolean) =
        run(context, store, bind, list = { stubPages(it) }) { show(it.cards(format)) }

    suspend fun save(context: Context, store: SecureStore) {
        val expected = listOnWatch
        if (expected != null) {
            val wanted = order
            var stale = false
            run(context, store, true, list = { session ->
                // the list on the watch first: a page added there since would be lost
                val now = stubPages(session)
                if (now != expected) now.also { stale = true } else setStubPages(session, wanted)
            }) {}
            when {
                stale -> error = str(R.string.pages_changed_on_watch)
                listOnWatch != null && listOnWatch != wanted && error == null -> error = str(R.string.widgets_not_kept)
            }
            return
        }
        saveCards(context, store)
    }

    private suspend fun saveCards(context: Context, store: SecureStore) = run(context, store, true, list = null) { session ->
        // the list is one record: a page or widget added on the watch since would go with this write
        val now = session.cards(format)
        val sent = format.withPages(now, order)?.takeIf { it.cards.size <= format.shown }
        when {
            now != onWatch -> {
                show(now)
                error = str(R.string.pages_changed_on_watch)
            }
            sent == null -> error = str(R.string.pages_full_save, format.shown)
            else -> {
                val kept = session.setCards(sent, format)
                show(kept)
                if (kept != sent) error = str(R.string.widgets_not_kept)
            }
        }
    }

    /** Reads the apps over K, then on stub 70 shows what [list] returns on the same K session; on an older stub [body]
     * gets a stock session (a bind when needed and [bind] allows it). */
    private suspend fun run(context: Context, store: SecureStore, bind: Boolean, list: (suspend (KSession) -> List<Int>)?,
                            body: suspend (StockSession) -> Unit) {
        if (busy) return
        busy = true
        error = null
        try {
            withWatchLink(context) { link ->
                val pages = readApps(link, store, list)
                if (pages != null) show(pages) else stockSession(link, store, bind) { session, _ -> body(session) }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // without a usable key reading needs a bind (a popup on the watch), which only the user's button starts
            if (bind || e !is UploadError.AuthFailed && e !is WireError.Timeout) {
                DevLog.log(context, "pages: $e")
                error = str(R.string.pages_failed, e.message.toString())
            }
        } finally {
            busy = false
        }
    }

    /** The apps on the watch and which of them declare a page, over K; on stub 70 also [list]'s result, on the same
     * session (null: an older stub, whose pages are in the card list, or no [list]). */
    private suspend fun readApps(link: BleLink, store: SecureStore, list: (suspend (KSession) -> List<Int>)?): List<Int>? {
        val (found, pages) = kLock.withLock {
            val account = "k-${link.watchId}"
            val (session, secret) = KSession.open(link, store[account], register = false)
            store[account] = secret
            val state = readLoader(session) ?: return@withLock emptyList<Triple<Int, String, Boolean>>() to null
            val found = state.apps.toSortedMap().map { (slot, header) ->
                Triple(slot, header.name, (declared(session, slot) ?: 0) and AppFeatures.PAGE != 0)
            }
            val stubList = state.stub.model == MODEL_WP3 && state.stub.version >= PAGE_LIST_STUB
            found to if (stubList && list != null) list(session) else null
        }
        apps = found.associate { it.first to PageApp(it.first, it.second) }
        pageApps = found.filter { it.third }.map { PageApp(it.first, it.second) }
        return pages
    }
}

/** Why the Pages row is off, null when it is on: several pages need stub 69 on a Watch 3 Pro. */
fun pagesUnavailable(model: AppModel): Int? = when {
    lastWatchDevice != "watch_3_pro" -> R.string.only_watch_3_pro
    model.loader == null -> R.string.needs_patched_firmware
    model.loader!!.stub.version < PAGES_STUB -> R.string.needs_newer_patched_firmware
    else -> null
}

/** The pages in the order a swipe from the face shows them: move them up and down, delete one, add one from the apps
 *  that have a page. */
@Composable
fun PagesScreen(app: AppModel, back: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    val model = PagesModel
    LaunchedEffect(Unit) { StoreApps.load() }
    LaunchedEffect(Unit) { if (!model.loaded) model.read(context, app.store, bind = false) }
    Column(Modifier.fillMaxSize()) {
        Bar(stringResource(R.string.pages), back) {
            if (model.changed) TextButton({ model.undo() }, enabled = !model.busy) { Text(stringResource(R.string.undo)) }
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            if (!model.loaded) Section(footer = stringResource(R.string.widgets_read_footer)) {
                if (model.busy) Text(stringResource(R.string.reading_watch), color = Fmc.secondary)
                else PrimaryButton(stringResource(R.string.pages_read)) { scope.launch { model.read(context, app.store, bind = true) } }
            } else {
                Section(stringResource(R.string.pages_from_face),
                    footer = if (model.hasRoom || model.listOnWatch != null) null else stringResource(R.string.pages_full_footer)) {
                    if (model.order.isEmpty()) Text(stringResource(R.string.pages_none), color = Fmc.secondary)
                    model.order.forEachIndexed { i, slot ->
                        if (i > 0) HorizontalDivider()
                        val page = model.app(slot)
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            AppIcon(page.name, 32.dp)
                            Text(page.title, Modifier.weight(1f))
                            IconButton({ model.move(i, -1) }, enabled = i > 0 && !model.busy) {
                                Icon(Icons.Default.KeyboardArrowUp, stringResource(R.string.move_up, page.title))
                            }
                            IconButton({ model.move(i, 1) }, enabled = i < model.order.size - 1 && !model.busy) {
                                Icon(Icons.Default.KeyboardArrowDown, stringResource(R.string.move_down, page.title))
                            }
                            IconButton({ model.remove(i) }, enabled = !model.busy) {
                                Icon(Icons.Default.Delete, stringResource(R.string.delete), tint = Fmc.danger)
                            }
                        }
                    }
                }
                if (model.unused.isNotEmpty()) Section(stringResource(R.string.pages_apps)) {
                    model.unused.forEachIndexed { i, page ->
                        if (i > 0) HorizontalDivider()
                        val enabled = model.hasRoom && !model.busy
                        Row(Modifier.fillMaxWidth().clickable(enabled) { model.add(page.slot) }.padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(Icons.Default.Add, null, tint = if (enabled) MaterialTheme.colorScheme.primary else Fmc.secondary)
                            AppIcon(page.name, 32.dp)
                            Text(page.title, Modifier.weight(1f), color = if (enabled) MaterialTheme.colorScheme.onSurface else Fmc.secondary)
                        }
                    }
                }
            }
            model.error?.let { Text(it, Modifier.padding(horizontal = 32.dp, vertical = 8.dp), color = Fmc.danger, style = MaterialTheme.typography.bodySmall) }
        }
        if (model.changed) Box(Modifier.padding(horizontal = 16.dp, vertical = 10.dp)) {
            PrimaryButton(stringResource(if (model.busy) R.string.widgets_saving else R.string.widgets_save), !model.busy) {
                scope.launch { model.save(context, app.store) }
            }
        }
    }
}
