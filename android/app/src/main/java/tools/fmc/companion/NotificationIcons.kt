package tools.fmc.companion

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import tools.fmc.companion.wire.IconPack
import tools.fmc.companion.wire.InstallError
import tools.fmc.companion.wire.NOTIFICATION_ICONS_STUB
import tools.fmc.companion.wire.Status
import tools.fmc.companion.wire.installIconPack
import tools.fmc.companion.wire.removeIconPack
import tools.fmc.companion.wire.seenApps

// App icons on a Watch 3 Pro's notifications (wire/NotificationIcons.kt, stub 31). The watch keeps the package names
// of the apps it has shown notifications from; the phone reads them, takes each app's icon and name from the
// PackageManager and sends them as one icon pack. The names are personal data: never logged, never sent elsewhere.

object NotificationIcons {
    /** [found]: false when the app isn't on this phone, so the icon is a plain tile with its first letter. */
    class Entry(val id: String, val name: String, val image: ImageBitmap, val pixels: ByteArray, val found: Boolean)

    enum class Phase { Idle, Reading, NeedsFirmware, Ready }

    var phase by mutableStateOf(Phase.Idle)
        private set
    val entries = mutableStateListOf<Entry>()
    var progress by mutableStateOf<Double?>(null)
        private set
    var removing by mutableStateOf(false)
        private set
    var problem by mutableStateOf<String?>(null)

    private fun prefs(context: Context) = context.getSharedPreferences("app", 0)
    /** The ids in the pack installed last; empty when the watch has none from this phone. */
    var installedIds by mutableStateOf(prefs(appContext).getStringSet("notification-icons-ids", null)?.toSet().orEmpty())
        private set

    private fun saveInstalled(context: Context, ids: Set<String>) {
        installedIds = ids
        prefs(context).edit().putStringSet("notification-icons-ids", ids).apply()
    }

    /** Apps the watch has seen that the installed pack doesn't have. */
    val newSinceInstall get() = if (installedIds.isEmpty()) 0 else entries.count { it.id !in installedIds }

    suspend fun read(context: Context, model: AppModel) {
        if (phase == Phase.Reading || progress != null) return
        val stub = model.loader?.stub
        if (stub != null && stub.version < NOTIFICATION_ICONS_STUB) { phase = Phase.NeedsFirmware; return }
        phase = Phase.Reading
        try {
            var ids = emptyList<String>()
            kRun(context, model) { ids = seenApps(it) }
            val read = withContext(Dispatchers.Default) { ids.map { entry(context, it) } }
            entries.clear()
            entries.addAll(read)
            phase = Phase.Ready
            DevLog.log(context, "notification icons: ${read.size} apps, ${read.count { it.found }} on this phone")
        } catch (e: CancellationException) {
            throw e
        } catch (e: InstallError.Refused) {
            if (e.status == Status.BAD_REQUEST.code) phase = Phase.NeedsFirmware
            else { phase = if (entries.isEmpty()) Phase.Idle else Phase.Ready; problem = str(R.string.notif_icons_read_failed, e.message.toString()) }
        } catch (e: Exception) {
            phase = if (entries.isEmpty()) Phase.Idle else Phase.Ready
            problem = str(R.string.notif_icons_read_failed, e.message.toString())
        }
    }

    /** The app's icon and label from the PackageManager; a lettered tile when it isn't on this phone. */
    private fun entry(context: Context, id: String): Entry {
        val packages = context.packageManager
        val app = try { packages.getApplicationInfo(id, 0) } catch (_: PackageManager.NameNotFoundException) { null }
        val bitmap = Bitmap.createBitmap(IconPack.SIZE, IconPack.SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val side = IconPack.SIZE.toFloat()
        // the watch's own black under every icon, in the rounded square (corner 22% of the side) iOS uses too
        canvas.drawColor(android.graphics.Color.BLACK)
        val square = Path().apply { addRoundRect(RectF(0f, 0f, side, side), side * 0.22f, side * 0.22f, Path.Direction.CW) }
        val name: String
        if (app != null) {
            name = packages.getApplicationLabel(app).toString()
            canvas.save()
            canvas.clipPath(square)
            packages.getApplicationIcon(app).apply { setBounds(0, 0, IconPack.SIZE, IconPack.SIZE) }.draw(canvas)
            canvas.restore()
        } else {
            name = id.substringAfterLast('.')
            // the watch's grey, RGB565 0x4208
            canvas.drawPath(square, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = android.graphics.Color.rgb(66, 65, 66) })
            val letter = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = android.graphics.Color.WHITE; textSize = 26f; textAlign = Paint.Align.CENTER
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            }
            canvas.drawText(name.take(1).uppercase(), side / 2, side / 2 - (letter.descent() + letter.ascent()) / 2, letter)
        }
        val argb = IntArray(IconPack.SIZE * IconPack.SIZE)
        bitmap.getPixels(argb, 0, IconPack.SIZE, 0, 0, IconPack.SIZE, IconPack.SIZE)
        return Entry(id, name, bitmap.asImageBitmap(), IconPack.pixels(argb), app != null)
    }

    suspend fun install(context: Context, model: AppModel) {
        if (progress != null || entries.isEmpty()) return
        progress = 0.0
        try {
            val chosen = entries.take(IconPack.MAX_ICONS)
            val pack = IconPack.build(chosen.map { IconPack.Icon(it.id, it.name, it.pixels) })
            kRun(context, model) { session -> installIconPack(session, pack) { progress = it } }
            saveInstalled(context, chosen.map { it.id }.toSet())
            DevLog.log(context, "notification icons: installed ${chosen.size}")
        } catch (e: CancellationException) {
            throw e
        } catch (_: IconPack.Failure.Collision) {
            problem = str(R.string.notif_icons_collision)
        } catch (e: Exception) {
            problem = str(R.string.notif_icons_send_failed, e.message.toString())
        } finally {
            progress = null
        }
    }

    suspend fun remove(context: Context, model: AppModel) {
        if (progress != null || removing) return
        removing = true
        try {
            kRun(context, model) { removeIconPack(it) }
            saveInstalled(context, emptySet())
            DevLog.log(context, "notification icons: removed")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            problem = str(R.string.notif_icons_remove_failed, e.message.toString())
        } finally {
            removing = false
        }
    }
}

@Composable
fun NotificationIconsScreen(model: AppModel, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val icons = NotificationIcons
    LaunchedEffect(Unit) { icons.read(context, model) }
    Column {
        Bar(stringResource(R.string.notif_icons_title), back)
        LazyColumn {
            item {
                Text(when {
                    icons.progress != null -> stringResource(R.string.notif_icons_sending)
                    icons.installedIds.isEmpty() -> stringResource(R.string.notif_icons_own)
                    else -> stringResource(R.string.notif_icons_on)
                }, Modifier.padding(horizontal = 32.dp, vertical = 4.dp), style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
            }
            when {
                icons.phase == NotificationIcons.Phase.NeedsFirmware -> item {
                    Section { Text(stringResource(R.string.notif_icons_needs_firmware), color = Fmc.secondary) }
                }
                icons.entries.isEmpty() && icons.phase != NotificationIcons.Phase.Ready -> item {
                    Section {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                            Text(stringResource(R.string.reading_watch), color = Fmc.secondary)
                        }
                    }
                }
                icons.entries.isEmpty() -> item {
                    Section { Text(stringResource(R.string.notif_icons_empty), color = Fmc.secondary) }
                }
                else -> {
                    item {
                        Section(stringResource(R.string.apps), footer = stringResource(R.string.notif_icons_footer)) {
                            icons.entries.forEachIndexed { i, entry ->
                                if (i > 0) HorizontalDivider()
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                    Image(entry.image, null, Modifier.size(36.dp), filterQuality = FilterQuality.High)
                                    Column(Modifier.weight(1f)) {
                                        Text(entry.name)
                                        if (!entry.found) Text(stringResource(R.string.notif_icons_not_on_phone),
                                            style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
                                    }
                                    if (icons.installedIds.isNotEmpty() && entry.id !in icons.installedIds)
                                        Text(stringResource(R.string.notif_icons_new), color = Fmc.secondary, fontWeight = FontWeight.SemiBold)
                                }
                            }
                        }
                    }
                    item {
                        Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            val sending = icons.progress
                            if (sending != null) LinearProgressIndicator({ sending.toFloat() }, Modifier.fillMaxWidth().padding(vertical = 12.dp))
                            else PrimaryButton(stringResource(if (icons.installedIds.isEmpty()) R.string.notif_icons_install else R.string.notif_icons_update),
                                enabled = icons.phase != NotificationIcons.Phase.Reading && !icons.removing) { scope.launch { icons.install(context, model) } }
                            if (icons.newSinceInstall > 0) Text(pluralStringResource(R.plurals.notif_icons_missing, icons.newSinceInstall, icons.newSinceInstall),
                                Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.bodySmall, color = Fmc.secondary)
                            if (icons.installedIds.isNotEmpty() && sending == null) {
                                Spacer(Modifier.size(4.dp))
                                SecondaryButton(stringResource(R.string.notif_icons_remove), enabled = !icons.removing) { scope.launch { icons.remove(context, model) } }
                            }
                        }
                    }
                }
            }
        }
    }
    icons.problem?.let {
        AlertDialog(onDismissRequest = { icons.problem = null }, title = { Text(stringResource(R.string.notif_icons_title)) }, text = { Text(it) },
            confirmButton = { TextButton({ icons.problem = null }) { Text(stringResource(R.string.ok)) } })
    }
}
