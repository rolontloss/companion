package tools.fmc.companion

import androidx.compose.ui.res.stringResource
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import androidx.compose.ui.res.pluralStringResource
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewModelScope
import java.net.URLEncoder
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import tools.fmc.companion.wire.InstallError
import tools.fmc.companion.wire.KSession
import tools.fmc.companion.wire.LoaderState
import tools.fmc.companion.wire.OWN_LOADER_STUB
import tools.fmc.companion.wire.OTA_BOARD
import tools.fmc.companion.wire.OTA_MAX_BYTES
import tools.fmc.companion.wire.OTA_MIN_BATTERY
import tools.fmc.companion.wire.OtaError
import tools.fmc.companion.wire.OtaImage
import tools.fmc.companion.wire.PackageHeader
import tools.fmc.companion.wire.checkOtaTarget
import tools.fmc.companion.wire.firmwareLine
import tools.fmc.companion.wire.flashFirmware
import tools.fmc.companion.wire.inspectOtaFile
import tools.fmc.companion.wire.inspectOtaImage
import tools.fmc.companion.wire.install
import tools.fmc.companion.wire.olderVersion
import tools.fmc.companion.wire.otaDevice
import tools.fmc.companion.wire.parseHeader

// Firmware: what the watch runs (the patched stub and the App Loader) against what fmc.tools publishes (`firmwares`,
// kinds `patched`, `custom`, `stock` and `loader`), checked right after each connect. The user picks the firmware;
// updates are offered within the line last installed from here (wire/Ota.kt `firmwareLine`). The App Loader updates
// from here over K; a firmware goes over the stock OTA (wire/Ota.kt, as fmc.tools' flashFirmware), from fmc.tools or
// from a file on the phone. As ios/App/Settings/Firmware.swift.

object FirmwareModel {
    /**
     * [kind]: `patched` (FMC), `custom` (Cinder and the like), `stock`, `loader` or `file` ([Picked]); [line]: `firmwareLine`, which a draft
     * and its live record share; [stub]: STUB_VERSION for the patched firmware.
     */
    class Release(val kind: String, val line: String, val name: String, val version: String, val stub: Long, val file: String, val changelog: List<Note> = emptyList())

    /** One release's notes (`firmwares.changelog`, newest first); [stub] for the patched firmware, none for the App Loader. */
    class Note(val version: String, val stub: Long?, val notes: String)

    /**
     * [firmwares]: one per line, newest record first (a draft over the live one): patched, custom, then
     * stock. [loaderPackage]: the store's loader; its header's CRC tells whether the watch has it, and Update installs it.
     */
    class Check(val firmwares: List<Release>, val loader: Release?, val loaderPackage: ByteArray?, val loaderHeader: PackageHeader?)

    /**
     * A firmware image picked from the phone's files. Its release is a line of its own, `file:<name>`, which no record
     * of fmc.tools is on: nothing there shows as installed or as its update.
     */
    class Picked(val release: Release, val image: ByteArray, val info: OtaImage)

    /** The firmware update, from Install to the watch answering with it. One step at a time, in [Step] order. */
    sealed class Update {
        enum class Step { Download, Connect, Send, Restart }

        /** 0…1 and the size in bytes, once the server sent the size. */
        data class Downloading(val fraction: Double?, val bytes: Long?) : Update()
        data object Connecting : Update()
        /** The watch's own percent, once it reports one; [started] is when it did, for the time left. */
        data class Sending(val percent: Int?, val started: Long) : Update()
        /** Sent: the watch installs it and restarts by itself, and is read every 20 s till it answers with [stub];
         *  null, here and below, for a firmware from a file: nobody knows its stub. */
        data class Restarting(val stub: Long?) : Update()
        data class Done(val stub: Long?) : Update()
        /** Sent, but the watch hasn't answered with it in 10 minutes. */
        data class NoAnswer(val stub: Long?) : Update()
        data class Failed(val at: Step, val message: String) : Update()

        val step: Step get() = when (this) {
            is Downloading -> Step.Download
            Connecting -> Step.Connect
            is Sending -> Step.Send
            is Restarting, is Done, is NoAnswer -> Step.Restart
            is Failed -> at
        }
        /** The phone does the work: leaving the screen or locking the phone would stop it. */
        val holdsScreen: Boolean get() = this is Downloading || this == Connecting || this is Sending
        val running: Boolean get() = holdsScreen || this is Restarting

        /** Seconds left, from the watch's own percent: it skips what it has, so the rate is what counts. */
        fun left(now: Long): Long? = (this as? Sending)?.let { s ->
            s.percent?.takeIf { it in 2..99 }?.let { p -> (now - s.started) / 1000 * (100 - p) / p }
        }
    }

    var check by mutableStateOf<Check?>(null)
        private set
    var checking by mutableStateOf(false)
        private set
    /** Bumped by each check: one that answers after a newer one began is dropped. */
    private var generation = 0
    /** When the last check for updates answered (ms). */
    var checked by mutableStateOf<Long?>(null)
        private set
    var checkError by mutableStateOf<String?>(null)
        private set
    var update by mutableStateOf<Update?>(null)
        private set
    /** What [update] sends: Try Again sends it again. */
    var updating by mutableStateOf<Release?>(null)
        private set

    /** The file to install: kept from picking it till it is sent or given up on, for Try again. */
    var picked by mutableStateOf<Picked?>(null)
        private set
    var readingFile by mutableStateOf(false)
        private set
    /** Why the picked file can't be installed. */
    var fileError by mutableStateOf<String?>(null)

    private val prefs get() = appContext.getSharedPreferences("app", 0)

    /**
     * The line last installed from here. The watch can't tell FMC from Cinder: both are stock 1.0.0.73 with a stub, and
     * only the stub number goes over BLE. None yet: the patched line, FMC, as before the choice.
     * ponytail: one for every watch; per watch id if someone keeps two watches on different lines
     */
    var installedLine by mutableStateOf(prefs.getString("firmware-line", null))
        private set
    /** The version last installed from here: a custom line's builds share a stub, so only this tells them apart. */
    var installedVersion by mutableStateOf(prefs.getString("firmware-version", null))
        private set
    val line: String? get() = installedLine ?: check?.firmwares?.firstOrNull { it.kind == "patched" }?.line
    /** The file last installed from here, by its name. */
    val installedFile: String? get() = installedLine?.takeIf { it.startsWith("file:") }?.removePrefix("file:")
    /** The newest release of that line: the only one Update offers. */
    val firmware: Release? get() = check?.firmwares?.firstOrNull { it.line == line }
    /** The rest, each with Install: the other lines, and stock always (the page can't tell which stock version runs). */
    val otherFirmwares: List<Release> get() = check?.firmwares?.filter { it.line != line || it.kind == "stock" }.orEmpty()
    /** The App Loader install: 0…1 while it runs. */
    var loaderProgress by mutableStateOf<Double?>(null)
        private set
    var loaderError by mutableStateOf<String?>(null)
        private set

    /**
     * figOS brings its own App Loader in its image: the store's (FMC's) never replaces it, not for an update and not for
     * the app order. ponytail: by the line's name; a record field if another firmware does the same
     */
    val ownLoader: Boolean get() = line == "custom:figOS"

    /**
     * The store has a loader for this watch ([LoaderState.loaderUpdate]). Not next to a firmware update that brings its
     * own: one install does both.
     */
    fun loaderUpdate(state: LoaderState?): Boolean {
        // figOS keeps its own loader whatever line the phone remembers
        if (ownLoader || state?.figos == true) return false
        if (firmwareUpdate(state) && (firmware?.stub ?: 0) >= OWN_LOADER_STUB) return false
        // the store's loader with the phone's app order in it: that is what Update installs
        val pkg = check?.loaderPackage ?: return false
        return state != null && state.loaderUpdate(parseHeader(pkg) ?: return false, parseHeader(AppOrder.patched(pkg)) ?: return false)
    }

    /**
     * The installed line has a newer stub than the watch, or a custom line a newer build of the same stub. Newer, not
     * other: with nightly builds off the line's release is older than the draft on the watch, and no update.
     */
    fun firmwareUpdate(state: LoaderState?): Boolean {
        val fw = firmware?.takeIf { it.kind != "stock" } ?: return false
        if (state == null) return false
        val stub = state.stub.version
        if (fw.stub != stub || fw.kind != "custom") return fw.stub > stub
        // installed before the phone kept versions: a newer build when the line has more than one of this stub
        val installed = installedVersion ?: return fw.changelog.count { it.stub == stub } > 1
        return olderVersion(installed, fw.version)
    }

    /**
     * For the installed line, what the firmware update brings (the entries newer than the watch's stub), or with none on
     * offer what the installed stub brought; the newest entry for another line or a stock watch.
     */
    fun firmwareNotes(fw: Release, state: LoaderState?): List<Note> {
        val notes = fw.changelog
        if (state == null || fw.line != line) return notes.take(1)
        val stub = state.stub.version
        if (!firmwareUpdate(state)) return notes.filter { it.stub == stub }
        val newer = notes.filter { (it.stub ?: 0) > stub }
        return newer.ifEmpty { notes.takeWhile { it.version != installedVersion } }
    }

    /**
     * The newest entry: the update on offer, or the installed loader when it is the store's.
     * ponytail: the watch reports only the loader's CRC, so an older installed loader shows nothing of its own;
     * a `crc` per entry if that matters
     */
    val loaderNotes: List<Note> get() = check?.loader?.changelog?.take(1).orEmpty()

    /**
     * What a move to another line costs, ahead of the checklist: the stock apps under custom firmware, a restart loop on
     * Watch 3 Pro faces under older firmware (fmc.tools' rollbackRisk). None for an update within the line.
     */
    fun switchWarnings(fw: Release, state: LoaderState?): List<String> = listOfNotNull(
        if (fw.kind == "custom" && (fw.line != line || state == null)) str(R.string.fw_custom_warning, fw.name) else null,
        if (fw.kind == "file") str(R.string.fw_file_warning) else null,
        // a file can be either, its stub is unknown
        if (fw.kind == "stock" || fw.kind == "file" || fw.stub < (state?.stub?.version ?: 0)) str(R.string.fw_rollback_warning) else null,
    )

    fun updates(state: LoaderState?) = (if (loaderUpdate(state)) 1 else 0) + (if (firmwareUpdate(state)) 1 else 0)

    /**
     * A tester's or moderator's sign-in also lists the drafts, as fmc.tools does (fmc_pocketbase's list rule decides);
     * the account is read again first, since its role can change on the site. [force]: over a check under way, which
     * asked with the old role.
     */
    suspend fun refresh(model: AppModel, force: Boolean = false) {
        if (checking && !force) return
        val mine = ++generation
        checking = true
        try {
            model.restore()
            fun enc(s: String) = URLEncoder.encode(s, "UTF-8")
            // the watch's own records: a Watch 3 Pro build is never offered to a Watch Pro 2, and the other way round
            val filter = enc("device = '$lastWatchDevice' && (kind = 'patched' || kind = 'custom' || kind = 'stock' || kind = 'loader')")
            // newest first by creation: a download bumps the live record's `updated`, which hid a draft
            val items = JSONObject(http("GET", "$FMC/api/collections/firmwares/records?filter=$filter&sort=-created" +
                "&fields=id,collectionId,name,kind,version,image,stub,published,changelog", token = model.account.token)).getJSONArray("items")
            val records = (0 until items.length()).map(items::getJSONObject)
            fun release(it: JSONObject) = it.optString("kind").let { kind ->
                Release(kind, firmwareLine(kind, it.optString("name"), it.optString("version")),
                    it.optString("name").let { n -> if (it.optBoolean("published") || n.contains("draft", true)) n else str(R.string.fw_draft, n) }, it.optString("version"), it.optLong("stub"),
                    "$FMC/api/files/${it.getString("collectionId")}/${it.getString("id")}/${it.getString("image")}",
                    it.optJSONArray("changelog")?.let { a -> (0 until a.length()).map(a::getJSONObject).map { n ->
                        Note(n.optString("version"), if (n.isNull("stub")) null else n.optLong("stub"), n.optString("notes"))
                    } }.orEmpty())
            }
            // a record without an image (Cinder's live record before its first release) offers nothing
            val firmwares = listOf("patched", "custom", "stock").flatMap { kind ->
                records.filter { it.optString("kind") == kind && it.optString("image").isNotEmpty() }.map(::release)
                    // stock newest version first; the others newest record first
                    .let { r -> if (kind == "stock") r.sortedByDescending { it.version.split('.').map { n -> n.toIntOrNull() ?: 0 }.fold(0L) { a, n -> a * 1000 + n } } else r }
            }.distinctBy { it.line }
            val loader = records.firstOrNull { it.optString("kind") == "loader" }?.let(::release)
            val pkg = loader?.let { download(it.file) }
            if (mine != generation) return
            check = Check(firmwares, loader, pkg, pkg?.let(::parseHeader))
            checked = System.currentTimeMillis()
            checkError = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (mine == generation) checkError = str(R.string.fw_check_failed, e.message.toString())
        } finally {
            if (mine == generation) checking = false
        }
    }

    /**
     * Reads a firmware image picked from the phone's files and checks it whole, before anything goes to the watch: an
     * intact image for the board of the connected watch. Any version: the watch compares files, not versions, and going
     * back to stock is the point. null: [fileError] says why not.
     */
    suspend fun pick(context: Context, uri: Uri): Release? {
        if (readingFile || update?.running == true) return null
        readingFile = true
        val device = lastWatchDevice
        var name = uri.lastPathSegment.orEmpty()
        try {
            val (image, info) = withContext(Dispatchers.IO) {
                context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { c -> if (c.moveToFirst()) c.getString(0)?.let { name = it } }
                val image = readFile(context, uri)
                image to inspectOtaFile(image, device)
            }
            val version = listOfNotNull(info.version, info.versionCode?.let { "0x%x".format(it) }).joinToString(" · ")
            val fw = Release("file", "file:$name", name, version, 0, "")
            picked = Picked(fw, image, info)
            return fw
        } catch (e: CancellationException) {
            throw e
        } catch (e: OtaError.OtherBoard) {
            fileError = str(R.string.fw_file_other_watch, name, watchTitle(otaDevice(e.board)), watchTitle(device))
        } catch (e: OtaError.NotFlashable) {
            fileError = str(R.string.fw_file_broken, name, e.why)
        } catch (e: Exception) {
            fileError = str(R.string.fw_file_unreadable, name, e.message ?: e.toString())
        } finally {
            readingFile = false
        }
        return null
    }

    /** The whole file, but never more than [OTA_MAX_BYTES]: a video picked by mistake isn't read into memory. */
    private fun readFile(context: Context, uri: Uri): ByteArray {
        fun tooBig(): Nothing = throw OtaError.NotFlashable("too big")
        // a provider needn't say the size (-1)
        val size = context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1
        if (size > OTA_MAX_BYTES) tooBig()
        val input = context.contentResolver.openInputStream(uri) ?: throw java.io.FileNotFoundException(uri.toString())
        return input.use { readUpTo(it, OTA_MAX_BYTES + 1, maxOf(size.toInt(), 32)) }.also { if (it.size > OTA_MAX_BYTES) tooBig() }
    }

    /** The checklist was closed without an install: the image's memory goes. */
    fun dropPicked() { if (update == null) picked = null }

    fun watchTitle(device: String?) = if (device == "watch_3_pro") "Watch 3 Pro" else "Watch Pro 2"

    /**
     * A release over the stock OTA, then the wait for the watch to come back with it. Run it in the model's scope:
     * leaving the page doesn't cut it short. Once sent, its line is the one updates come from.
     */
    suspend fun installFirmware(context: Context, model: AppModel, fw: Release) {
        if (update?.running == true) return
        updating = fw
        try {
            send(context, model, fw)
        } catch (e: CancellationException) {
            update = null
            throw e
        } catch (e: Exception) {
            DevLog.log(context, "Firmware update failed: ${e.message}")
            update = Update.Failed(update?.step ?: Update.Step.Download, e.message ?: e.toString())
            return
        }
        DevLog.log(context, "Firmware sent: ${fw.line} ${fw.version}")
        Analytics.track("firmware_installed", mapOf("kind" to fw.kind))
        installedLine = fw.line
        installedVersion = fw.version
        prefs.edit().putString("firmware-line", fw.line).putString("firmware-version", fw.version).apply()
        picked = null
        // stub 0: stock, the wait ends on a read with no loader
        waitForRestart(context, model, if (fw.kind == "file") null else fw.stub)
    }

    /**
     * Download, connect, send; a picked file is already here and checked. The image is checked before connecting and
     * the watch's model before the stock session opens (ota-image.ts checkOtaTarget): nothing goes out for a refused
     * one. The services' listener holds K on the same link: off meanwhile.
     */
    private suspend fun send(context: Context, model: AppModel, fw: Release) {
        val file = picked?.takeIf { it.release === fw }
        if (file == null) update = Update.Downloading(null, null)
        val image = file?.image ?: download(fw.file) { fraction, bytes ->
            if (update is Update.Downloading) update = Update.Downloading(fraction, bytes)
        }
        // 57 MB of CRCs: off the main thread
        val info = file?.info ?: withContext(Dispatchers.Default) { inspectOtaImage(image) }
        update = Update.Connecting
        val services = model.services
        if (services) RpcService.stop(context)
        try {
            withStockSession(context, model.store, before = { checkOtaTarget(info, it.watchName) }) { session, _ ->
                update = Update.Sending(null, System.currentTimeMillis())
                session.flashFirmware(image) { p ->
                    (update as? Update.Sending)?.let { s ->
                        update = Update.Sending(p, if (s.percent == null) System.currentTimeMillis() else s.started)
                    }
                }
            }
        } finally {
            if (services) RpcService.start(context)
        }
    }

    private suspend fun waitForRestart(context: Context, model: AppModel, stub: Long?, away: Boolean = false) {
        update = Update.Restarting(stub)
        update = if (model.awaitRestart(stub, away)) {
            DevLog.log(context, "Firmware installed: the watch answered with it")
            Update.Done(stub)
        } else Update.NoAnswer(stub)
    }

    /** No answer in 10 minutes: read the watch for another 10. */
    suspend fun waitAgain(context: Context, model: AppModel) {
        val sent = update as? Update.NoAnswer ?: return
        // long enough to have restarted: any answer is the watch back
        waitForRestart(context, model, sent.stub, away = true)
    }

    /** Done, failed or given up on: the page shows the releases again. */
    fun dismissUpdate() {
        if (update?.running != true) { update = null; updating = null; picked = null }
    }

    /**
     * Screenshots (`--es demo firmware-<state>`, DEBUG), as ios `-firmware <state>`: `file` the checklist,
     * `fileinstalled` and `filedone` after it. For this launch only.
     */
    fun demo(state: String) {
        val name = "MyFirmware-0x1003c.bin"
        val fw = Release("file", "file:$name", name, "1.00_2509131556 · 0x1003c", 0, "")
        when (state) {
            "file" -> picked = Picked(fw, ByteArray(0), OtaImage(OTA_BOARD, "1.00_2509131556", 0x1003C))
            "filedone" -> { installedLine = fw.line; updating = fw; update = Update.Done(null) }
            "fileinstalled" -> installedLine = fw.line
        }
    }

    /** Installs the store's App Loader over K, then reads the watch again. */
    suspend fun updateLoader(context: Context, model: AppModel) {
        val pkg = check?.loaderPackage?.let(AppOrder::patched) ?: return
        if (loaderProgress != null) return
        loaderProgress = 0.0
        loaderError = null
        // the services' listener holds the watch's K channel: off while installing
        try {
            kInstall(context, model, pkg) { p -> loaderProgress = p }
            DevLog.log(context, "App Loader installed (crc %08x)".format(parseHeader(pkg)?.crc ?: 0))
            Analytics.track("loader_installed")
        } catch (e: CancellationException) {
            throw e
        } catch (_: InstallError.Busy) {
            // stub 6 takes the install behind a page and reloads it there (cmf-watch-sdk docs/abi-1.4.md): busy is
            // then only what is on screen
            loaderError = if ((model.loader?.stub?.version ?: 0) >= 6)
                str(R.string.loader_busy_stub6)
            else str(R.string.loader_busy)
        } catch (e: Exception) {
            loaderError = str(R.string.loader_update_failed, e.message.toString())
        } finally {
            loaderProgress = null
        }
        if (loaderError == null) model.check()
    }

    /** One line for the Firmware row on the Watch tab. */
    fun status(state: LoaderState?): String? = when (val u = update) {
        is Update.Downloading -> str(R.string.fw_status_downloading)
        Update.Connecting -> str(R.string.fw_status_connecting)
        is Update.Sending -> u.percent?.let { str(R.string.fw_status_sending_percent, it) } ?: str(R.string.fw_status_sending)
        is Update.Restarting -> str(R.string.fw_status_installing)
        is Update.Failed -> str(R.string.fw_status_failed)
        is Update.NoAnswer -> str(R.string.fw_status_no_answer)
        is Update.Done, null -> when {
            loaderProgress != null -> str(R.string.fw_status_loader)
            updates(state) > 0 -> str(R.string.fw_status_available)
            else -> null
        }
    }
}

/** What the watch's own screen shows at the top of the page: a symbol, or how far the update is. */
private sealed class Panel {
    class Symbol(val icon: ImageVector, val color: Color) : Panel()
    /** 0…1, or a spinner till there is one; [icon] in the middle instead of the percent. */
    class Progress(val value: Float?, val icon: ImageVector? = null) : Panel()
    data object Spinner : Panel()
}

@Composable
fun FirmwareScreen(model: AppModel, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val fm = FirmwareModel
    val state = model.loader
    val connected = model.phase is Phase.Checked
    val update = fm.update
    LaunchedEffect(Unit) { if (fm.check == null) fm.refresh(model) }
    // the release the checklist before an install is for
    var preflight by remember { mutableStateOf(if (fm.update == null) fm.picked?.release else null) }
    var notes by remember { mutableStateOf<List<FirmwareModel.Note>?>(null) }
    var othersOpen by remember { mutableStateOf(false) }
    notes?.let { NotesDialog(it) { notes = null } }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let { scope.launch { fm.pick(context, it)?.let { fw -> preflight = fw } } }
    }
    fm.fileError?.let { error ->
        AlertDialog({ fm.fileError = null }, { TextButton({ fm.fileError = null }) { Text(stringResource(R.string.ok)) } },
            title = { Text(stringResource(R.string.fw_file_failed)) }, text = { Text(error) })
    }
    // the model's scope: leaving the page doesn't cut the update short
    fun install(fw: FirmwareModel.Release) = model.viewModelScope.launch { fm.installFirmware(context, model, fw) }
    preflight?.let { fw ->
        PreflightSheet(fw.kind != "file" && fw.line == fm.line && state != null, fm.picked?.takeIf { it.release === fw }, fm.switchWarnings(fw, state),
            { preflight = null; fm.dropPicked() }) { preflight = null; install(fw) }
    }
    // the phone does the work till the firmware is sent: the screen stays on, and no way back by accident
    val holds = update?.holdsScreen == true
    val view = LocalView.current
    DisposableEffect(holds) {
        view.keepScreenOn = holds
        onDispose { view.keepScreenOn = false }
    }
    BackHandler(holds) {}
    // the time left ticks
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(update is FirmwareModel.Update.Sending) {
        while (fm.update is FirmwareModel.Update.Sending) { delay(1000); now = System.currentTimeMillis() }
    }

    Column {
        Bar(stringResource(R.string.firmware), if (holds) null else back)
        LazyColumn {
            item { Hero(heroContent(model, state, connected, now)) }
            if (update != null) {
                // what to do next first, under the headline; the steps after it
                item {
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        when (update) {
                            is FirmwareModel.Update.Done -> PrimaryButton(stringResource(R.string.done)) { fm.dismissUpdate() }
                            is FirmwareModel.Update.Failed -> {
                                // Nothing X back on the link is the usual reason a connect fails: the checklist again
                                PrimaryButton(stringResource(R.string.try_again)) {
                                    val fw = fm.updating
                                    if (fw != null) { if (update.at == FirmwareModel.Update.Step.Connect) preflight = fw else install(fw) }
                                }
                                SecondaryButton(stringResource(R.string.not_now)) { fm.dismissUpdate() }
                            }
                            is FirmwareModel.Update.NoAnswer -> {
                                PrimaryButton(stringResource(R.string.fw_wait_again)) { model.viewModelScope.launch { fm.waitAgain(context, model) } }
                                SecondaryButton(stringResource(R.string.close)) { fm.dismissUpdate() }
                            }
                            else -> {}
                        }
                    }
                }
                item {
                    Section(footer = stringResource(tip(update))) {
                        // a file is already on the phone
                        FirmwareModel.Update.Step.entries.filter { it != FirmwareModel.Update.Step.Download || fm.updating?.kind != "file" }.forEach { StepRow(it, update) }
                    }
                }
            } else {
                val fw = fm.firmware
                if (fw != null && (fm.firmwareUpdate(state) || (state == null && connected && fw.kind != "stock"))) item {
                    Section(footer = stringResource(R.string.fw_card_footer)) {
                        ReleaseHeader(painterResource(R.drawable.ic_memory), fw.name, label(fw))
                        NotesPreview(fm.firmwareNotes(fw, state)) { notes = it }
                        PrimaryButton(stringResource(if (state == null) R.string.install else R.string.fw_update_now), enabled = fm.loaderProgress == null) { preflight = fw }
                    }
                }
                val loader = fm.check?.loader
                if (loader != null && (fm.loaderUpdate(state) || fm.loaderProgress != null || fm.loaderError != null)) item {
                    Section(footer = stringResource(R.string.loader_card_footer)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.weight(1f)) { ReleaseHeader(painterResource(R.drawable.ic_apps), loader.name, loader.version) }
                            val p = fm.loaderProgress
                            when {
                                p != null -> CircularProgressIndicator({ p.toFloat() }, Modifier.size(28.dp), strokeWidth = 3.dp, strokeCap = StrokeCap.Round)
                                // the model's scope: leaving the page doesn't cut an install short
                                fm.loaderUpdate(state) -> Button({ model.viewModelScope.launch { fm.updateLoader(context, model) } },
                                    enabled = fm.check?.loaderPackage != null) {
                                    Text(stringResource(if (state?.loader == null) R.string.install else R.string.update), fontWeight = FontWeight.SemiBold)
                                }
                            }
                        }
                        NotesPreview(fm.loaderNotes) { notes = it }
                        fm.loaderError?.let { Problem(it) }
                    }
                }
            }
            item {
                Section(stringResource(R.string.on_the_watch)) {
                    @Composable
                    fun row(label: String, value: String, mono: Boolean = false) = Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(label, Modifier.weight(1f))
                        Text(value, color = Fmc.secondary, fontFamily = if (mono) FontFamily.Monospace else null)
                    }
                    row(stringResource(R.string.firmware), when {
                        model.installing -> stringResource(R.string.installing)
                        connected && fm.installedFile != null ->
                            if (state != null) stringResource(R.string.fw_from_file_stub, state.stub.version) else stringResource(R.string.fw_from_file)
                        state != null -> stringResource(R.string.fw_patched, state.stub.version)
                        connected -> stringResource(R.string.fw_stock)
                        else -> "—"
                    })
                    HorizontalDivider()
                    val l = state?.loader
                    row("App Loader", when { l != null -> "%08x".format(l.crc); state != null -> stringResource(R.string.not_installed); else -> "—" }, l != null)
                    // with nothing on offer, what the installed firmware brought
                    val installed = fm.firmware?.let { fm.firmwareNotes(it, state) }.orEmpty()
                    if (update == null && state != null && fm.updates(state) == 0 && installed.isNotEmpty()) {
                        HorizontalDivider()
                        Row(Modifier.fillMaxWidth().clickable { notes = installed }) {
                            Text(stringResource(R.string.whats_new), Modifier.weight(1f))
                            Text("›", color = Fmc.secondary)
                        }
                    }
                }
            }
            // the firmware to switch to, one row a line: Cinder and the like, FMC from them, and stock; folded until opened
            val others = fm.otherFirmwares.filter { !(state == null && it.line == fm.line && it.kind != "stock") }
            if (update == null && others.isNotEmpty()) item {
                Section(footer = if (othersOpen) stringResource(R.string.fw_other_footer) else null) {
                    Row(Modifier.fillMaxWidth().clickable { othersOpen = !othersOpen }, verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.fw_other), Modifier.weight(1f))
                        Icon(if (othersOpen) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown, null, tint = Fmc.secondary)
                    }
                    if (othersOpen) others.forEachIndexed { i, o ->
                        HorizontalDivider()
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f).clickable(enabled = o.changelog.isNotEmpty()) { notes = fm.firmwareNotes(o, state) }) {
                                Text(o.name, fontWeight = FontWeight.Medium)
                                Text(label(o), style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
                            }
                            OutlinedButton({ preflight = o }, enabled = connected && fm.loaderProgress == null) {
                                Text(stringResource(R.string.install), fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
            }
            // an image from the phone's files: the user's own build, or a stock one to go back to
            if (update == null) item {
                val enabled = connected && !fm.readingFile && fm.loaderProgress == null
                Section(footer = stringResource(R.string.fw_file_footer)) {
                    Row(Modifier.fillMaxWidth().clickable(enabled = enabled) { pick.launch(arrayOf("*/*")) }, verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.install_from_file), Modifier.weight(1f), color = if (enabled) Color.Unspecified else Fmc.secondary)
                        if (fm.readingFile) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    }
                }
            }
            item {
                val checked = fm.checked
                Section(footer = fm.checkError ?: checked?.let {
                    stringResource(R.string.fw_checked, android.text.format.DateUtils.getRelativeTimeSpanString(it).toString())
                }) {
                    Row(Modifier.fillMaxWidth().clickable(enabled = !fm.checking && update?.running != true) { scope.launch { fm.refresh(model) } },
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.check_for_updates), Modifier.weight(1f))
                        if (fm.checking) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    }
                }
            }
        }
    }
}

private class HeroContent(val panel: Panel, val title: String, val subtitle: String?)

@Composable
private fun heroContent(model: AppModel, state: LoaderState?, connected: Boolean, now: Long): HeroContent {
    val fm = FirmwareModel
    val accent = MaterialTheme.colorScheme.primary
    val dim = Color.White.copy(alpha = 0.6f)
    val context = LocalContext.current
    fun mb(bytes: Long) = android.text.format.Formatter.formatShortFileSize(context, bytes)
    when (val u = fm.update) {
        is FirmwareModel.Update.Downloading -> return HeroContent(Panel.Progress(u.fraction?.toFloat(), Icons.Default.KeyboardArrowDown),
            stringResource(R.string.fw_hero_downloading),
            u.bytes?.let { stringResource(R.string.fw_hero_of, mb((it * (u.fraction ?: 0.0)).toLong()), mb(it)) } ?: stringResource(R.string.fw_hero_from_fmc))
        FirmwareModel.Update.Connecting -> return HeroContent(Panel.Spinner, stringResource(R.string.fw_hero_connecting), stringResource(R.string.fw_hero_connecting_detail))
        is FirmwareModel.Update.Sending -> {
            val left = u.left(now)
            val detail = when {
                left != null -> stringResource(R.string.fw_hero_left, u.percent ?: 0,
                    if (left >= 60) stringResource(R.string.fw_min_s, left / 60, left % 60) else stringResource(R.string.fw_s, left))
                u.percent != null -> "${u.percent}%"
                else -> stringResource(R.string.fw_hero_waiting)
            }
            return HeroContent(Panel.Progress(u.percent?.let { it / 100f }), stringResource(R.string.fw_hero_sending), detail)
        }
        is FirmwareModel.Update.Restarting -> return HeroContent(Panel.Spinner, stringResource(R.string.fw_hero_installing), stringResource(R.string.fw_hero_installing_detail))
        is FirmwareModel.Update.Done -> return if (u.stub == null) HeroContent(Panel.Symbol(Icons.Default.Check, Fmc.success),
            stringResource(R.string.fw_hero_back), stringResource(R.string.fw_hero_back_detail, fm.updating?.name.orEmpty()))
        else HeroContent(Panel.Symbol(Icons.Default.Check, Fmc.success), stringResource(R.string.fw_hero_done),
            if (u.stub == 0L) stringResource(R.string.fw_hero_done_stock) else stringResource(R.string.fw_hero_done_detail, u.stub))
        is FirmwareModel.Update.NoAnswer -> return HeroContent(Panel.Symbol(Icons.Default.Warning, Fmc.warning), stringResource(R.string.fw_hero_no_answer), stringResource(R.string.fw_hero_no_answer_detail))
        is FirmwareModel.Update.Failed -> return HeroContent(Panel.Symbol(Icons.Default.Close, Fmc.danger), stringResource(when (u.at) {
            FirmwareModel.Update.Step.Download -> R.string.fw_hero_failed_download
            FirmwareModel.Update.Step.Connect -> R.string.fw_hero_failed_connect
            else -> R.string.fw_hero_failed_send
        }), u.message)
        null -> {}
    }
    if (!connected) return HeroContent(Panel.Symbol(Icons.Default.Warning, dim), stringResource(R.string.status_not_connected), stringResource(R.string.connect_to_read_watch))
    if (fm.check == null) return if (fm.checking) HeroContent(Panel.Spinner, stringResource(R.string.fw_hero_checking), null)
        else HeroContent(Panel.Symbol(Icons.Default.Refresh, dim), stringResource(R.string.fw_hero_check_failed), null)
    // the watch can't say which firmware it runs: the page goes by what was installed from here last
    fm.installedFile?.let { file ->
        if (fm.updates(state) == 0) return HeroContent(Panel.Symbol(Icons.Default.Check, accent), stringResource(R.string.fw_hero_file), stringResource(R.string.fw_hero_file_detail, file))
    }
    if (state == null) return HeroContent(Panel.Symbol(Icons.Default.KeyboardArrowDown, accent), stringResource(R.string.fw_hero_stock), stringResource(R.string.fw_hero_stock_detail))
    return when (fm.updates(state)) {
        0 -> HeroContent(Panel.Symbol(Icons.Default.Check, Fmc.success), stringResource(R.string.up_to_date),
            fm.firmware?.let { stringResource(R.string.fw_hero_named, it.name, state.stub.version) } ?: stringResource(R.string.fw_hero_patched, state.stub.version))
        1 -> HeroContent(Panel.Symbol(Icons.Default.KeyboardArrowDown, accent), stringResource(R.string.fw_hero_available),
            if (fm.firmwareUpdate(state)) fm.firmware?.let { "${it.name} ${it.version}" } else fm.check?.loader?.let { "${it.name} ${it.version}" })
        else -> HeroContent(Panel.Symbol(Icons.Default.KeyboardArrowDown, accent), stringResource(R.string.fw_hero_two), stringResource(R.string.fw_hero_two_detail))
    }
}

/** The top of the page: the watch with the update's state on its screen. */
@Composable
private fun Hero(h: HeroContent) = Column(Modifier.fillMaxWidth().padding(start = 24.dp, end = 24.dp, top = 48.dp, bottom = 12.dp),
    horizontalAlignment = Alignment.CenterHorizontally) {
    WatchFrame(96.dp) {
        Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
            when (val p = h.panel) {
                is Panel.Symbol -> Icon(p.icon, null, Modifier.size(44.dp), tint = p.color)
                is Panel.Progress -> {
                    val v = p.value
                    if (v == null) CircularProgressIndicator(Modifier.size(44.dp), color = Color.White, strokeWidth = 4.dp)
                    else {
                        CircularProgressIndicator({ v }, Modifier.fillMaxSize().padding(9.dp), strokeWidth = 5.dp,
                            trackColor = Color.White.copy(alpha = 0.18f), strokeCap = StrokeCap.Round, gapSize = 0.dp)
                        p.icon?.let { Icon(it, null, Modifier.size(32.dp), tint = Color.White) }
                            ?: Text("${(v * 100).toInt()}%", color = Color.White, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                    }
                }
                Panel.Spinner -> CircularProgressIndicator(Modifier.size(40.dp), color = Color.White, strokeWidth = 4.dp)
            }
        }
    }
    Spacer(Modifier.height(56.dp))
    Text(h.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
    h.subtitle?.let { Text(it, Modifier.padding(top = 4.dp), color = Fmc.secondary, textAlign = TextAlign.Center) }
}

private fun tip(u: FirmwareModel.Update) = when (u) {
    is FirmwareModel.Update.Downloading, FirmwareModel.Update.Connecting, is FirmwareModel.Update.Sending -> R.string.fw_tip_keep_open
    is FirmwareModel.Update.Restarting -> R.string.fw_tip_restarting
    is FirmwareModel.Update.Done -> R.string.fw_tip_done
    is FirmwareModel.Update.NoAnswer -> R.string.fw_tip_no_answer
    is FirmwareModel.Update.Failed -> when (u.at) {
        FirmwareModel.Update.Step.Download -> R.string.fw_tip_failed_download
        FirmwareModel.Update.Step.Connect -> R.string.fw_tip_failed_connect
        else -> R.string.fw_tip_failed_send
    }
}

/** "1.0.0.73-wp2.9 · stub 9"; stock has no stub. */
@Composable
private fun label(fw: FirmwareModel.Release) = if (fw.stub > 0) stringResource(R.string.fw_version_stub, fw.version, fw.stub) else fw.version

/** One step of the update: done, under way, failed or still to come. */
@Composable
private fun StepRow(step: FirmwareModel.Update.Step, u: FirmwareModel.Update) {
    val current = step == u.step
    val done = step < u.step || (current && u is FirmwareModel.Update.Done)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Box(Modifier.size(26.dp), contentAlignment = Alignment.Center) {
            @Composable
            fun dot(color: Color, icon: ImageVector) = Box(Modifier.size(24.dp).clip(CircleShape).background(color), contentAlignment = Alignment.Center) {
                Icon(icon, null, Modifier.size(16.dp), tint = Color.White)
            }
            when {
                done -> dot(Fmc.success, Icons.Default.Check)
                !current -> Box(Modifier.size(22.dp).border(2.dp, Fmc.secondary.copy(alpha = 0.35f), CircleShape))
                u is FirmwareModel.Update.Failed -> dot(Fmc.danger, Icons.Default.Close)
                u is FirmwareModel.Update.NoAnswer -> dot(Fmc.warning, Icons.Default.Warning)
                u is FirmwareModel.Update.Downloading && u.fraction != null ->
                    CircularProgressIndicator({ u.fraction.toFloat() }, Modifier.size(22.dp), strokeWidth = 3.dp, strokeCap = StrokeCap.Round)
                u is FirmwareModel.Update.Sending && u.percent != null ->
                    CircularProgressIndicator({ u.percent / 100f }, Modifier.size(22.dp), strokeWidth = 3.dp, strokeCap = StrokeCap.Round)
                else -> CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            }
        }
        Column {
            val (title, detail) = when (step) {
                FirmwareModel.Update.Step.Download -> R.string.fw_step_download to R.string.fw_step_download_detail
                FirmwareModel.Update.Step.Connect -> R.string.fw_step_connect to R.string.fw_step_connect_detail
                FirmwareModel.Update.Step.Send -> R.string.fw_step_send to R.string.fw_step_send_detail
                FirmwareModel.Update.Step.Restart -> R.string.fw_step_restart to R.string.fw_step_restart_detail
            }
            Text(stringResource(title), fontWeight = if (current) FontWeight.SemiBold else null,
                color = if (step > u.step) Fmc.secondary else Color.Unspecified)
            Text(stringResource(detail), style = MaterialTheme.typography.bodySmall, color = Fmc.secondary)
        }
    }
}

@Composable
private fun ReleaseHeader(icon: Painter, name: String, version: String) =
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Badge { Icon(icon, null, Modifier.size(22.dp)) }
        Column {
            Text(name, fontWeight = FontWeight.SemiBold)
            Text(version, style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
        }
    }

/** The first lines of what's new, and a way to all of it. */
@Composable
private fun NotesPreview(notes: List<FirmwareModel.Note>, open: (List<FirmwareModel.Note>) -> Unit) {
    val first = notes.firstOrNull() ?: return
    Column {
        Text(first.notes, style = MaterialTheme.typography.bodyMedium, maxLines = 3, overflow = TextOverflow.Ellipsis)
        Text(stringResource(R.string.more), Modifier.padding(top = 4.dp).clickable { open(notes) },
            color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun Problem(text: String) = Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
    Icon(Icons.Default.Warning, null, Modifier.size(16.dp), tint = Fmc.danger)
    Text(text, color = Fmc.danger, style = MaterialTheme.typography.bodySmall)
}

/**
 * What to do before a firmware install, in place of a dialog: one thing a line, and Install. [update]: within the
 * installed line, not a switch; [file]: the picked image, for a firmware from a file; [warnings]: what a switch costs.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PreflightSheet(update: Boolean, file: FirmwareModel.Picked?, warnings: List<String>, dismiss: () -> Unit, install: () -> Unit) =
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Text(stringResource(if (update) R.string.fw_before_title else R.string.fw_before_install_title),
                style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            @Composable
            fun item(icon: Painter, color: Color, title: String, detail: String) = Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                IconTile(icon, color)
                Column {
                    Text(title, fontWeight = FontWeight.SemiBold)
                    Text(detail, style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
                }
            }
            file?.let {
                item(painterResource(R.drawable.ic_memory), Color(0xFF757575), it.release.name, stringResource(R.string.fw_file_info,
                    it.release.version, it.info.board, FirmwareModel.watchTitle(otaDevice(it.info.board))))
            }
            // what a switch costs, first
            warnings.forEach { w ->
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    IconTile(rememberVectorPainter(Icons.Default.Warning), Color(0xFFFB8C00))
                    Text(w, style = MaterialTheme.typography.bodyMedium)
                }
            }
            item(rememberVectorPainter(Icons.Default.Close), Color(0xFFE53935), stringResource(R.string.fw_before_nothing_x), stringResource(R.string.fw_before_nothing_x_detail))
            item(rememberVectorPainter(Icons.Default.Star), Color(0xFF43A047), stringResource(R.string.fw_before_charge),
                if (file == null) stringResource(R.string.fw_before_charge_detail) else stringResource(R.string.fw_before_charge_file_detail, OTA_MIN_BATTERY))
            item(painterResource(R.drawable.ic_watch), Color(0xFF1E88E5), stringResource(R.string.fw_before_near), stringResource(R.string.fw_before_near_detail))
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                PrimaryButton(stringResource(R.string.install), onClick = install)
                SecondaryButton(stringResource(R.string.cancel), onClick = dismiss)
            }
        }
    }

/** A release's notes. Plain text: the notes are written to read as such. */
@Composable
private fun NotesDialog(notes: List<FirmwareModel.Note>, close: () -> Unit) = AlertDialog(
    onDismissRequest = close,
    title = { Text(stringResource(R.string.whats_new)) },
    text = {
        if (notes.isEmpty()) Text(stringResource(R.string.no_release_notes), color = Fmc.secondary)
        else LazyColumn {
            items(notes.size) { i ->
                Text(notes[i].version, fontWeight = FontWeight.SemiBold)
                Text(notes[i].notes, Modifier.padding(bottom = 12.dp), style = MaterialTheme.typography.bodyMedium)
            }
        }
    },
    confirmButton = { TextButton(close) { Text(stringResource(R.string.ok)) } },
)

/** One package over K (the loader or an app, into its own slot); the services' listener holds K, so it is off meanwhile. */
suspend fun kInstall(context: Context, model: AppModel, pkg: ByteArray, progress: (Double) -> Unit) =
    kRun(context, model) { install(it, pkg, progress) }

/**
 * A figOS app: the package into slot 0xFB, then figOS's own outcome on the console (within about 10 s). A PING first
 * registers this host for the answers; polling keeps it listening while figOS installs.
 */
suspend fun figosInstall(context: Context, model: AppModel, pkg: ByteArray, id: String, progress: (Double) -> Unit) =
    kRun(context, model) {
        it.ping()
        install(it, pkg, progress)
        it.pollMs = 2000
        tools.fmc.companion.wire.figosInstalled(it, id)
    }

suspend fun kRun(context: Context, model: AppModel, body: suspend (KSession) -> Unit) =
    withWatchSession(context, model) { session, _ -> body(session) }

internal suspend fun withWatchSession(context: Context, model: AppModel, body: suspend (KSession, String?) -> Unit) {
    val services = model.services
    if (services) RpcService.stop(context)
    val link = BleLink(context)
    WatchLink.using.incrementAndGet()
    try {
        // the stub takes a package of up to 256 KB: some 2050 requests, over two minutes at 60 ms each
        withTimeout(240_000) {
            link.connect()
            // ponytail: K read fresh each time (a few seconds) rather than trying the cached one first
            kLock.withLock {
                val (session, secret) = KSession.open(link, register = false)
                model.store["k-${link.watchId}"] = secret
                body(session, link.watchId)
            }
        }
    } finally {
        WatchLink.using.decrementAndGet()
        link.disconnect()
        if (services) RpcService.start(context)
    }
}
