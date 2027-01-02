package tools.fmc.companion

import androidx.compose.ui.res.stringResource
import androidx.compose.ui.res.pluralStringResource
import android.content.Context
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.material3.IconButton
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.background
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.foundation.layout.width
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.CircularProgressIndicator
import android.content.ComponentName
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.zIndex
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Email
import tools.fmc.companion.wire.orderCapacity
import tools.fmc.companion.wire.setOrder
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import java.net.URLEncoder
import org.json.JSONObject
import tools.fmc.companion.wire.LoaderState
import tools.fmc.companion.wire.PackageHeader
import tools.fmc.companion.wire.Stub
import tools.fmc.companion.wire.AppCatalogEntry
import tools.fmc.companion.wire.AppCategory
import tools.fmc.companion.wire.AppCompanion
import tools.fmc.companion.wire.resolveCatalog
import tools.fmc.companion.wire.packageDevices
import tools.fmc.companion.wire.parseHeader
import tools.fmc.companion.wire.settingsPageUrl
import tools.fmc.companion.wire.appBundle
import tools.fmc.companion.wire.FIGOS_SLOT
import tools.fmc.companion.wire.FigosApp
import tools.fmc.companion.wire.FigosError
import tools.fmc.companion.wire.FigosFace
import tools.fmc.companion.wire.KIND_WASM
import tools.fmc.companion.wire.figosList
import tools.fmc.companion.wire.figosRemove
import tools.fmc.companion.wire.readLoader
import tools.fmc.companion.wire.matchesRemoval
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.Badge as CountPill

// The apps on the watch and what each may use on the phone (docs/miniapp-rpc.md, "Permissions"): a list of apps,
// and per app "Allow <app> to access" with a switch per permission.

/**
 * An app on the watch, or one that has answers on the phone but is not on the watch now. A figOS app has no slot of its
 * own: its [slot] is [FIGOS_SLOT], its [label] the name figOS lists.
 */
class WatchApp(val name: String, val header: PackageHeader? = null, val slot: Int? = null, val label: String? = null) {
    /** The store's name for it, else figOS's, else the package name. */
    val title get() = StoreApps.listing(name)?.name ?: label ?: name
    val figos get() = slot == FIGOS_SLOT
    val detail get() = when {
        header == null || slot == null -> str(R.string.not_on_watch)
        // the slot is on the app's page: in a row it is noise
        update != null -> str(R.string.app_version_update, versionText(header.version), versionText(update!!.version))
        else -> str(R.string.app_version, versionText(header.version))
    }
    /** Every word of the search is in its name, summary, author or category (its English id too: "game"). */
    fun matches(query: String): Boolean {
        val words = query.split(" ").filter { it.isNotEmpty() }.ifEmpty { return true }
        val l = StoreApps.listing(name)
        val text = listOfNotNull(title, name, l?.summary, l?.author, l?.catalog?.category?.let(::categoryTitle), l?.catalog?.category?.id).joinToString("\n")
        return words.all { text.contains(it, ignoreCase = true) }
    }

    /** The store's build when it's newer than the one on the watch. */
    val update get() = header?.let { h -> StoreApps.latest(name)?.takeIf { it.version > h.version } }

    companion object {
        fun figos(app: FigosApp) = WatchApp(app.id, PackageHeader(KIND_WASM, app.id, app.version), FIGOS_SLOT, app.name)

        fun all(loader: LoaderState?, grants: Grants): List<WatchApp> {
            val installed = if (loader?.figos == true) loader.figosApps.orEmpty().map { figos(it) }
                else (loader?.apps ?: emptyMap()).toSortedMap().map { (slot, h) -> WatchApp(h.name, h, slot) }
            val names = installed.map { it.name }.toSet()
            return installed + grants.packages().filter { it !in names }.map { WatchApp(it) }
        }

        /** Every app in the FMC store, the ones on the watch with their version and slot, then the installed and asked ones the store doesn't list. */
        fun store(loader: LoaderState?, grants: Grants): List<WatchApp> {
            val on = all(loader, grants).filter { it.slot != null }
            return StoreApps.all.filter { l ->
                // a figOS watch takes figOS apps only, and only it takes them; the store's apps for another watch only
                // are left out, unless one is on this watch
                // (figOS's faces have the Watch faces tab: figosFaces)
                if (loader?.figos == true) l.figos && !l.figosFace
                else !l.figos && (l.device.isEmpty() || l.device == lastWatchDevice ||
                    on.any { StoreApps.listing(it.name)?.slug == l.slug })
            }.map { l ->
                on.firstOrNull { StoreApps.listing(it.name)?.slug == l.slug } ?: WatchApp(l.slug)
            } + all(loader, grants).filter { StoreApps.listing(it.name) == null }
        }

        /** The store's watch faces for figOS, the ones on the watch with their version. Not by `loader.figos`: the tab
         *  keeps them while the watch is away. */
        fun figosFaces(loader: LoaderState?, grants: Grants): List<WatchApp> {
            val on = if (loader?.figos == true) all(loader, grants) else emptyList()
            return StoreApps.all.filter { it.figosFace }.map { l ->
                on.firstOrNull { StoreApps.listing(it.name)?.slug == l.slug } ?: WatchApp(l.slug)
            }
        }
    }
}

/** The FMC store's listing of watch apps (fmc.tools `apps`), matched to a package by slug or name. Loaded once per launch. */
/** The header's u32 version as the store's MAJOR.MINOR.PATCH (apps/scripts/store build_number), else the number. */
fun versionText(v: Long) = if (v >= 1024) "${v shr 20}.${v shr 10 and 1023}.${v and 1023}" else "$v"

/** The store `device` of a figOS app. */
const val FIGOS_DEVICE = "figos"

/** The pending asks of the apps this watch runs: figOS's and the App Loader's each wait for their own firmware. */
fun Grants.asks(model: AppModel): List<Pair<String, String>> {
    val on = model.listedLoader?.figosApps.orEmpty()
    return pending().filter { (pkg, _) -> (StoreApps.listing(pkg)?.figos == true || on.any { it.id == pkg }) == model.runsFigos }
}

/** One watch's settings files. The version and image CRC are in the header the watch reports. */
internal class LocalPages(saved: Map<String, *>, private val write: (String, String?) -> Unit) {
    private val pages = mutableStateMapOf<String, String>().apply {
        saved.forEach { (pkg, page) -> if (page is String) put(pkg, page) }
    }
    val names get() = pages.keys.sorted()
    fun html(pkg: String) = pages[pkg]?.substringAfter('|')
    fun storePageNames(names: List<String>) = names.filter { it !in pages }

    private fun prefix(header: PackageHeader) = "${header.version}:${header.crc}|"

    fun replace(pkg: String, html: String?, header: PackageHeader? = null) {
        val page = if (html != null && header != null) prefix(header) + html else null
        if (pages[pkg] == page) return
        write(pkg, page)
        if (page == null) pages.remove(pkg) else pages[pkg] = page
    }

    fun reconcile(installed: Collection<PackageHeader>) {
        for ((pkg, page) in pages.toMap()) {
            if (installed.none { it.name == pkg && page.startsWith(prefix(it)) }) replace(pkg, null)
        }
    }
}

internal class WatchPages(initial: String?, private val open: (String?) -> LocalPages) {
    private var current by mutableStateOf(initial to open(initial))
    val bundled get() = current.second

    // A transfer can finish after another watch has been selected.
    fun forWatch(id: String) = if (id == current.first) bundled else open(id)

    fun reconcile(loader: LoaderState?, lastWatch: String?) {
        val id = loader?.watchId ?: lastWatch
        if (current.first != id) current = id to open(id)
        if (loader != null) bundled.reconcile(if (loader.figos) emptyList() else loader.apps.values)
    }
}

object StoreApps {
    class Listing(val id: String, val slug: String, val name: String, val icon: String?, val pkg: String?,
                  val summary: String = "", val description: String = "", val author: String = "", val version: String = "",
                  val abi: String = "", val source: String = "", val downloads: Int = 0, val screenshots: List<String> = emptyList(),
                  /** The one watch it runs on ("watch_pro_2", "watch_3_pro"), "" = every watch (cmf-watch-sdk
                   *  docs/abi-1.4.md, "Watch models"; the store reads it from the package) */
                  val device: String = "", val created: String = "", val updated: String = "",
                  /** Its category and companion kind, as the Apps shelf on fmc.tools has them. */
                  val catalog: AppCatalogEntry = AppCatalogEntry(AppCategory.PRODUCTIVITY_UTILITIES, AppCompanion.STANDALONE)) {
        val page get() = "$FMC/apps/$id"
        /** A figOS app (a kind-3 package; the store's publish hook sets the device): for a figOS watch only. */
        val figos get() = device == FIGOS_DEVICE
        /** A figOS app that draws the watch face: the author's `Category: Watch faces`. */
        val figosFace get() = figos && catalog.category == AppCategory.WATCH_FACES
        /** The download hook: counts the install as a download and redirects to the package. */
        val download get() = "$FMC/api/apps/$id/download"
    }

    private var byKey by mutableStateOf<Map<String, Listing>>(emptyMap())
    /** slug → the store package's header. Its u32 version, not the listing's text: SDK examples don't encode it. */
    private var headers by mutableStateOf<Map<String, PackageHeader>>(emptyMap())

    /** By name, for the All segment. */
    val all get() = byKey.values.distinct().sortedBy { it.name.lowercase() }
    var loaded by mutableStateOf(false)
        private set

    fun listing(pkg: String) = byKey[pkg.lowercase()]
    fun latest(pkg: String) = listing(pkg)?.let { headers[it.slug] }

    private val settingsPages = mutableStateMapOf<String, String>()
    private fun watchKey() = appContext.getSharedPreferences("app", 0).getString("watch", "")
    private fun pagesForWatch(id: String?) = appContext.getSharedPreferences("app-pages-$id", Context.MODE_PRIVATE).let { prefs ->
        LocalPages(prefs.all) { pkg, page -> prefs.edit().putString(pkg, page).apply() }
    }
    internal val pages by lazy { WatchPages(watchKey(), ::pagesForWatch) }
    internal val bundled get() = pages.bundled

    fun reconcilePages(loader: LoaderState?) = pages.reconcile(loader, watchKey())

    fun settingsPage(pkg: String) = bundled.html(pkg) ?: settingsPages[pkg]

    /** Reads the app's settings page again; offline keeps the one from before. */
    suspend fun loadSettingsPage(pkg: String) {
        if (bundled.html(pkg) != null) return
        val l = listing(pkg) ?: return
        try {
            settingsPages[pkg] = http("GET", settingsPageUrl(l.slug, l.figos))
        } catch (e: ServerError) {
            if (e.status == 404) settingsPages.remove(pkg)
        } catch (_: java.io.IOException) {}
    }

    suspend fun load() {
        if (loaded) return
        val filter = URLEncoder.encode("published = true", "UTF-8")
        val body = runCatching {
            http("GET", "$FMC/api/collections/apps/records?filter=$filter&perPage=200&fields=id,collectionId,slug,name,icon,package,summary,description,author,version,abi,source,device,created,updated,downloads,screenshots")
        }.getOrNull() ?: return
        byKey = parse(body)
        loaded = true
        // ponytail: one 64-byte request per store app, a few dozen at most; a version field with the header's u32 on
        // the store record would make this one request
        headers = coroutineScope {
            all.map { l -> async { l.pkg?.let { runCatching { parseHeader(download(it, 64)) }.getOrNull() }?.let { l.slug to it } } }
                .awaitAll().filterNotNull().toMap()
        }
    }

    /** slug and name, lowercased → listing. A slug always wins and a figOS app never takes a name from another: both
     *  have a Calendar, and the wrong one here is the wrong package installed. */
    fun parse(json: String): Map<String, Listing> {
        val items = JSONObject(json).getJSONArray("items")
        val all = mutableListOf<Listing>()
        for (i in 0 until items.length()) {
            val r = items.getJSONObject(i)
            val icon = r.optString("icon")
            // ponytail: BitmapFactory has no SVG decoder, those apps keep the letter tile
            val files = "$FMC/api/files/${r.getString("collectionId")}/${r.getString("id")}"
            val url = if (icon.isEmpty() || icon.endsWith(".svg", ignoreCase = true)) null else "$files/$icon"
            val pkg = r.optString("package").takeIf { it.isNotEmpty() }?.let { "$files/$it" }
            val shots = r.optJSONArray("screenshots")?.let { a -> (0 until a.length()).map { "$files/${a.getString(it)}" } }.orEmpty()
            val l = Listing(r.getString("id"), r.getString("slug"), r.getString("name"), url, pkg, r.optString("summary"),
                r.optString("description"), r.optString("author"), r.optString("version"), r.optString("abi"),
                r.optString("source"), r.optInt("downloads"), shots, r.optString("device"), r.optString("created"), r.optString("updated"),
                resolveCatalog(r.getString("name"), r.getString("slug"), r.optString("summary"), r.optString("description")))
            all += l
        }
        val (figos, rest) = all.partition { it.figos }
        return (figos + rest).associateBy { it.name.lowercase() } + all.associateBy { it.slug.lowercase() }
    }
}

/** Grants, recomposing the caller when the service writes an ask or the user comes back from system settings. */
@Composable
fun liveGrants(): Grants {
    val context = LocalContext.current
    val grants = remember { Grants(context) }
    var tick by remember { mutableIntStateOf(0) }
    DisposableEffect(grants) {
        val l = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> tick++ }
        grants.prefs.registerOnSharedPreferenceChangeListener(l)
        onDispose { grants.prefs.unregisterOnSharedPreferenceChangeListener(l) }
    }
    LifecycleResumeEffect(Unit) { tick++; onPauseOrDispose {} }
    @Suppress("UNUSED_EXPRESSION") tick // read: a non-Unit composable recomposes its caller
    return grants
}

/** A watch app's icon, always a circle: its store icon, or its first letter in white on grey. */
@Composable
fun AppIcon(name: String, side: Dp = 40.dp) {
    val bitmap = rememberImage(StoreApps.listing(name)?.icon)
    // systemGray2 behind the letter, as on iOS; nothing behind a store icon
    Surface(Modifier.size(side), shape = CircleShape, color = if (bitmap == null) Color(0xFF8E8E93) else Color.Transparent,
        contentColor = Color.White) {
        Box(contentAlignment = Alignment.Center) {
            if (bitmap != null) Image(bitmap, null, Modifier.size(side), contentScale = ContentScale.Crop)
            else Text(name.take(1).uppercase(), fontSize = (side.value * 0.45f).sp, fontWeight = FontWeight.Bold)
        }
    }
}

/** A white symbol on a coloured circle, as Android's settings rows show them. */
@Composable
fun IconTile(icon: ImageVector, color: Color) = IconTile(rememberVectorPainter(icon), color)

@Composable
fun IconTile(painter: androidx.compose.ui.graphics.painter.Painter, color: Color) =
    Surface(Modifier.size(36.dp), shape = CircleShape, color = color, contentColor = Color.White) {
        Box(contentAlignment = Alignment.Center) { Icon(painter, null, Modifier.size(20.dp)) }
    }

/** A tappable row: leading tile, title (and a line under it), the count of unanswered asks, the chevron. */
@Composable
fun NavRow(title: String, detail: String? = null, count: Int = 0, onClick: () -> Unit,
           trailing: (@Composable () -> Unit)? = null, leading: @Composable () -> Unit) =
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        leading()
        Column(Modifier.weight(1f)) {
            Text(title)
            detail?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary) }
        }
        if (count > 0) CountPill { Text("$count") }
        trailing?.invoke()
        Text("›", color = Fmc.secondary)
    }

/** The order of the apps on the watch, as package names, kept on the phone per watch (prefs "app": "watch" the last
 *  one read, "order|<watch>" its names); the Installed list shows it. */
object AppOrder {
    private fun prefs(context: Context) = context.getSharedPreferences("app", 0)
    fun watch(context: Context, id: String?) {
        prefs(context).edit().putString("watch", id).apply()
        names = of(context)
    }

    fun of(context: Context): List<String> = prefs(context).let { p ->
        p.getString("order|${p.getString("watch", "")}", null)?.split("\n")?.filter { it.isNotEmpty() } ?: emptyList()
    }

    /** The saved order of the watch read last (empty before a read: the shipped loader's slot order). */
    @Volatile var names: List<String> = emptyList()
        private set
    /** Changed on the phone and not on the watch yet: sent on Done, again after a Busy on the next read. */
    @Volatile var unsent = false
        private set
    var sending by mutableStateOf(false)
        private set
    /** Why the last send didn't reach the watch. */
    var status by mutableStateOf<String?>(null)
        private set

    /** The loader package with this order in it (cmf-watch-sdk docs/app-order.md); as it is when it has no table.
     *  Every loader the phone installs goes through here, or an update would put the menu back in slot order. */
    fun patched(loader: ByteArray): ByteArray = runCatching { ordered(loader) }.getOrDefault(loader)

    /** A firmware with its own App Loader put it on the watch without the order: it goes again. */
    private fun lost(state: LoaderState?): Boolean {
        val pkg = FirmwareModel.check?.loaderPackage ?: return false
        return state?.orderLost(parseHeader(pkg) ?: return false, parseHeader(patched(pkg)) ?: return false) == true
    }

    /** As many names as the loader's table takes. */
    private fun ordered(loader: ByteArray) = setOrder(loader, names.take(orderCapacity(loader)))

    /** The saved order first, then the apps it doesn't name, as they came (by slot). */
    fun sorted(apps: List<WatchApp>, names: List<String>) =
        apps.sortedBy { a -> names.indexOf(a.name).let { if (it < 0) Int.MAX_VALUE else it } }

    fun set(context: Context, names: List<String>) {
        prefs(context).let { p -> p.edit().putString("order|${p.getString("watch", "")}", names.joinToString("\n")).apply() }
        this.names = names
        unsent = true
    }

    /** The order goes inside the loader: the store's loader with the table patched, installed to slot 0xFF. */
    suspend fun send(context: Context, model: AppModel) {
        if (!(unsent || lost(model.loader)) || sending || model.loader?.loader == null || model.loader?.figos == true || FirmwareModel.ownLoader) return
        sending = true
        try {
            if (FirmwareModel.check?.loaderPackage == null) FirmwareModel.refresh(model)
            val loader = FirmwareModel.check?.loaderPackage
                ?: return run { status = str(R.string.order_loader_missing) }
            kInstall(context, model, ordered(loader)) {}
            DevLog.log(context, "app order sent: ${names.joinToString()}")
            unsent = false
            status = null
            model.check()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: tools.fmc.companion.wire.InstallError.Busy) {
            // the menu holds the loader while it is open; tried again on the next read of the watch
            status = str(R.string.order_busy)
        } catch (_: tools.fmc.companion.wire.OrderError) {
            status = str(R.string.order_old_loader)
        } catch (e: Exception) {
            status = str(R.string.order_send_failed, e.message.toString())
        } finally {
            sending = false
        }
    }
}

@Composable
fun AppsScreen(model: AppModel, firmware: () -> Unit = {}, open: (String) -> Unit) {
    val context = LocalContext.current
    val grants = liveGrants()
    LaunchedEffect(Unit) { StoreApps.load() }
    // the list of installed apps is the watch's: read it here too, not only from Connect on the Watch tab
    // ponytail: only when Bluetooth is already allowed; the Watch tab's Connect asks for it
    LaunchedEffect(Unit) {
        val bt = listOf(android.Manifest.permission.BLUETOOTH_CONNECT, android.Manifest.permission.BLUETOOTH_SCAN)
            .all { androidx.core.content.ContextCompat.checkSelfPermission(context, it) == android.content.pm.PackageManager.PERMISSION_GRANTED }
        if (bt && model.phase == Phase.Idle) model.check()
    }
    // saveable: an app page replaces this screen in the nav, and Back must come to the same Store/Installed tab
    var showAll by rememberSaveable { mutableStateOf(AppsDemo.store) }
    var editing by remember { mutableStateOf(false) }
    // kept like the tab: Back from an app comes to the same search and filter
    var query by rememberSaveable { mutableStateOf("") }
    var filter by rememberSaveable(stateSaver = StoreFilter.Saver) { mutableStateOf(StoreFilter()) }
    var deleting by remember { mutableStateOf<AppRemoval?>(null) }
    var order by remember { mutableStateOf(AppOrder.of(context)) }
    val scope = rememberCoroutineScope()
    val askOs = rememberAskOs()
    val connect = withBluetooth { model.check() }
    // Installed is the watch's list: nothing until it is read, not the apps that only asked for something
    val loader = model.listedLoader
    val all = if (showAll) WatchApp.store(loader, grants) else if (loader == null) emptyList() else WatchApp.all(loader, grants).filter { it.slot != null }
    val apps = all.filter { it.matches(query) }
    // which of the installed apps have a settings page: their rows get the gear
    val installed = WatchApp.all(loader, grants).filter { it.slot != null }.map { it.name }
    LaunchedEffect(StoreApps.loaded, StoreApps.bundled.storePageNames(installed)) {
        if (StoreApps.loaded) installed.forEach { launch { StoreApps.loadSettingsPage(it) } }
    }
    // first load: placeholder rows; a refresh keeps the rows it has
    val loading = all.isEmpty() && if (showAll) !StoreApps.loaded else model.isChecking
    val on = AppOrder.sorted(apps.filter { it.slot != null }, order)
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let { scope.launch { AppUpdates.installFile(context, model, it) } }
    }
    var preview by remember { mutableStateOf<String?>(null) }
    val previewFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let {
            scope.launch {
                preview = AppUpdates.readFile(context, it)?.let { data -> runCatching { appBundle(data).html }.getOrNull() }
                if (preview == null) AppUpdates.error = AppUpdates.Failure(str(R.string.preview_settings), str(R.string.no_settings_page))
            }
        }
    }
    preview?.let {
        androidx.activity.compose.BackHandler { preview = null }
        return SettingsPageScreen("", it, { preview = null }, preview = true)
    }
    InstallErrorDialog(model)
    deleting?.let { target ->
        DeleteDialog(target.app, { deleting = null }) { scope.launch { AppUpdates.remove(context, model, target) } }
    }
    Column {
        Bar(stringResource(R.string.apps)) {
            // a .wp2app from the phone's files, for app developers: no store, no computer link to the watch
            val file = AppUpdates.fromFile
            val busy = model.isChecking || model.installing || file != null || AppUpdates.progress.isNotEmpty() || AppUpdates.queued.isNotEmpty()
            if (file != null) CircularProgressIndicator({ (AppUpdates.progress[file] ?: 0.0).toFloat() },
                Modifier.padding(12.dp).size(22.dp), strokeWidth = 2.dp)
            else if (!showAll && !editing) Box {
                var menu by remember { mutableStateOf(false) }
                IconButton({ menu = true }) { Icon(Icons.Default.Add, stringResource(R.string.install_from_file)) }
                DropdownMenu(menu, { menu = false }) {
                    if (loader != null) DropdownMenuItem({ Text(stringResource(R.string.install_from_file)) },
                        { menu = false; pick.launch(arrayOf("*/*")) })
                    if (loader == null) StoreApps.bundled.names.forEach { name ->
                        DropdownMenuItem({ Text(name) }, { menu = false; open("settings:$name") },
                            leadingIcon = { Icon(Icons.Default.Settings, stringResource(R.string.settings)) })
                    }
                    DropdownMenuItem({ Text(stringResource(R.string.preview_settings)) },
                        { menu = false; previewFile.launch(arrayOf("*/*")) })
                }
            }
            if (!showAll && !editing && loader != null) IconButton(connect, enabled = !busy) {
                if (model.isChecking) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else Icon(Icons.Default.Refresh, stringResource(R.string.sync_from_watch))
            }
            if (!showAll && all.size > 1 && loader?.figos != true) TextButton({
                if (editing) scope.launch { AppOrder.send(context, model) }
                editing = !editing
            }) { Text(if (editing) stringResource(R.string.done) else stringResource(R.string.edit)) }
        }
        val listState = rememberLazyListState()
        val itemHeights = rememberSaveable(
            saver = androidx.compose.runtime.saveable.Saver(
                save = { map -> IntArray(map.size * 2).also { arr -> var j = 0; map.forEach { (k, v) -> arr[j++] = k; arr[j++] = v } } },
                restore = { arr -> mutableStateMapOf<Int, Int>().apply { for (j in arr.indices step 2) put(arr[j], arr[j + 1]) } },
            )
        ) { mutableStateMapOf<Int, Int>() }
        LaunchedEffect(listState) {
            snapshotFlow { listState.layoutInfo.visibleItemsInfo.map { it.index to it.size } }
                .collect { visible -> visible.forEach { (i, size) -> itemHeights[i] = size } }
        }
        val showBackToTop by remember {
            derivedStateOf {
                val info = listState.layoutInfo
                val half = info.viewportSize.height / 2
                if (!showAll || half <= 0) return@derivedStateOf false
                val avg = if (info.visibleItemsInfo.isEmpty()) 0 else info.visibleItemsInfo.sumOf { it.size } / info.visibleItemsInfo.size
                var scrolled = listState.firstVisibleItemScrollOffset
                for (i in 0 until listState.firstVisibleItemIndex) {
                    scrolled += itemHeights[i] ?: avg
                }
                scrolled > half
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
        LazyColumn(state = listState, modifier = Modifier.fillMaxSize()) {
            item {
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                    listOf(stringResource(R.string.installed), stringResource(R.string.tab_store)).forEachIndexed { i, label ->
                        SegmentedButton(showAll == (i == 1), { showAll = i == 1; editing = false },
                            SegmentedButtonDefaults.itemShape(i, 2)) { Text(label) }
                    }
                }
            }
            if (!editing && (showAll || all.size > 3)) item {
                androidx.compose.material3.OutlinedTextField(query, { query = it },
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), singleLine = true,
                    placeholder = { Text(stringResource(if (showAll) R.string.search_store else R.string.search_apps)) },
                    leadingIcon = { Icon(Icons.Default.Search, null) },
                    trailingIcon = if (query.isEmpty()) null else {{ IconButton({ query = "" }) { Icon(Icons.Default.Clear, stringResource(R.string.cancel)) } }},
                    shape = androidx.compose.foundation.shape.RoundedCornerShape(50))
            }
            if (!showAll && !editing && query.isBlank()) item { AppsHero(model, loader, all, firmware, connect) }
            // what the apps asked for and nobody answered yet: Allow / Don't Allow right here
            val asks = grants.asks(model)
            if (!showAll && !editing && asks.isNotEmpty()) item("asks") {
                Section(stringResource(R.string.waiting_answer), stringResource(R.string.requests_footer)) {
                    asks.forEachIndexed { i, (pkg, cap) ->
                        if (i > 0) HorizontalDivider()
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            AppIcon(pkg)
                            Text(askTitle(context, StoreApps.listing(pkg)?.name ?: pkg, cap, false), Modifier.weight(1f), fontWeight = FontWeight.Medium)
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
                            androidx.compose.material3.OutlinedButton({ grants.set(pkg, cap, false) }) { Text(stringResource(R.string.dont_allow)) }
                            androidx.compose.material3.Button({ grants.set(pkg, cap, true); askOs(cap) }) { Text(stringResource(R.string.allow)) }
                        }
                    }
                }
            }
            fun group(title: String, list: List<WatchApp>, footer: String? = null) = item(title) {
                Section(title, footer) {
                    list.forEachIndexed { i, app ->
                        if (i > 0) HorizontalDivider()
                        NavRow(app.title, app.detail, grants.pendingCount(app.name), { open(app.name) },
                            trailing = {
                                if (app.update != null) GetButton(model, app)
                                if (StoreApps.settingsPage(app.name) != null) IconButton({ open("settings:${app.name}") }) {
                                    Icon(Icons.Default.Settings, stringResource(R.string.settings), tint = Fmc.secondary)
                                }
                            }) { AppIcon(app.name) }
                    }
                }
            }
            val (updates, current) = on.partition { it.update != null }
            if (showAll) { if (all.isNotEmpty()) storeHome(model, all, query, filter, { filter = it }, open) }
            else {
                // one list while editing: the order is of every app on the watch
                if (editing) item("order") {
                    Section(stringResource(R.string.on_the_watch), stringResource(R.string.order_footer)) {
                        on.forEachIndexed { i, app ->
                            if (i > 0) HorizontalDivider()
                            fun move(to: Int) {
                                val names = on.map { it.name }.toMutableList().apply { add(to, removeAt(i)) }
                                order = names
                                AppOrder.set(context, names)
                            }
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                AppIcon(app.name)
                                Text(app.title, Modifier.weight(1f))
                                IconButton({ deleting = AppRemoval(app, loader) }) {
                                    Icon(Icons.Default.Delete, stringResource(R.string.delete), tint = Fmc.danger)
                                }
                                IconButton({ move(i - 1) }, enabled = i > 0) {
                                    Icon(Icons.Default.KeyboardArrowUp, stringResource(R.string.move_up, app.title))
                                }
                                IconButton({ move(i + 1) }, enabled = i < on.size - 1) {
                                    Icon(Icons.Default.KeyboardArrowDown, stringResource(R.string.move_down, app.title))
                                }
                            }
                        }
                    }
                } else if (updates.isNotEmpty()) group(str(R.string.updates), updates, str(R.string.updates_footer))
                if (!editing && current.isNotEmpty()) group(str(R.string.on_the_watch), current,
                    if (AppOrder.sending) str(R.string.sending_order) else AppOrder.status)
            }
            if (loading) item {
                Section {
                    repeat(6) { i ->
                        if (i > 0) HorizontalDivider()
                        Row(Modifier.padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            val tone = Fmc.secondary.copy(alpha = 0.15f)
                            Box(Modifier.size(40.dp).clip(CircleShape).background(tone))
                            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Box(Modifier.width(140.dp).height(14.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(4.dp)).background(tone))
                                Box(Modifier.width(100.dp).height(10.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(4.dp)).background(tone))
                            }
                        }
                    }
                }
            } else if (if (showAll) all.isEmpty() else apps.isEmpty() && query.isNotBlank()) item {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.no_apps), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                    Text(if (showAll) stringResource(R.string.store_load_failed) else stringResource(R.string.no_results, query.trim()), color = Fmc.secondary, textAlign = TextAlign.Center)
                }
            }
        }
        androidx.compose.animation.AnimatedVisibility(
            visible = showBackToTop,
            enter = fadeIn() + scaleIn(),
            exit = fadeOut() + scaleOut(),
            modifier = Modifier.align(Alignment.BottomEnd).zIndex(1f).padding(end = 20.dp, bottom = 16.dp),
        ) {
            SmallFloatingActionButton(
                onClick = { scope.launch { listState.animateScrollToItem(0) } },
                modifier = Modifier.size(48.dp),
                shape = CircleShape,
                containerColor = MaterialTheme.colorScheme.surfaceVariant,
                contentColor = MaterialTheme.colorScheme.primary,
            ) {
                Icon(Icons.Default.KeyboardArrowUp, stringResource(R.string.back_to_top), Modifier.size(28.dp))
            }
        }
        }
    }
}

/** The top of Installed, as on the Firmware page: the watch with its apps on the screen, the slots, what to do next. */
@Composable
private fun AppsHero(model: AppModel, loader: LoaderState?, apps: List<WatchApp>, firmware: () -> Unit, connect: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val stock = model.phase is Phase.Checked && loader == null
    val checking = model.isChecking && loader == null
    val updates = apps.filter { it.update != null }
    val title = when {
        checking -> stringResource(R.string.apps_connecting)
        stock -> stringResource(R.string.fw_hero_stock)
        loader == null -> stringResource(R.string.status_not_connected)
        apps.isEmpty() -> stringResource(R.string.apps_none_yet)
        updates.isNotEmpty() -> pluralStringResource(R.plurals.apps_updates, updates.size, updates.size)
        else -> pluralStringResource(R.plurals.apps_on_watch, apps.size, apps.size)
    }
    val free = loader?.let { it.slots - it.apps.size }
    // figOS: no slots, and its list comes from figOS itself
    val figos = loader?.figos == true
    val subtitle = when {
        checking -> null
        stock -> stringResource(R.string.fw_hero_stock_detail)
        model.phase is Phase.Failed && loader == null -> (model.phase as Phase.Failed).message
        loader == null -> stringResource(R.string.apps_connect_detail)
        figos && loader.figosApps == null -> stringResource(R.string.figos_list_failed)
        apps.isEmpty() -> stringResource(R.string.apps_find_in_store)
        figos -> stringResource(R.string.figos_running)
        free == 0 -> stringResource(R.string.apps_slots_full, loader.slots)
        else -> stringResource(R.string.apps_slots_free, free!!, loader.slots)
    }
    Column(Modifier.fillMaxWidth().padding(start = 24.dp, end = 24.dp, top = 64.dp, bottom = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        WatchFrame(96.dp) {
            Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
                when {
                    checking -> CircularProgressIndicator(Modifier.size(40.dp), color = Color.White, strokeWidth = 4.dp)
                    loader != null && apps.isNotEmpty() -> {
                        // the Apps menu: 2-3-2 rows fill the round screen
                        val icons = AppOrder.sorted(apps, AppOrder.names).take(7).map { it.name }
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            listOf(0 until 2, 2 until 5, 5 until 7).map { r -> r.filter { it < icons.size } }.filter { it.isNotEmpty() }.forEach { r ->
                                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) { r.forEach { AppIcon(icons[it], 22.dp) } }
                            }
                        }
                    }
                    stock -> Icon(Icons.Default.KeyboardArrowDown, null, Modifier.size(44.dp), tint = Color(0xFFFFC700))
                    else -> Icon(if (loader != null) Icons.Default.Add else Icons.Default.Close, null, Modifier.size(40.dp),
                        tint = Color.White.copy(alpha = 0.6f))
                }
            }
        }
        Spacer(Modifier.height(48.dp))
        Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        subtitle?.let { Text(it, Modifier.padding(top = 4.dp), color = Fmc.secondary, textAlign = TextAlign.Center) }
        loader?.takeIf { !figos }?.let { l ->
            // one tick a slot: taken in the accent, free ones faint; past 32 slots one bar filled by the share taken
            if (l.slots > 32) {
                Box(Modifier.widthIn(max = 260.dp).fillMaxWidth().padding(top = 12.dp).height(6.dp).clip(CircleShape)
                    .background(Fmc.secondary.copy(alpha = 0.2f))) {
                    Box(Modifier.fillMaxWidth(l.apps.size.coerceAtMost(l.slots) / l.slots.toFloat()).fillMaxHeight()
                        .clip(CircleShape).background(MaterialTheme.colorScheme.primary))
                }
            } else {
                Row(Modifier.widthIn(max = 260.dp).fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                    repeat(l.slots) { i ->
                        Box(Modifier.weight(1f).height(6.dp).clip(CircleShape)
                            .background(if (i < l.apps.size) MaterialTheme.colorScheme.primary else Fmc.secondary.copy(alpha = 0.2f)))
                    }
                }
            }
        }
        Box(Modifier.padding(top = 16.dp)) {
            when {
                stock -> PrimaryButton(stringResource(R.string.open_firmware), onClick = firmware)
                (loader == null || figos && loader.figosApps == null) && !checking ->
                    PrimaryButton(stringResource(R.string.connect), onClick = connect)
                updates.size > 1 -> PrimaryButton(stringResource(R.string.update_all, updates.size),
                    enabled = AppUpdates.queued.isEmpty() && AppUpdates.progress.isEmpty()) {
                    scope.launch { AppUpdates.updateAll(context, model, updates.map { it.name }) }
                }
            }
        }
    }
}

/** Allow on a cap also asks for the Android permission it needs, or opens the listener settings for notifications. */
@Composable
fun rememberAskOs(): (String) -> Unit {
    val context = LocalContext.current
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        RpcService.start(context) // location adds its foreground service type
    }
    return { cap ->
        if (!osAllows(context, cap)) {
            osPermission(cap)?.let { ask.launch(it) }
                ?: if (cap == "notifications" || cap == "media") context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                    .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                        ComponentName(context, NotificationWatcher::class.java).flattenToString())) else Unit
        }
    }
}

@Composable
fun AppScreen(model: AppModel, value: String, open: (String) -> Unit, back: () -> Unit) {
    // "headers:<name>|<host>": the headers the app's requests to that host carry
    if (value.startsWith("headers:")) {
        val (pkg, host) = value.removePrefix("headers:").split("|", limit = 2)
        return HeadersScreen(pkg, host, back)
    }
    // "settings:<name>": the app's own settings page
    if (value.startsWith("settings:")) return value.removePrefix("settings:").let {
        val local = StoreApps.bundled.html(it)
        SettingsPageScreen(it, local ?: StoreApps.settingsPage(it).orEmpty(), back, bundled = local != null)
    }
    // Per-app transcription settings live outside the store routes.
    if (value.startsWith("hostedkey:")) return SpeechSettingsScreen(value.removePrefix("hostedkey:"), back)
    // "store:<name>" from All: the store page; a bare name: the app's settings (permissions, Update, Delete)
    val store = value.startsWith("store:")
    val name = value.removePrefix("store:")
    val context = LocalContext.current
    val grants = liveGrants()
    LaunchedEffect(name, StoreApps.bundled.html(name) == null) {
        StoreApps.load()
        if (!store) StoreApps.loadSettingsPage(name)
    }
    var resetting by remember { mutableStateOf(false) }
    val askOs = rememberAskOs()
    fun openSettings() = context.startActivity(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))

    InstallErrorDialog(model)
    val loader = model.listedLoader
    val app = WatchApp.all(loader, grants).firstOrNull { it.name == name } ?: WatchApp(name)
    val listing = StoreApps.listing(name)
    val requested = grants.caps(name)
    val caps = requested.filterNot { it == "hosted" }
    val allowed = grants.of(name)
    val offInOs = caps.filter { allowed[it] == true && !osAllows(context, it) }
    Column {
        Bar(app.title, back) {
            listing?.takeIf { store }?.let { l ->
                IconButton({ context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(l.page))) }) {
                    Icon(painterResource(R.drawable.ic_open_in_new), stringResource(R.string.open_on_fmc))
                }
            }
        }
        LazyColumn {
            if (store && listing != null) {
            // the App Store's header: icon, name, summary, the button
            item {
                Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    AppIcon(name, 108.dp)
                    Column(Modifier.weight(1f).heightIn(min = 108.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(app.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, maxLines = 2)
                        if (!listing?.summary.isNullOrEmpty()) Text(listing!!.summary, color = Fmc.secondary,
                            style = MaterialTheme.typography.bodyMedium, maxLines = 3)
                        androidx.compose.foundation.layout.Spacer(Modifier.weight(1f))
                        if (listing != null || app.slot != null) GetButton(model, app, large = true)
                    }
                }
            }
                item { Column { InfoStrip(app, listing) } }
                if (listing.screenshots.isNotEmpty()) item {
                    androidx.compose.foundation.lazy.LazyRow(contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(listing.screenshots.size) { i ->
                            val img = rememberImage(listing.screenshots[i])
                            Box(Modifier.size(180.dp).clip(CircleShape).background(Fmc.secondary.copy(alpha = 0.15f))) {
                                img?.let { Image(it, null, Modifier.size(180.dp), contentScale = ContentScale.Crop) }
                            }
                        }
                    }
                }
                if (listing.description.isNotEmpty()) item {
                    Section(stringResource(R.string.description)) { SelectionContainer { com.mikepenz.markdown.m3.Markdown(listing.description) } }
                }
                item {
                    Section(stringResource(R.string.information)) {
                        val rows = buildList {
                            add(stringResource(R.string.category) to categoryTitle(listing.catalog.category))
                            add(stringResource(R.string.companion) to companionTitle(listing.catalog.companion))
                            if (listing.author.isNotEmpty()) add(stringResource(R.string.app_developer) to listing.author)
                            if (listing.version.isNotEmpty()) add(stringResource(R.string.version) to listing.version)
                            app.header?.let { h -> add(stringResource(R.string.on_the_watch) to
                                if (app.figos) versionText(h.version) else stringResource(R.string.slot_value, versionText(h.version), app.slot ?: 0)) }
                            if (listing.figos) add(stringResource(R.string.requirements) to stringResource(R.string.needs_figos))
                            else if (listing.abi.isNotEmpty()) add(stringResource(R.string.loader_abi) to listing.abi)
                        }
                        rows.forEachIndexed { i, (k, v) ->
                            if (i > 0) HorizontalDivider()
                            Row { Text(k, Modifier.weight(1f)); Text(v, color = Fmc.secondary) }
                        }
                        listing.catalog.companionUrl?.let { url ->
                            HorizontalDivider()
                            Row(Modifier.fillMaxWidth().clickable { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) },
                                verticalAlignment = Alignment.CenterVertically) {
                                Text(stringResource(R.string.get_companion), Modifier.weight(1f))
                                Icon(painterResource(R.drawable.ic_open_in_new), null, tint = Fmc.secondary)
                            }
                        }
                        if (listing.source.isNotEmpty()) {
                            if (rows.isNotEmpty()) HorizontalDivider()
                            Row(Modifier.fillMaxWidth().clickable {
                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(listing.source)))
                            }, verticalAlignment = Alignment.CenterVertically) {
                                Text(stringResource(R.string.source_code), Modifier.weight(1f))
                                Icon(painterResource(R.drawable.ic_open_in_new), null, tint = Fmc.secondary)
                            }
                        }
                    }
                }
            } else {
            item {
                val scope = rememberCoroutineScope()
                Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    AppIcon(name, 72.dp)
                    Text(app.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    Text(app.detail, color = Fmc.secondary)
                    app.update?.let { new ->
                        Box(Modifier.padding(top = 8.dp)) {
                            AppUpdates.progress[name]?.let { p -> LinearProgressIndicator({ p.toFloat() }, Modifier.fillMaxWidth().padding(vertical = 20.dp)) }
                                ?: PrimaryButton(stringResource(R.string.update_to, versionText(new.version))) {
                                    scope.launch { AppUpdates.update(context, model, name) }
                                }
                        }
                    }
                }
            }
            if (listing != null) item {
                Section { Text(stringResource(R.string.view_in_store), Modifier.fillMaxWidth().clickable { open("store:$name") }) }
            }
            if (StoreApps.settingsPage(name) != null) item {
                Section { Text(stringResource(R.string.settings), Modifier.fillMaxWidth().clickable { open("settings:$name") }) }
            }
            item {
                // background jobs: the app's own refreshes, each with a switch
                var jobs by remember { mutableStateOf(Jobs(context).of(name)) }
                if (jobs.isNotEmpty()) Section(stringResource(R.string.background_refresh),
                    footer = stringResource(R.string.background_refresh_footer, app.title)) {
                    jobs.forEachIndexed { i, j ->
                        if (i > 0) HorizontalDivider()
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(jobLabel(j), Modifier.weight(1f))
                            Switch(j.on, { on -> Jobs(context).setOn(name, j.id, on); jobs = Jobs(context).of(name) })
                        }
                    }
                }
            }
            if ("documents" in caps) item { Section { DocumentFolderSection(name) } }
            if (caps.isEmpty()) item {
                Section { Text(stringResource(R.string.asked_nothing, app.title), color = Fmc.secondary) }
            } else {
                item {
                    Section(stringResource(R.string.allow_access, app.title),
                        footer = (if (offInOs.isEmpty()) "" else stringResource(R.string.some_off_in_settings) + "\n\n") + stringResource(R.string.nearby_warning)) {
                        caps.forEachIndexed { i, cap ->
                            if (i > 0) HorizontalDivider()
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                CapTile(cap)
                                Column(Modifier.weight(1f)) {
                                    Text(capTitle(cap))
                                    when {
                                        grants.isPending(name, cap) -> Text(stringResource(R.string.waiting_answer),
                                            style = MaterialTheme.typography.bodyMedium, color = Fmc.warning)
                                        cap in offInOs -> Text(stringResource(R.string.off_in_settings),
                                            Modifier.clickable { askOs(cap) }, style = MaterialTheme.typography.bodyMedium,
                                            color = Fmc.warning)
                                    }
                                }
                                Switch(allowed[cap] == true, { on ->
                                    grants.set(name, cap, on)
                                    if (on) askOs(cap)
                                })
                            }
                            if (cap.startsWith("http:")) {
                                val host = cap.removePrefix("http:")
                                val n = grants.headers(name, host).size
                                Row(Modifier.fillMaxWidth().padding(start = 50.dp).clickable { open("headers:$name|$host") },
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Text(stringResource(R.string.headers), Modifier.weight(1f))
                                    Text(if (n == 0) stringResource(R.string.none) else "$n", color = Fmc.secondary)
                                    Text("  ›", color = Fmc.secondary)
                                }
                            }
                            if (cap == "transcription" && allowed[cap] == true) {
                                val active = allowed["hosted"] == true && grants.endpoint(name) != null
                                val status = when {
                                    !active -> R.string.speech_offline
                                    grants.transcribePriority(name) == TranscribePriority.HOSTED_FIRST -> R.string.transcribe_hosted_first
                                    else -> R.string.transcribe_system_first
                                }
                                Row(Modifier.fillMaxWidth().clickable { open("hostedkey:$name") }
                                    .padding(start = 50.dp).heightIn(min = 48.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Text(stringResource(R.string.hosted_key), Modifier.weight(1f))
                                    Text(stringResource(status), color = Fmc.secondary)
                                    Text("  ›", color = Fmc.secondary)
                                }
                            }
                        }
                        if ("calendar" in caps || "notifications" in caps) {
                            HorizontalDivider()
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                IconTile(Icons.Default.Email, Color(0xFF757575))
                                Column(Modifier.weight(1f)) {
                                    Text(stringResource(R.string.show_text))
                                    Text(stringResource(R.string.show_text_detail), style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
                                }
                                Switch(grants.showText(name), { grants.setShowText(name, it) })
                            }
                        }
                        if (offInOs.isNotEmpty()) {
                            HorizontalDivider()
                            Text(stringResource(R.string.open_app_settings), Modifier.fillMaxWidth().clickable { openSettings() })
                        }
                    }
                }
                item {
                    Section(footer = stringResource(R.string.asks_again, app.title)) {
                        Text(stringResource(R.string.reset_permissions), Modifier.fillMaxWidth().clickable { resetting = true }, color = Fmc.danger)
                    }
                }
            }
            app.slot?.let { slot ->
                item {
                    Section(stringResource(R.string.information)) {
                        val rows = listOfNotNull(stringResource(R.string.version) to versionText(app.header?.version ?: 0),
                            listing?.author?.takeIf { it.isNotEmpty() }?.let { stringResource(R.string.app_developer) to it },
                            (stringResource(R.string.slot) to "$slot").takeIf { !app.figos })
                        rows.forEachIndexed { i, (k, v) ->
                            if (i > 0) HorizontalDivider()
                            Row { Text(k, Modifier.weight(1f)); Text(v, color = Fmc.secondary) }
                        }
                    }
                }
                // last: the one thing here that can't be undone
                item {
                    var deleting by remember { mutableStateOf<AppRemoval?>(null) }
                    val scope = rememberCoroutineScope()
                    Section(footer = stringResource(R.string.delete_app_footer, app.title)) {
                        Text(stringResource(R.string.delete_from_watch), Modifier.fillMaxWidth().clickable(enabled = name !in AppUpdates.progress) { deleting = AppRemoval(app, loader) },
                            color = Fmc.danger)
                    }
                    deleting?.let { target ->
                        DeleteDialog(target.app, { deleting = null }) { scope.launch { AppUpdates.remove(context, model, target) } }
                    }
                }
            }
            }
        }
    }
    if (resetting) AlertDialog(
        onDismissRequest = { resetting = false },
        title = { Text(stringResource(R.string.reset_permissions_title, name)) },
        text = { Text(stringResource(R.string.asks_again, app.title)) },
        confirmButton = { TextButton({ resetting = false; grants.reset(name) }) { Text(stringResource(R.string.reset), color = Fmc.danger) } },
        dismissButton = { TextButton({ resetting = false }) { Text(stringResource(R.string.cancel)) } },
    )
}

fun capTitle(cap: String) = when (cap) {
    "calendar" -> str(R.string.cap_calendar)
    "location" -> str(R.string.cap_location)
    "weather" -> str(R.string.cap_weather)
    "notifications" -> str(R.string.cap_notifications)
    "notify" -> str(R.string.cap_notify)
    "media" -> str(R.string.cap_media)
    "transcription" -> str(R.string.cap_transcription)
    "hosted" -> str(R.string.cap_hosted)
    "documents" -> str(R.string.cap_documents)
    else -> cap.removePrefix("http:")
}

@Composable
private fun CapTile(cap: String) = when (cap) {
    "calendar" -> IconTile(Icons.Default.DateRange, Color(0xFFE53935))
    "location" -> IconTile(Icons.Default.LocationOn, Color(0xFF1E88E5))
    "weather" -> IconTile(painterResource(R.drawable.ic_cloud), Color(0xFF00ACC1))
    "notifications" -> IconTile(Icons.Default.Notifications, Color(0xFFE53935))
    "notify" -> IconTile(Icons.Default.Notifications, Color(0xFFFB8C00))
    "media" -> IconTile(Icons.Default.PlayArrow, Color(0xFFD81B60))
    "transcription", "hosted" -> IconTile(Icons.Default.Call, Color(0xFF8E24AA))
    "documents" -> IconTile(Icons.Default.Edit, Color(0xFF546E7A))
    else -> IconTile(painterResource(R.drawable.ic_public), Color(0xFF757575))
}

/** Store installs and updates: the package over K into the app's own slot, else the first free one. */
object AppUpdates {
    /** name → 0…1 while installing */
    val progress = androidx.compose.runtime.mutableStateMapOf<String, Double>()
    /** What went wrong, as the dialog says it; [retry]: the store app Try again installs again. */
    class Failure(val title: String, val message: String, val retry: String? = null)
    var error by mutableStateOf<Failure?>(null)
    /** Update All under way: the apps still to go. */
    val queued = androidx.compose.runtime.mutableStateListOf<String>()

    /** The package name of the .wp2app being installed from a file, for the Apps bar's progress. */
    var fromFile by mutableStateOf<String?>(null)

    suspend fun update(context: Context, model: AppModel, name: String) {
        val listing = StoreApps.listing(name)?.takeIf { it.pkg != null } ?: return
        install(context, model, name, listing.name, listing.slug) { download(listing.download) }
    }

    /** One after another: replies carry no request id, so installs can't overlap. Stops at the first failure. */
    suspend fun updateAll(context: Context, model: AppModel, names: List<String>) {
        if (queued.isNotEmpty()) return
        queued.addAll(names)
        try {
            for (name in names) {
                update(context, model, name)
                queued.remove(name)
                if (error != null) return
            }
        } finally { queued.clear() }
    }

    // 128 KiB image, relocations, 16 icons and a 256 KiB page fit well within 1 MiB.
    internal fun readPackage(input: java.io.InputStream): ByteArray? {
        val limit = 1 shl 20
        return readUpTo(input, limit + 1).takeIf { it.size <= limit }
    }

    suspend fun readFile(context: Context, uri: Uri) = withContext(Dispatchers.IO) {
        runCatching { context.contentResolver.openInputStream(uri)?.use(::readPackage) }.getOrNull()
    }

    /** A .wp2app picked on the phone (a cmf-watch-sdk build, say): installs as a store package does, into its own
     *  slot else the first free one; a loader package goes to slot 0xFF. */
    suspend fun installFile(context: Context, model: AppModel, uri: Uri) {
        val pkg = readFile(context, uri)
        val name = pkg?.let { parseHeader(it) }?.name ?: run { error = Failure(str(R.string.not_a_watch_app), str(R.string.not_a_package)); return }
        fromFile = name
        try { install(context, model, name, name, null) { pkg } } finally { fromFile = null }
    }

    private suspend fun install(context: Context, model: AppModel, name: String, title: String, slug: String?, fetch: suspend () -> ByteArray) {
        if (name in progress) return
        progress[name] = 0.0
        val failed = str(R.string.couldnt_install_app, title)
        val retry = slug?.let { name }
        try {
            // Get before the watch was read (from the Store, say): connect first, as Connect on the Watch tab does
            if (model.loader == null) model.check().join()
            val wasm = slug?.let { StoreApps.listing(it)?.figos } == true
            if (model.loader == null) {
                error = if (model.phase is Phase.Checked) Failure(failed, str(if (wasm) R.string.needs_figos_install else R.string.apps_need_patched_install))
                    else Failure(failed, str(R.string.connect_failed_install), retry)
                return
            }
            val watchId = checkNotNull(model.loader?.watchId) { str(R.string.apps_changed) }
            val figos = model.loader?.figos == true
            if (slug != null && wasm != figos) { error = Failure(failed, str(if (figos) R.string.figos_only else R.string.needs_figos_install)); return }
            val (pkg, html) = appBundle(fetch())
            val header = parseHeader(pkg)
            // said in words before the watch refuses it: figOS takes figOS apps only, and only figOS takes them
            if (figos != (header?.kind == KIND_WASM)) {
                error = Failure(failed, str(if (figos) R.string.figos_only else R.string.needs_figos_install)); return
            }
            // as wp2apps install and the loader: an app for another watch only doesn't go on this one
            if (!figos && lastWatchDevice !in packageDevices(pkg)) { error = Failure(failed, str(R.string.app_other_watch, title)); return }
            if (figos) figosInstall(context, model, pkg, header!!.name) { progress[name] = it }
            else {
                withWatchSession(context, model) { session, connected ->
                    check(connected == watchId) { str(R.string.apps_changed) }
                    tools.fmc.companion.wire.install(session, pkg) { progress[name] = it }
                }
                if (header?.kind == 0) StoreApps.pages.forWatch(watchId).replace(header.name, html, header)
            }
            DevLog.log(context, "$name installed")
            slug?.let { Analytics.track("app_installed", mapOf("app" to it)) }
            model.check()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: tools.fmc.companion.wire.InstallError.Busy) {
            error = Failure(failed, str(R.string.app_busy, title), retry)
        } catch (_: tools.fmc.companion.wire.InstallError.TooBig) {
            error = Failure(failed, str(R.string.figos_too_big))
        } catch (e: FigosError) {
            error = Failure(failed, str(R.string.figos_refused, e.message.toString()), retry)
        } catch (e: tools.fmc.companion.wire.InstallError.NoFreeSlot) {
            error = Failure(failed, appContext.resources.getQuantityString(R.plurals.no_free_slot, e.slots, e.slots) + " " +
                str(R.string.delete_to_make_room))
        } catch (e: Exception) {
            error = Failure(failed, e.message.toString(), retry)
        } finally {
            progress.remove(name)
        }
    }

    suspend fun remove(context: Context, model: AppModel, target: AppRemoval) {
        val name = target.app.name
        val slot = target.app.slot ?: return
        if (name in progress) return
        val title = StoreApps.listing(name)?.name ?: name
        progress[name] = 0.0
        try {
            withWatchSession(context, model) { session, watchId ->
                check(watchId != null && watchId == target.loader?.watchId) { str(R.string.apps_changed) }
                val state = readLoader(session)
                val current = if (state?.figos == true && target.app.figos) {
                    session.ping()
                    state.copy(figosApps = figosList(session))
                } else state
                check(target.loader?.matchesRemoval(watchId, current, slot, name) == true) { str(R.string.apps_changed) }
                if (target.app.figos) figosRemove(session, name)
                else tools.fmc.companion.wire.remove(session, slot)
            }
            DevLog.log(context, "$name removed from slot $slot")
            Analytics.track("app_removed", mapOf("app" to name))
            // as phones do on uninstall: a reinstall asks again
            target.loader?.watchId?.let { StoreApps.pages.forWatch(it).replace(name, null) }
            Grants(context).reset(name)
            appStorage(context).clear(name) // its data on the phone goes with it; Reset permissions keeps it
            model.check()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: FigosError) {
            error = Failure(str(R.string.couldnt_delete_app, title), str(R.string.figos_refused, e.message.toString()))
        } catch (_: tools.fmc.companion.wire.InstallError.Busy) {
            // the stub answers BUSY to removing a page's app even behind the face (cmf-watch-sdk docs/app-guide.md)
            error = Failure(str(R.string.couldnt_delete_app, title), str(R.string.app_running, title))
        } catch (e: Exception) {
            error = Failure(str(R.string.couldnt_delete_app, title), e.message.toString())
        } finally {
            progress.remove(name)
        }
    }
}

/** Keep the row and the watch that supplied it together through refreshes. */
class AppRemoval(val app: WatchApp, val loader: LoaderState?)

@Composable
fun DeleteDialog(app: WatchApp, dismiss: () -> Unit, delete: () -> Unit) = AlertDialog(onDismissRequest = dismiss,
    title = { Text(stringResource(R.string.delete_app_title, app.title)) }, text = { Text(stringResource(R.string.delete_app_text)) },
    confirmButton = { TextButton({ dismiss(); delete() }) { Text(stringResource(R.string.delete), color = Fmc.danger) } },
    dismissButton = { TextButton(dismiss) { Text(stringResource(R.string.cancel)) } })

/** The App Store's button: Get, Update or Installed, and the progress while it installs; failures show as a dialog. */
@Composable
fun GetButton(model: AppModel, app: WatchApp, large: Boolean = false) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    // queued by Update All: an empty bar till its turn
    val p = AppUpdates.progress[app.name] ?: if (app.name in AppUpdates.queued) 0.0 else null
    val width = if (large) 84.dp else 72.dp
    when {
        p != null -> LinearProgressIndicator({ p.toFloat() }, Modifier.width(width))
        app.slot != null && app.update == null ->
            Text(stringResource(R.string.installed), Modifier.width(width), color = Fmc.secondary, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        else -> androidx.compose.material3.Button({ scope.launch { AppUpdates.update(context, model, app.name) } },
            Modifier.widthIn(min = width).height(if (large) 36.dp else 30.dp),
            // not read yet is fine: the install connects first
            enabled = StoreApps.listing(app.name)?.pkg != null,
            contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp)) {
            Text(if (app.slot == null) stringResource(R.string.get) else stringResource(R.string.update), fontWeight = FontWeight.Bold)
        }
    }
}

/** A failed install or delete, once per screen. */
@Composable
fun InstallErrorDialog(model: AppModel) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    AppUpdates.error?.let { e ->
        AlertDialog(onDismissRequest = { AppUpdates.error = null }, title = { Text(e.title) }, text = { Text(e.message) },
            confirmButton = {
                e.retry?.let { name ->
                    TextButton({ AppUpdates.error = null; scope.launch { AppUpdates.update(context, model, name) } }) {
                        Text(stringResource(R.string.try_again))
                    }
                } ?: TextButton({ AppUpdates.error = null }) { Text(stringResource(R.string.ok)) }
            },
            dismissButton = if (e.retry != null) {{ TextButton({ AppUpdates.error = null }) { Text(stringResource(R.string.cancel)) } }} else null)
    }
}

/** The App Store's row of facts under the header. */
@Composable
private fun ColumnScope.InfoStrip(app: WatchApp, listing: StoreApps.Listing) {
    @Composable
    fun cell(title: String, value: String, caption: String? = null) =
        Column(Modifier.width(104.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.labelSmall, color = Fmc.secondary, fontWeight = FontWeight.SemiBold)
            Text(value, Modifier.height(30.dp), style = MaterialTheme.typography.titleLarge, color = Fmc.secondary, fontWeight = FontWeight.Bold, maxLines = 1)
            caption?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Fmc.secondary, maxLines = 1) }
        }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
    Row(Modifier.fillMaxWidth().horizontalScroll(androidx.compose.foundation.rememberScrollState()).padding(horizontal = 8.dp, vertical = 10.dp),
        verticalAlignment = Alignment.Top) {
        val cells = buildList<@Composable () -> Unit> {
            add { cell(stringResource(R.string.info_downloads), compact(listing.downloads)) }
            if (listing.version.isNotEmpty()) add { cell(stringResource(R.string.info_version), listing.version) }
            if (listing.author.isNotEmpty()) add { cell(stringResource(R.string.info_developer), "👤", listing.author) }
            app.slot?.takeIf { !app.figos }?.let { add { cell(stringResource(R.string.info_slot), "$it", stringResource(R.string.info_on_watch)) } }
            if (listing.abi.isNotEmpty() && !listing.figos) add { cell("ABI", listing.abi) }
        }
        cells.forEachIndexed { i, c ->
            if (i > 0) androidx.compose.material3.VerticalDivider(Modifier.padding(top = 10.dp).height(36.dp))
            c()
        }
    }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

/** The Hosted API key and transcription priority of audio.transcribe: encrypted on the phone, never sent to the watch. */
@Composable
fun SpeechSettingsScreen(pkg: String, back: () -> Unit) {
    val context = LocalContext.current
    val grants = remember { Grants(context) }
    val saved = remember(pkg) { grants.endpoint(pkg) }
    var url by remember { mutableStateOf(saved?.url.orEmpty()) }
    var model by remember { mutableStateOf(saved?.model.orEmpty()) }
    var key by remember { mutableStateOf(saved?.token.orEmpty()) }
    var priority by remember { mutableStateOf(grants.transcribePriority(pkg)) }
    var upload by remember { mutableStateOf(saved != null && grants.of(pkg)["hosted"] == true) }
    val provider = SpeechEndpoint(url.trim(), model.trim(), key.trim())
    Column {
        Bar(stringResource(R.string.hosted_key), back)
        LazyColumn {
            item {
                Section(footer = stringResource(R.string.transcribe_on_device_hint)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.cap_hosted), Modifier.weight(1f))
                        Switch(upload, { upload = it })
                    }
                }
            }
            if (upload) item {
                Section(stringResource(R.string.transcribe_priority), footer = stringResource(R.string.transcribe_priority_footer)) {
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        listOf(
                            TranscribePriority.SYSTEM_FIRST to R.string.transcribe_system_first,
                            TranscribePriority.HOSTED_FIRST to R.string.transcribe_hosted_first,
                        ).forEachIndexed { i, (option, labelId) ->
                            SegmentedButton(
                                selected = priority == option,
                                onClick = {
                                    priority = option
                                },
                                shape = SegmentedButtonDefaults.itemShape(i, 2),
                            ) {
                                Text(stringResource(labelId))
                            }
                        }
                    }
                }
            }
            if (upload) item {
                Section(stringResource(R.string.speech_api), footer = stringResource(R.string.hosted_key_footer, pkg)) {
                    androidx.compose.material3.OutlinedTextField(url, { url = it; key = "" },
                        Modifier.fillMaxWidth(), label = { Text(stringResource(R.string.speech_url)) }, singleLine = true)
                    androidx.compose.material3.OutlinedTextField(model, { model = it },
                        Modifier.fillMaxWidth(), label = { Text(stringResource(R.string.speech_model)) }, singleLine = true)
                    androidx.compose.material3.OutlinedTextField(key, { key = it },
                        Modifier.fillMaxWidth(), label = { Text(stringResource(R.string.hosted_key_label)) },
                        singleLine = true, visualTransformation = PasswordVisualTransformation())
                }
            }
            item {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    PrimaryButton(stringResource(R.string.speech_save), enabled = !upload || provider.valid()) {
                        grants.set(pkg, "hosted", false)
                        if (upload) {
                            grants.setEndpoint(pkg, provider)
                            grants.setTranscribePriority(pkg, priority)
                            grants.set(pkg, "hosted", true)
                        }
                        back()
                    }
                    if (upload && saved != null) SecondaryButton(stringResource(R.string.speech_remove)) {
                        grants.set(pkg, "hosted", false)
                        grants.setEndpoint(pkg, null)
                        back()
                    }
                }
            }
        }
    }
}

/** Name/value pairs the app's requests to `host` carry (an API key, `Authorization: Bearer …`). Kept encrypted on the
 *  phone, never sent to the watch; saved as typed. */
@Composable
fun HeadersScreen(pkg: String, host: String, back: () -> Unit) {
    val context = LocalContext.current
    val grants = remember { Grants(context) }
    val rows = remember { androidx.compose.runtime.mutableStateListOf(*grants.headers(pkg, host).toTypedArray()) }
    fun save() = grants.setHeaders(pkg, host, rows.filter { it.first.isNotBlank() })
    Column {
        Bar(stringResource(R.string.headers), back)
        LazyColumn {
            item {
                Section(host, footer = stringResource(R.string.headers_footer, pkg, host)) {
                    rows.forEachIndexed { i, (k, v) ->
                        if (i > 0) HorizontalDivider()
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                androidx.compose.material3.OutlinedTextField(k, { rows[i] = it to v; save() }, Modifier.fillMaxWidth(),
                                    label = { Text(stringResource(R.string.header_name)) }, singleLine = true)
                                androidx.compose.material3.OutlinedTextField(v, { rows[i] = k to it; save() }, Modifier.fillMaxWidth(),
                                    label = { Text(stringResource(R.string.header_value)) }, singleLine = true)
                            }
                            TextButton({ rows.removeAt(i); save() }) { Text(stringResource(R.string.delete), color = Fmc.danger) }
                        }
                    }
                    if (rows.isNotEmpty()) HorizontalDivider()
                    Text(stringResource(R.string.add_header), Modifier.fillMaxWidth().clickable { rows.add("" to "") }, color = MaterialTheme.colorScheme.primary)
                }
            }
        }
    }
}

/** DEBUG screenshots: `adb shell am start -n … --es demo <state>` opens the Apps tab with a made-up watch, no
 *  Bluetooth (the store is the real one). States as on iOS (`-apps <state>`): none, stock, empty, installed, updates,
 *  asks, full, store. `asks` writes two asks into the grants prefs, as the service would. */
object AppsDemo {
    var store by mutableStateOf(false)

    suspend fun start(context: Context, model: AppModel, state: String) {
        store = state == "store"
        if (state == "none") return
        val loader = PackageHeader(1, "loader", 1, 0x11223344)
        fun show(apps: Map<Int, PackageHeader>) {
            model.demo(Phase.Checked(if (state == "stock") null else LoaderState(Stub(29, 4), loader, apps)))
        }
        if (state == "figos") return model.demo(Phase.Checked(LoaderState(Stub(13, 4), null, emptyMap(), true,
            listOf(FigosApp("tally", "Tally", 9120, 1024), FigosApp("dial", "Dial", 29000, 1024)),
            listOf(FigosFace("md", "Modular"), FigosFace("bd", "Bold"), FigosFace("cd", "Card"), FigosFace("app dial", "Dial", true)))))
        show(emptyMap())
        if (state == "asks") {
            val now = System.currentTimeMillis()
            Grants(context).prefs.edit().putLong("p|weather|location", now).putLong("p|calendar|calendar", now).apply()
        }
        if (state == "stock" || state == "empty") return
        // the store's own builds, so names, icons and versions are real; a release behind for `updates` and `asks`
        StoreApps.load()
        val names = listOf("weather", "calendar", "twenty48", "notes", "ha-remote", "snake", "wallet", "reminders")
        val behind = if (state == "updates" || state == "asks" || state == "store") setOf("weather", "calendar", "ha-remote") else emptySet()
        show((0 until if (state == "full") 24 else names.size).associateWith { i ->
            val name = names.getOrElse(i) { "app$i" }
            val v = StoreApps.latest(name)?.version ?: 1
            PackageHeader(0, name, if (name !in behind) v else if (v >= 2048) v - 1024 else maxOf(v, 2) - 1)
        })
    }
}

/** The Store's filters: the Apps shelf's on fmc.tools (category, companion, sort), and what's on this watch. */
data class StoreFilter(val category: AppCategory? = null, val companion: AppCompanion? = null,
                       val show: Show = Show.ALL, val sort: Sort = Sort.DOWNLOADS) {
    enum class Show(val title: Int) { ALL(R.string.shelf_all), NOT_INSTALLED(R.string.show_not_installed), INSTALLED(R.string.installed), UPDATES(R.string.updates) }
    enum class Sort(val title: Int) { NEWEST(R.string.sort_newest), UPDATED(R.string.sort_updated), DOWNLOADS(R.string.sort_popular), NAME(R.string.sort_name) }

    companion object {
        val Saver = androidx.compose.runtime.saveable.listSaver<StoreFilter, Int>(
            { listOf(it.category?.ordinal ?: -1, it.companion?.ordinal ?: -1, it.show.ordinal, it.sort.ordinal) },
            { StoreFilter(AppCategory.entries.getOrNull(it[0]), AppCompanion.entries.getOrNull(it[1]), Show.entries[it[2]], Sort.entries[it[3]]) })
    }

    /** With a search, the apps with it in the name come first. */
    fun apply(apps: List<WatchApp>, query: String = ""): List<WatchApp> = apps.filter { a ->
        val l = StoreApps.listing(a.name)
        a.matches(query) && (category == null || l?.catalog?.category == category) && (companion == null || l?.catalog?.companion == companion) &&
            when (show) {
                Show.ALL -> true
                Show.NOT_INSTALLED -> a.slot == null
                Show.INSTALLED -> a.slot != null
                Show.UPDATES -> a.update != null
            }
    }.sortedWith(when (sort) {
        // as the shelf: newest by `created`, ties by name
        Sort.NEWEST -> compareByDescending { StoreApps.listing(it.name)?.created.orEmpty() }
        Sort.UPDATED -> compareByDescending { StoreApps.listing(it.name)?.updated.orEmpty() }
        Sort.DOWNLOADS -> compareByDescending { StoreApps.listing(it.name)?.downloads ?: 0 }
        Sort.NAME -> Comparator<WatchApp> { _, _ -> 0 }
    }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.title })
        .let { l -> if (query.isBlank()) l else l.sortedByDescending { it.title.contains(query.trim(), ignoreCase = true) } }
}

/** The shelf's names on fmc.tools. */
fun categoryTitle(c: AppCategory) = str(when (c) {
    AppCategory.HEALTH_FITNESS -> R.string.cat_health_fitness
    AppCategory.MEDIA_AUDIO -> R.string.cat_media_audio
    AppCategory.NAVIGATION_TRANSIT -> R.string.cat_navigation_transit
    AppCategory.COMMUNICATION_ASSISTANTS -> R.string.cat_communication_assistants
    AppCategory.PRODUCTIVITY_UTILITIES -> R.string.cat_productivity_utilities
    AppCategory.GAMES -> R.string.cat_games
    AppCategory.WATCH_FACES -> R.string.cat_watch_faces
})

fun companionTitle(c: AppCompanion) = str(when (c) {
    AppCompanion.STANDALONE -> R.string.companion_standalone
    AppCompanion.FMC_COMPANION -> R.string.companion_fmc
    AppCompanion.COMPANION_NEEDED -> R.string.companion_needed
})
