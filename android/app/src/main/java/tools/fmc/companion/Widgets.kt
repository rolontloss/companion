package tools.fmc.companion

import android.content.Context
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.round
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import tools.fmc.companion.wire.Card
import tools.fmc.companion.wire.CardFormat
import tools.fmc.companion.wire.CardList
import tools.fmc.companion.wire.CardWidget
import tools.fmc.companion.wire.LoaderState
import tools.fmc.companion.wire.StockSession
import tools.fmc.companion.wire.TilePlace
import tools.fmc.companion.wire.UploadError
import tools.fmc.companion.wire.WireError
import tools.fmc.companion.wire.cards
import tools.fmc.companion.wire.setCards
import tools.fmc.companion.wire.watchDevice

// The cards right of the watch face, as Nothing X's Widgets page edits them (docs/widgets.md). Read and written whole
// over the stock session (wire/Cards.kt), so Nothing X has to be closed, as for a face. Edits stay on the phone until
// Save. Port of ios/App/Watch/WidgetsView.swift.

/** ios/App/Widgets/widgets.json (an asset here): the firmware's own widgets by family. */
class WidgetCatalog(json: JSONObject) {
    /** [params]: the kinds a widget of this family comes in (a workout's type); none = 0. */
    class Family(val name: String, val ids: List<Int>, params: List<Int>) {
        val tiles = params.flatMap { p -> ids.map { CardWidget(it, p) } }
    }

    /** A stock screen as a whole card (Watch 3 Pro). */
    class Page(val name: String, val key: Int)

    val wide = ints(json.getJSONArray("wide")).toSet()
    val families = json.getJSONArray("families").let { a ->
        List(a.length()) { a.getJSONObject(it) }.map { f ->
            Family(f.getString("name"), ints(f.getJSONArray("ids")), f.optJSONArray("params")?.let(::ints) ?: listOf(0))
        }
    }
    val pages = json.getJSONArray("pages").let { a ->
        List(a.length()) { a.getJSONObject(it) }.map { Page(it.getString("name"), it.getInt("key")) }
    }

    companion object {
        private fun ints(a: JSONArray) = List(a.length()) { a.getInt(it) }
        private val cache = mutableMapOf<String, WidgetCatalog?>()
        fun of(context: Context, device: String) = cache.getOrPut(device) {
            val all = JSONObject(context.assets.open("widgets.json").bufferedReader().use { it.readText() })
            all.optJSONObject(device)?.let(::WidgetCatalog)
        }

        fun title(name: String) = when (name) {
            "steps" -> str(R.string.widget_steps)
            "calories" -> str(R.string.widget_calories)
            "stand" -> str(R.string.widget_stand)
            "exercise" -> str(R.string.widget_exercise)
            "heart" -> str(R.string.widget_heart)
            "spo2" -> str(R.string.widget_spo2)
            "stress" -> str(R.string.widget_stress)
            "sleep" -> str(R.string.widget_sleep)
            "weather" -> str(R.string.widget_weather)
            "timer" -> str(R.string.widget_timer)
            "stopwatch" -> str(R.string.widget_stopwatch)
            "breathing" -> str(R.string.widget_breathing)
            "battery" -> str(R.string.widget_battery)
            "recents" -> str(R.string.widget_recents)
            "contacts" -> str(R.string.widget_contacts)
            "keypad" -> str(R.string.widget_keypad)
            "workout" -> str(R.string.widget_workout)
            "music" -> str(R.string.widget_music)
            "activity" -> str(R.string.widget_activity)
            "vitality" -> str(R.string.widget_vitality)
            "cycle" -> str(R.string.widget_cycle)
            "alarm" -> str(R.string.widget_alarm)
            "calendar" -> str(R.string.widget_calendar)
            "camera" -> str(R.string.widget_camera)
            "todo" -> str(R.string.widget_todo)
            "assistant" -> str(R.string.widget_assistant)
            "news" -> str(R.string.widget_news)
            "chatgpt" -> "ChatGPT"
            "world_clock" -> str(R.string.widget_world_clock)
            "calculator" -> str(R.string.widget_calculator)
            "phone" -> str(R.string.widget_phone)
            "coach" -> str(R.string.widget_coach)
            "daily" -> str(R.string.widget_daily)
            else -> name
        }
    }
}

/** A place on the page: a screen (past the last one: a new one), or a tile of it (its free slots count on after the tiles). */
data class Spot(val card: Int, val tile: Int? = null)

private val EMPTY = Card.Widgets(emptyList())
private val Card.tiles get() = (this as? Card.Widgets)?.widgets ?: emptyList()

object WidgetsModel {
    private var watchId: String? = null
    var device by mutableStateOf("watch_pro_2")
        private set
    /** The list as the watch last told it; null = not read yet. */
    var onWatch by mutableStateOf<CardList?>(null)
        private set
    /** What the page shows: the screens right of the face, in the list's order. */
    var cards by mutableStateOf(emptyList<Card>())
        private set
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set

    val format get() = CardFormat.of(device)

    /** What Save sends. A card left without tiles goes. */
    val draft get() = CardList(onWatch?.wrap ?: false, cards.filter { it != EMPTY })
    val changed get() = onWatch != null && onWatch != draft
    val hasRoom get() = cards.size < format.shown

    fun show(list: CardList) {
        onWatch = list
        cards = list.cards
    }

    fun undo() { onWatch?.let(::show) }

    private fun set(i: Int, ws: List<CardWidget>) { cards = cards.toMutableList().also { it[i] = Card.Widgets(ws) } }

    fun add(card: Card) { cards = cards + card }

    /** Puts a tile on card [i]; past the last one = a new screen. */
    fun add(w: CardWidget, i: Int, wide: (CardWidget) -> Boolean) {
        val ws = (cards.getOrNull(i) ?: return add(Card.Widgets(listOf(w)))).tiles + w
        CardFormat.arrange(ws.map(wide))?.let { order -> set(i, order.map { ws[it] }) }
    }

    fun remove(at: Spot, wide: (CardWidget) -> Boolean) {
        if (at.tile == null) { cards = cards.filterIndexed { i, _ -> i != at.card }; return }
        val ws = cards[at.card].tiles.filterIndexed { i, _ -> i != at.tile }
        set(at.card, CardFormat.arrange(ws.map(wide))?.map { ws[it] } ?: ws)
    }

    /** Whether a screen has a place to go on that side. */
    fun canStep(i: Int, right: Boolean) = (if (right) i + 1 else i - 1) in cards.indices
    fun step(i: Int, right: Boolean) { if (canStep(i, right)) move(i, if (right) i + 1 else i - 1) }
    private fun move(i: Int, to: Int) { cards = cards.toMutableList().apply { val card = removeAt(i); add(minOf(to, size), card) } }

    /** A tile or a whole screen dragged to another place. */
    fun drop(from: Spot, to: Spot, wide: (CardWidget) -> Boolean) {
        val tile = from.tile
        if (tile == null) {
            move(from.card, to.card)
        } else if (to.card !in cards.indices) {
            val w = cards[from.card].tiles[tile]
            remove(from, wide)
            add(w, to.card, wide)
        } else {
            val at = to.tile?.takeIf { it < cards[to.card].tiles.size }
            CardFormat.move(cards, from.card, tile, to.card, at, wide)?.let { cards = it }
        }
    }

    suspend fun read(context: Context, store: SecureStore, bind: Boolean) =
        run(context, store, bind) { show(it.cards(format)) }

    suspend fun save(context: Context, store: SecureStore) = run(context, store, true) { session ->
        // the list is one record: a card added on the watch since would go with this write
        val now = session.cards(format)
        if (now != onWatch) {
            show(now)
            error = str(R.string.widgets_changed_on_watch)
        } else {
            val sent = draft
            val kept = session.setCards(sent, format)
            if (kept == sent) {   // the empty screens weren't sent
                onWatch = kept
                cards = cards.filter { it != EMPTY }
            } else {
                show(kept)
                error = str(R.string.widgets_not_kept)
            }
        }
    }

    internal fun selectWatch(id: String?, device: String) {
        // Two watches of the same model can report identical cards.
        if (id == null || id != watchId || device != this.device) {
            onWatch = null
            cards = emptyList()
        }
        watchId = id
        this.device = device
    }

    private suspend fun run(context: Context, store: SecureStore, bind: Boolean, body: suspend (StockSession) -> Unit) {
        if (busy) return
        busy = true
        error = null
        try {
            withStockSession(context, store, bind, before = { link ->
                selectWatch(link.watchId, watchDevice(link.watchName))
            }) { session, _ -> body(session) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // without a usable key reading needs a bind (a popup on the watch), which only the user's button starts
            if (bind || e !is UploadError.AuthFailed && e !is WireError.Timeout) {
                DevLog.log(context, "widgets: $e")
                error = str(R.string.widgets_failed, e.message.toString())
            }
        } finally {
            busy = false
        }
    }

    /** Screenshots (`--es widgets <device>`, DEBUG): the list the watch ships with, without Bluetooth. */
    fun demo(device: String) {
        selectWatch(null, device)
        fun t(vararg ids: Int) = Card.Widgets(ids.map { CardWidget(it, if (it == 90) 2 else 0) })
        show(if (device == "watch_3_pro") CardList(false, listOf(0x21, 0x19, 0x1A, 0x1B, 0x1C).map { Card.Mapped(it) } +
            listOf(t(12, 11, 13, 21), Card.Widgets(listOf(CardWidget(0x18, 1)))))
        else CardList(false, listOf(t(93, 97), t(25, 46, 35), t(92, 4, 90), t(72, 81, 83),
            Card.Widgets(listOf(CardWidget(0x40, 1))), Card.View(0xF8))))
    }
}

/** What the tiles' names and pictures need: the watch's catalog and its apps. */
private class Tiles(val context: Context, val model: WidgetsModel, val loader: LoaderState?) {
    val format = model.format
    val catalog = WidgetCatalog.of(context, model.device)

    fun wide(w: CardWidget) = w.id == format.appWidget || catalog?.wide?.contains(w.id) == true
    fun places(ws: List<CardWidget>) = CardFormat.places(ws.map(::wide))
    /** These tiles in an order the watch shows whole; null = too many. */
    fun arrange(ws: List<CardWidget>) = CardFormat.arrange(ws.map(::wide))?.map { ws[it] }

    /** The free slots of a screen, the one the watch fills next first. */
    fun free(ws: List<CardWidget>) = if (ws.size < CardList.MAX_WIDGETS) CardFormat.free(ws.map(::wide)) else emptyList()
    fun app(slot: Int) = loader?.apps?.get(slot)?.name
    fun appTitle(slot: Int) = app(slot)?.let { StoreApps.listing(it)?.name ?: it } ?: str(R.string.widget_app_slot, slot + 1)

    /** The app slot whose page this view is. */
    fun pageSlot(view: Int) = (view - format.pageView).takeIf { it in 0 until (loader?.slots ?: 24) }

    fun title(w: CardWidget) = when {
        w.id == format.appWidget && w.param == 0 -> str(R.string.apps)
        w.id == format.appWidget -> appTitle(w.param - 1)
        else -> catalog?.families?.firstOrNull { w.id in it.ids }?.let { WidgetCatalog.title(it.name) } ?: str(R.string.widget_unknown, w.id)
    }

    fun title(card: Card, i: Int) = when (card) {
        is Card.Widgets -> str(R.string.widgets_screen, i + 1)
        is Card.Mapped -> catalog?.pages?.firstOrNull { it.key == card.key }?.let { WidgetCatalog.title(it.name) } ?: str(R.string.widget_page)
        is Card.View -> pageSlot(card.view)?.let(::appTitle) ?: str(R.string.widget_page)
    }

    /** The Apps menu's tile and every installed app's card, on a stub that has them. */
    val apps get() = if (loader == null || loader.figos || loader.stub.version < format.appStub) emptyList()
        else (listOf(0) + loader.apps.keys.sorted().map { it + 1 }).map { CardWidget(format.appWidget, it) }

    fun art(w: CardWidget) = (if (w.param > 0) art("${model.device}-${w.id}_${w.param}") else null) ?: art("${model.device}-${w.id}")
    fun art(name: String): ImageBitmap? = pictures.getOrPut(name) {
        runCatching { context.assets.open("$name.webp").use { BitmapFactory.decodeStream(it).asImageBitmap() } }.getOrNull()
    }

    companion object { private val pictures = mutableMapOf<String, ImageBitmap?>() }
}

/**
 * The watch's screens as they are, with their slots: tap a free one to add, drag a tile to another slot or screen, hold it
 * to delete.
 */
@Composable
fun WidgetsScreen(app: AppModel, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val model = WidgetsModel
    val tiles = remember(model.device, app.loader, StoreApps.all) { Tiles(context, model, app.loader) }
    var adding by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(Unit) { StoreApps.load() }
    LaunchedEffect(Unit) { if (model.onWatch == null) model.read(context, app.store, bind = false) }
    Column(Modifier.fillMaxSize()) {
        Bar(stringResource(R.string.widgets), back) {
            if (model.changed) TextButton({ model.undo() }, enabled = !model.busy) { Text(stringResource(R.string.undo)) }
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            if (model.onWatch == null) Section(footer = stringResource(R.string.widgets_read_footer)) {
                if (model.busy) Text(stringResource(R.string.reading_watch), color = Fmc.secondary)
                else PrimaryButton(stringResource(R.string.widgets_read)) { scope.launch { model.read(context, app.store, bind = true) } }
            } else {
                ScreenStrip(app, tiles) { adding = it }
                Text(if (model.hasRoom) stringResource(R.string.widgets_order_footer) else stringResource(R.string.widgets_full_footer, model.format.shown),
                    Modifier.padding(horizontal = 24.dp, vertical = 8.dp), color = Fmc.secondary, style = MaterialTheme.typography.bodySmall)
            }
            model.error?.let { Text(it, Modifier.padding(horizontal = 32.dp, vertical = 8.dp), color = Fmc.danger, style = MaterialTheme.typography.bodySmall) }
        }
        if (model.changed) Box(Modifier.padding(horizontal = 16.dp, vertical = 10.dp)) {
            PrimaryButton(stringResource(if (model.busy) R.string.widgets_saving else R.string.widgets_save), !model.busy) {
                scope.launch { model.save(context, app.store) }
            }
        }
    }
    adding?.let { i ->
        WidgetPicker(tiles, model.cards.getOrNull(i)?.tiles ?: emptyList(), { adding = null }) { adding = null; model.add(it, i, tiles::wide) }
    }
}

/** How big a screen is on the page. */
private val SCREEN = 240.dp

/** A round thing of the strip and its name. */
@Composable
private fun Cell(title: String, content: @Composable () -> Unit) = Column(Modifier.width(SCREEN), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
    content()
    Text(title, color = Fmc.secondary, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

/** The face on the watch now, where the swipes start. */
@Composable
private fun FaceCell(app: AppModel, context: Context) {
    val face = remember { facesOnWatch(context).let { on -> on.faces.firstOrNull { it.id == on.active } } }
        ?.takeIf { (app.dials[it.id]?.thumbURL ?: it.preview) != null }
    Cell(stringResource(R.string.widgets_face)) {
        Box(Modifier.size(SCREEN).clip(CircleShape).background(Color.Black).border(2.5.dp, Color(0xFFFFC700), CircleShape), contentAlignment = Alignment.Center) {
            if (face != null) DialPicture(app, face, Modifier.fillMaxSize())
            else Icon(painterResource(R.drawable.ic_watch), null, Modifier.size(64.dp), Color.White.copy(alpha = 0.7f))
        }
    }
}

private data class Drag(val from: Spot, val start: Offset, val finger: Offset, val grab: Offset, val moved: Boolean = false)

/**
 * As they lie on the watch: all the screens right of the face, a place for a new one at the end.
 * One detector for all of them: hold, then drag or let go for the menu.
 */
@Composable
private fun ScreenStrip(app: AppModel, tiles: Tiles, add: (Int) -> Unit) {
    val model = tiles.model
    val scroll = rememberScrollState()
    var viewport by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val haptic = LocalHapticFeedback.current
    val slop = LocalViewConfiguration.current.touchSlop
    val places = remember { mutableMapOf<Spot, LayoutCoordinates>() }
    var grid by remember { mutableStateOf<LayoutCoordinates?>(null) }
    var drag by remember { mutableStateOf<Drag?>(null) }
    var menu by remember { mutableStateOf<Spot?>(null) }

    fun rect(s: Spot): Rect? {
        val g = grid?.takeIf { it.isAttached } ?: return null
        return places[s]?.takeIf { it.isAttached }?.let { g.localBoundingBoxOf(it, clipBounds = false) }
    }
    fun hit(p: Offset) = places.keys.filter { rect(it)?.contains(p) == true }.maxByOrNull { if (it.tile == null) 0 else 1 }

    // near an edge of the page the strip goes on under the finger
    LaunchedEffect(drag != null) {
        while (drag != null) {
            withFrameNanos { }
            val d = drag?.takeIf { it.moved } ?: continue
            val (g, v) = (grid ?: continue) to (viewport ?: continue)
            val x = v.localPositionOf(g, d.finger).x
            val edge = v.size.width * 0.12f
            val by = if (x < edge) -14f else if (x > v.size.width - edge) 14f else continue
            val went = scroll.scrollBy(by)
            drag = drag?.let { it.copy(finger = it.finger + Offset(went, 0f)) }
        }
    }

    Box(Modifier.fillMaxWidth().onGloballyPositioned { viewport = it }.horizontalScroll(scroll).padding(horizontal = 20.dp, vertical = 8.dp).onGloballyPositioned { grid = it }
        .pointerInput(tiles, model.busy) {
            if (model.busy) return@pointerInput
            detectDragGesturesAfterLongPress(
                onDragStart = { p ->
                    // a free slot and the new screen are not things to hold
                    val s = hit(p)?.takeIf { it.card in model.cards.indices && (it.tile == null || it.tile < model.cards[it.card].tiles.size) }
                    if (s != null) {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        drag = Drag(s, p, p, p - rect(s)!!.topLeft)
                    }
                },
                onDrag = { change, by ->
                    drag?.let { d ->
                        change.consume()
                        val finger = d.finger + by
                        drag = d.copy(finger = finger, moved = d.moved || (finger - d.start).getDistance() > slop)
                    }
                },
                onDragEnd = {
                    drag?.let { d -> if (d.moved) hit(d.finger)?.let { model.drop(d.from, it, tiles::wide) } else menu = d.from }
                    drag = null
                },
                onDragCancel = { drag = null })
        }) {
        val held = drag?.takeIf { it.moved }
        val over = held?.let { hit(it.finger)?.card }
        val count = model.cards.size + if (model.hasRoom) 1 else 0
        // what is gone from the page is no place to drop on
        SideEffect { places.keys.removeAll { it.card >= count || it.tile != null && it.tile >= CardList.MAX_WIDGETS } }
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            FaceCell(app, tiles.context)
            repeat(count) { i ->
                val card = model.cards.getOrNull(i)
                Cell(if (card == null) stringResource(R.string.widgets_add_screen) else tiles.title(card, i)) {
                    Box(Modifier.size(SCREEN).onGloballyPositioned { places[Spot(i)] = it }
                        .then(if (over == i) Modifier.border(2.dp, MaterialTheme.colorScheme.primary, CircleShape) else Modifier)) {
                        if (card == null) NewScreen(tiles, SCREEN) { add(i) }
                        else {
                            ScreenPanel(tiles, card, i, SCREEN, held?.from, menu, { menu = null },
                                { spot, at -> if (at == null) places.remove(spot) else places[spot] = at }) { add(i) }
                            ScreenMenu(tiles, i, menu == Spot(i)) { menu = null }
                        }
                    }
                }
            }
        }
        held?.let { d ->
            Box(Modifier.offset { (d.finger - d.grab).round() }.alpha(0.9f)) {
                val card = model.cards.getOrNull(d.from.card) ?: return@Box
                val tile = d.from.tile?.let { card.tiles.getOrNull(it) }
                if (tile != null) TileArt(tiles, tile, SCREEN / 466 * tiles.format.tile) else ScreenPanel(tiles, card, d.from.card, SCREEN)
            }
        }
    }
}

/** The end of the strip: a new screen with a widget, or a stock page (Watch 3 Pro). */
@Composable
private fun NewScreen(tiles: Tiles, side: Dp, add: () -> Unit) {
    val model = tiles.model
    val pages = tiles.catalog?.pages.orEmpty().filter { p -> Card.Mapped(p.key) !in model.cards }
    var menu by remember { mutableStateOf(false) }
    val name = stringResource(R.string.widgets_add_screen)
    Box(Modifier.size(side).clip(CircleShape).dashed(Fmc.secondary, side / 2)
        .clickable(enabled = !model.busy) { if (pages.isEmpty()) add() else menu = true }.semantics { contentDescription = name },
        contentAlignment = Alignment.Center) {
        Icon(Icons.Default.Add, null, tint = Fmc.secondary)
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text(stringResource(R.string.widgets)) }, { menu = false; add() })
            pages.forEach { p -> DropdownMenuItem({ Text(WidgetCatalog.title(p.name)) }, { menu = false; model.add(Card.Mapped(p.key)) }) }
        }
    }
}

@Composable
private fun ScreenMenu(tiles: Tiles, i: Int, open: Boolean, close: () -> Unit) = DropdownMenu(open, close) {
    val model = tiles.model
    if (model.canStep(i, false)) DropdownMenuItem({ Text(stringResource(R.string.widgets_left)) }, { close(); model.step(i, false) })
    if (model.canStep(i, true)) DropdownMenuItem({ Text(stringResource(R.string.widgets_right)) }, { close(); model.step(i, true) })
    DropdownMenuItem({ Text(stringResource(R.string.widgets_delete_screen), color = Fmc.danger) }, { close(); model.remove(Spot(i), tiles::wide) })
}

private fun Modifier.dashed(color: Color, radius: Dp) = drawBehind {
    val w = 1.5.dp.toPx()
    drawRoundRect(color, Offset(w / 2, w / 2), Size(size.width - w, size.height - w), CornerRadius(radius.toPx()),
        Stroke(w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 4.dp.toPx()))))
}

/** Every widget of this watch by family; the ones without room on the card are dimmed. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun WidgetPicker(tiles: Tiles, ws: List<CardWidget>, close: () -> Unit, pick: (CardWidget) -> Unit) =
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        // Watch 3 Pro: every widget comes in one look, so they go four a row under their names
        val single = tiles.catalog?.wide?.isEmpty() == true
        val families = listOf(stringResource(R.string.widgets_apps) to tiles.apps).filter { it.second.isNotEmpty() } +
            if (single) emptyList() else tiles.catalog?.families.orEmpty().map { WidgetCatalog.title(it.name) to it.tiles }
        @Composable fun Tile(w: CardWidget, height: Dp) {
            val fits = tiles.arrange(ws + w) != null
            val name = tiles.title(w)
            Box(Modifier.alpha(if (fits) 1f else 0.3f).clickable(enabled = fits) { pick(w) }.semantics { contentDescription = name }) { TileArt(tiles, w, height) }
        }
        Text(stringResource(R.string.widgets_add), Modifier.padding(start = 20.dp, end = 20.dp, bottom = 16.dp), style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.SemiBold)
        LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            items(families.size) { k ->
                val (title, widgets) = families[k]
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(title, Modifier.padding(horizontal = 20.dp), fontWeight = FontWeight.SemiBold)
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        widgets.forEach { Tile(it, 80.dp) }
                    }
                }
            }
            if (single) items(tiles.catalog!!.families.chunked(4)) { row ->
                Row(Modifier.padding(horizontal = 16.dp)) {
                    row.forEach { f ->
                        Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
                            f.tiles.forEach { Tile(it, 76.dp) }
                            Text(WidgetCatalog.title(f.name), style = MaterialTheme.typography.labelSmall, textAlign = TextAlign.Center)
                        }
                    }
                    repeat(4 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }

/** The watch's round panel with a card on it, laid out by the firmware's own grid. */
@Composable
private fun ScreenPanel(
    tiles: Tiles, card: Card, i: Int, side: Dp, held: Spot? = null, menu: Spot? = null, closeMenu: () -> Unit = {},
    place: (Spot, LayoutCoordinates?) -> Unit = { _, _ -> }, add: () -> Unit = {},
) {
    val f = tiles.format
    val px = side / 466
    Box(Modifier.size(side).clip(CircleShape).background(Color.Black).border(1.dp, Color.White.copy(alpha = 0.15f), CircleShape)) {
        when (card) {
            is Card.Widgets -> {
                val ws = card.widgets
                val height = px * f.tile
                fun Modifier.at(p: TilePlace) = offset(px * (f.origin + p.col * (f.tile + f.gap)), px * (f.origin + p.row * (f.tile + f.gap)))
                val delete = stringResource(R.string.delete)
                tiles.places(ws)?.forEachIndexed { k, p ->
                    val spot = Spot(i, k)
                    val name = tiles.title(ws[k])
                    Box(Modifier.at(p).onGloballyPositioned { place(spot, it) }.alpha(if (held == spot) 0.25f else 1f).semantics {
                        contentDescription = name
                        customActions = listOf(CustomAccessibilityAction(delete) { tiles.model.remove(spot, tiles::wide); true })
                    }) {
                        TileArt(tiles, ws[k], height)
                        DropdownMenu(menu == spot, closeMenu) {
                            DropdownMenuItem({ Text(delete, color = Fmc.danger) }, { closeMenu(); tiles.model.remove(spot, tiles::wide) })
                        }
                    }
                }
                val free = tiles.free(ws)
                val addName = stringResource(R.string.widgets_add)
                free.forEachIndexed { k, p ->
                    Box(Modifier.at(p).onGloballyPositioned { place(Spot(i, ws.size + k), it) }.size(height).clip(RoundedCornerShape(height * 0.23f))
                        .dashed(Color.White.copy(alpha = 0.35f), height * 0.23f).clickable(enabled = !tiles.model.busy, onClick = add)
                        .semantics { contentDescription = addName }, contentAlignment = Alignment.Center) {
                        // whichever is tapped, the watch puts the tile in the first one
                        Icon(Icons.Default.Add, null, Modifier.size(height * 0.5f), Color.White)
                    }
                }
                SideEffect { (ws.size + free.size until CardList.MAX_WIDGETS).forEach { place(Spot(i, it), null) } }
            }
            is Card.Mapped -> tiles.art("${tiles.model.device}-page${card.key}")?.let { Image(it, null, Modifier.fillMaxSize()) }
            is Card.View -> tiles.pageSlot(card.view)?.let(tiles::app)?.let {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { AppIcon(it, side * 0.4f) }
            }
        }
    }
}

/** A widget as the watch draws it (frames of the stock firmware with no data yet); an app's card as the stub does. */
@Composable
private fun TileArt(tiles: Tiles, w: CardWidget, height: Dp) {
    val f = tiles.format
    val size = Modifier.size(if (tiles.wide(w)) height * ((2 * f.tile + f.gap).toFloat() / f.tile) else height, height)
    val art = tiles.art(w)
    if (art != null) return Image(art, null, size, contentScale = ContentScale.FillBounds)
    Row(size.background(Color(0xFF2B2E30), RoundedCornerShape(height * 0.23f)).padding(height * 0.14f), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(height * 0.12f, Alignment.CenterHorizontally)) {
        if (w.id == f.appWidget && w.param > 0) tiles.app(w.param - 1)?.let { AppIcon(it, height * 0.42f) }
        Text(tiles.title(w), color = Color.White, fontSize = (height.value * 0.17f).sp, lineHeight = (height.value * 0.21f).sp,
            fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}
