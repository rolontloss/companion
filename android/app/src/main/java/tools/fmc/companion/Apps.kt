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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Search
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Email
import tools.fmc.companion.wire.setOrder
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.LocationOn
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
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
import tools.fmc.companion.wire.FIGOS_SLOT
import tools.fmc.companion.wire.FigosError
import tools.fmc.companion.wire.KIND_WASM
import tools.fmc.companion.wire.figosRemove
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
    /** The store's build when it's newer than the one on the watch. */
    val update get() = header?.let { h -> StoreApps.latest(name)?.takeIf { it.version > h.version } }

    companion object {
        fun all(loader: LoaderState?, grants: Grants): List<WatchApp> {
            val installed = if (loader?.figos == true) loader.figosApps.orEmpty().map {
                WatchApp(it.id, PackageHeader(KIND_WASM, it.id, it.version), FIGOS_SLOT, it.name)
            } else (loader?.apps ?: emptyMap()).toSortedMap().map { (slot, h) -> WatchApp(h.name, h, slot) }
            val names = installed.map { it.name }.toSet()
            return installed + grants.packages().filter { it !in names }.map { WatchApp(it) }
        }

        /** Every app in the FMC store, the ones on the watch with their version and slot, then the installed and asked ones the store doesn't list. */
        fun store(loader: LoaderState?, grants: Grants): List<WatchApp> {
            val on = all(loader, grants).filter { it.slot != null }
            return StoreApps.all.filter { l ->
                // a figOS watch takes figOS apps only, and only it takes them; the store's apps for another watch only
                // are left out, unless one is on this watch
                if (loader?.figos == true) l.figos
                else !l.figos && (l.device.isEmpty() || l.device == lastWatchDevice ||
                    on.any { StoreApps.listing(it.name)?.slug == l.slug })
            }.map { l ->
                on.firstOrNull { StoreApps.listing(it.name)?.slug == l.slug } ?: WatchApp(l.slug)
            } + all(loader, grants).filter { StoreApps.listing(it.name) == null }
        }
    }
}

/** The FMC store's listing of watch apps (fmc.tools `apps`), matched to a package by slug or name. Loaded once per launch. */
/** The header's u32 version as the store's MAJOR.MINOR.PATCH (apps/scripts/store build_number), else the number. */
fun versionText(v: Long) = if (v >= 1024) "${v shr 20}.${v shr 10 and 1023}.${v and 1023}" else "$v"

/** The store `device` of a figOS app. */
const val FIGOS_DEVICE = "figos"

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

    /** slug and name, lowercased → listing. */
    fun parse(json: String): Map<String, Listing> {
        val items = JSONObject(json).getJSONArray("items")
        val out = mutableMapOf<String, Listing>()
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
            out[r.getString("slug").lowercase()] = l
            out[r.getString("name").lowercase()] = l
        }
        return out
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
    fun patched(loader: ByteArray): ByteArray = runCatching { setOrder(loader, names.take(16)) }.getOrDefault(loader)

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
        if (!unsent || sending || model.loader?.loader == null || model.loader?.figos == true || FirmwareModel.ownLoader) return
        sending = true
        try {
            if (FirmwareModel.check?.loaderPackage == null) FirmwareModel.refresh(model.account.token)
            val loader = FirmwareModel.check?.loaderPackage
                ?: return run { status = str(R.string.order_loader_missing) }
            kInstall(context, model, setOrder(loader, names.take(16))) {}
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
    var showAll by remember { mutableStateOf(AppsDemo.store) }
    var editing by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var deleting by remember { mutableStateOf<WatchApp?>(null) }
    var order by remember { mutableStateOf(AppOrder.of(context)) }
    val scope = rememberCoroutineScope()
    val askOs = rememberAskOs()
    val connect = withBluetooth { model.check() }
    // Installed is the watch's list: nothing until it is read, not the apps that only asked for something
    val loader = model.listedLoader
    val all = if (showAll) WatchApp.store(loader, grants) else if (loader == null) emptyList() else WatchApp.all(loader, grants).filter { it.slot != null }
    val searched = if (query.isBlank()) all else all.filter { a ->
        val l = StoreApps.listing(a.name)
        listOf(a.title, a.name, l?.summary.orEmpty(), l?.author.orEmpty()).any { it.contains(query.trim(), ignoreCase = true) }
    }
    // the Store: the front page (Store.kt) until a search, then what it finds by name
    val apps = if (showAll) StoreFilter(sort = StoreFilter.Sort.DOWNLOADS).apply(searched) else searched
    // first load: placeholder rows; a refresh keeps the rows it has
    val loading = all.isEmpty() && if (showAll) !StoreApps.loaded else model.isChecking
    val on = AppOrder.sorted(apps.filter { it.slot != null }, order)
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let { scope.launch { AppUpdates.installFile(context, model, it) } }
    }
    InstallErrorDialog(model)
    deleting?.let { app -> DeleteDialog(app, { deleting = null }) { app.slot?.let { scope.launch { AppUpdates.remove(context, model, app.name, it) } } } }
    Column {
        Bar(stringResource(R.string.apps)) {
            // a .wp2app from the phone's files, for app developers: no store, no computer link to the watch
            val file = AppUpdates.fromFile
            if (file != null) CircularProgressIndicator({ (AppUpdates.progress[file] ?: 0.0).toFloat() },
                Modifier.padding(12.dp).size(22.dp), strokeWidth = 2.dp)
            else if (!showAll && !editing && model.loader != null) IconButton({ pick.launch(arrayOf("*/*")) }) {
                Icon(Icons.Default.Add, stringResource(R.string.install_from_file))
            }
            if (!showAll && all.size > 1 && model.loader?.figos != true) TextButton({
                if (editing) scope.launch { AppOrder.send(context, model) }
                editing = !editing
            }) { Text(if (editing) stringResource(R.string.done) else stringResource(R.string.edit)) }
        }
        LazyColumn {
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
            val asks = grants.pending()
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
            fun group(title: String?, list: List<WatchApp>, footer: String? = null) = item(title ?: "store") {
                Section(title, footer) {
                    list.forEachIndexed { i, app ->
                        if (i > 0) HorizontalDivider()
                        if (showAll) StoreRow(model, app) { open("store:${app.name}") }
                        else NavRow(app.title, app.detail, grants.pendingCount(app.name), { open(app.name) },
                            trailing = if (app.update != null) {{ GetButton(model, app) }} else null) { AppIcon(app.name) }
                    }
                }
            }
            val (updates, current) = on.partition { it.update != null }
            if (showAll) { if (query.isBlank()) { if (!loading) storeHome(model, all, open) } else if (apps.isNotEmpty()) group(null, apps) }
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
                                IconButton({ deleting = app }) {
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
            } else if (apps.isEmpty() && (showAll || query.isNotBlank())) item {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.no_apps), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                    Text(when {
                        query.isNotBlank() && searched.isEmpty() -> stringResource(R.string.no_results, query.trim())
                        all.isEmpty() -> stringResource(R.string.store_load_failed)
                        else -> stringResource(R.string.no_apps_match)
                    }, color = Fmc.secondary, textAlign = TextAlign.Center)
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
            // one tick a slot: taken in the accent, free ones faint
            Row(Modifier.widthIn(max = 260.dp).fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                repeat(l.slots) { i ->
                    Box(Modifier.weight(1f).height(6.dp).clip(CircleShape)
                        .background(if (i < l.apps.size) MaterialTheme.colorScheme.primary else Fmc.secondary.copy(alpha = 0.2f)))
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
    // "emoji:<slug>": an emoji pack's page; it opens the Firmware page as "firmware"
    if (value.startsWith("emoji:")) return EmojiPackScreen(model, value.removePrefix("emoji:"), { open("firmware") }, back)
    // "headers:<name>|<host>": the headers the app's requests to that host carry
    if (value.startsWith("headers:")) {
        val (pkg, host) = value.removePrefix("headers:").split("|", limit = 2)
        return HeadersScreen(pkg, host, back)
    }
    // "list:<kind>": See all or a category of the Store (Store.kt)
    if (value.startsWith("list:")) return StoreListScreen(model, value.removePrefix("list:"), open, back)
    // "store:<name>" from All: the store page; a bare name: the app's settings (permissions, Update, Delete)
    val store = value.startsWith("store:")
    val name = value.removePrefix("store:")
    val context = LocalContext.current
    val grants = liveGrants()
    LaunchedEffect(Unit) { StoreApps.load() }
    var resetting by remember { mutableStateOf(false) }
    val askOs = rememberAskOs()
    fun openSettings() = context.startActivity(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))

    InstallErrorDialog(model)
    val app = WatchApp.all(model.listedLoader, grants).firstOrNull { it.name == name } ?: WatchApp(name)
    val listing = StoreApps.listing(name)
    val caps = grants.caps(name)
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
                        }
                        HorizontalDivider()
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                            IconTile(Icons.Default.Email, Color(0xFF757575))
                            Column(Modifier.weight(1f)) {
                                Text(stringResource(R.string.show_text))
                                Text(stringResource(R.string.show_text_detail), style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
                            }
                            Switch(grants.showText(name), { grants.setShowText(name, it) })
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
                    var confirm by remember { mutableStateOf(false) }
                    val scope = rememberCoroutineScope()
                    Section(footer = stringResource(R.string.delete_app_footer, app.title)) {
                        Text(stringResource(R.string.delete_from_watch), Modifier.fillMaxWidth().clickable(enabled = name !in AppUpdates.progress) { confirm = true },
                            color = Fmc.danger)
                    }
                    if (confirm) DeleteDialog(app, { confirm = false }) { scope.launch { AppUpdates.remove(context, model, name, slot) } }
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

    /** A .wp2app picked on the phone (a cmf-watch-sdk build, say): installs as a store package does, into its own
     *  slot else the first free one; a loader package goes to slot 0xFF. */
    suspend fun installFile(context: Context, model: AppModel, uri: Uri) {
        // ponytail: reads the whole file before the header check; a huge non-package file costs memory, not harm
        val pkg = runCatching { withContext(Dispatchers.IO) { context.contentResolver.openInputStream(uri)?.use { it.readBytes() } } }.getOrNull()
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
            val figos = model.loader?.figos == true
            if (slug != null && wasm != figos) { error = Failure(failed, str(if (figos) R.string.figos_only else R.string.needs_figos_install)); return }
            val pkg = fetch()
            val header = parseHeader(pkg)
            // said in words before the watch refuses it: figOS takes figOS apps only, and only figOS takes them
            if (figos != (header?.kind == KIND_WASM)) {
                error = Failure(failed, str(if (figos) R.string.figos_only else R.string.needs_figos_install)); return
            }
            // as wp2apps install and the loader: an app for another watch only doesn't go on this one
            if (!figos && lastWatchDevice !in packageDevices(pkg)) { error = Failure(failed, str(R.string.app_other_watch, title)); return }
            if (figos) figosInstall(context, model, pkg, header!!.name) { progress[name] = it }
            else kInstall(context, model, pkg) { progress[name] = it }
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

    suspend fun remove(context: Context, model: AppModel, name: String, slot: Int) {
        if (name in progress) return
        val title = StoreApps.listing(name)?.name ?: name
        progress[name] = 0.0
        try {
            if (slot == FIGOS_SLOT) kRun(context, model) { it.ping(); figosRemove(it, name) }
            else kRun(context, model) { tools.fmc.companion.wire.remove(it, slot) }
            DevLog.log(context, "$name removed from slot $slot")
            Analytics.track("app_removed", mapOf("app" to name))
            // as phones do on uninstall: a reinstall asks again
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
            model.demo(Phase.Checked(if (state == "stock") null else LoaderState(Stub(10, 4), loader, apps)))
        }
        show(emptyMap())
        if (state == "asks") {
            val now = System.currentTimeMillis()
            Grants(context).prefs.edit().putLong("p|weather|location", now).putLong("p|calendar|calendar", now).apply()
        }
        if (state == "stock" || state == "empty") return
        // the store's own builds, so names, icons and versions are real; a release behind for `updates` and `asks`
        StoreApps.load()
        val names = listOf("weather", "calendar", "twenty48", "notes", "ha-remote", "snake", "tetris", "reminders")
        val behind = if (state == "updates" || state == "asks" || state == "store") setOf("weather", "calendar", "ha-remote") else emptySet()
        show((0 until if (state == "full") 16 else names.size).associateWith { i ->
            val name = names.getOrElse(i) { "app$i" }
            val v = StoreApps.latest(name)?.version ?: 1
            PackageHeader(0, name, if (name !in behind) v else if (v >= 2048) v - 1024 else maxOf(v, 2) - 1)
        })
    }
}

/** The Store's filters: the Apps shelf's on fmc.tools (category, companion, sort), and what's on this watch. */
data class StoreFilter(val category: AppCategory? = null, val companion: AppCompanion? = null,
                       val show: Show = Show.ALL, val sort: Sort = Sort.NEWEST) {
    enum class Show(val title: Int) { ALL(R.string.shelf_all), NOT_INSTALLED(R.string.show_not_installed), INSTALLED(R.string.installed), UPDATES(R.string.updates) }
    enum class Sort(val title: Int) { NEWEST(R.string.sort_newest), UPDATED(R.string.sort_updated), DOWNLOADS(R.string.sort_most_downloaded), NAME(R.string.sort_name) }

    fun apply(apps: List<WatchApp>): List<WatchApp> = apps.filter { a ->
        val l = StoreApps.listing(a.name)
        (category == null || l?.catalog?.category == category) && (companion == null || l?.catalog?.companion == companion) &&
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
}

/** The shelf's names on fmc.tools. */
fun categoryTitle(c: AppCategory) = str(when (c) {
    AppCategory.HEALTH_FITNESS -> R.string.cat_health_fitness
    AppCategory.MEDIA_AUDIO -> R.string.cat_media_audio
    AppCategory.NAVIGATION_TRANSIT -> R.string.cat_navigation_transit
    AppCategory.COMMUNICATION_ASSISTANTS -> R.string.cat_communication_assistants
    AppCategory.PRODUCTIVITY_UTILITIES -> R.string.cat_productivity_utilities
    AppCategory.GAMES -> R.string.cat_games
})

fun companionTitle(c: AppCompanion) = str(when (c) {
    AppCompanion.STANDALONE -> R.string.companion_standalone
    AppCompanion.FMC_COMPANION -> R.string.companion_fmc
    AppCompanion.COMPANION_NEEDED -> R.string.companion_needed
})
