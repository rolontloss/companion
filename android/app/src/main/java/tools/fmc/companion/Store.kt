package tools.fmc.companion

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import tools.fmc.companion.wire.AppCategory
import tools.fmc.companion.wire.AppCompanion

// The Store segment of the Apps tab, laid out as the App Store's Apps page (ios/App/Store.swift): a featured carousel,
// shelves of three rows a column with See all, and a tile a category. See all and a tile open "list:<kind>"
// (StoreListScreen), which has the filters in sight. Categories and companion kinds: wire/AppCatalog.kt, docs/apps.md.

/** The front page, as items of the tab's LazyColumn. [apps]: the store's apps for this watch (WatchApp.store). */
fun LazyListScope.storeHome(model: AppModel, apps: List<WatchApp>, open: (String) -> Unit) {
    val listed = apps.filter { StoreApps.listing(it.name) != null }
    val updates = listed.filter { it.update != null }
    val popular = StoreFilter(sort = StoreFilter.Sort.DOWNLOADS).apply(listed)
    if (updates.isNotEmpty()) item("updates") { UpdatesBanner(updates.size) { open("list:updates") } }
    item("featured") {
        // the most downloaded, the ones with screenshots first: a card shows one on a watch
        val (shots, rest) = popular.partition { StoreApps.listing(it.name)?.screenshots?.isNotEmpty() == true }
        FeaturedCarousel(model, (shots + rest).take(5), open)
    }
    item("new") { StoreShelf(model, str(R.string.store_new), "new", StoreFilter().apply(listed), open) }
    item("categories") { CategoryGrid(listed, open) }
    item("popular") { StoreShelf(model, str(R.string.sort_popular), "popular", popular, open, ranked = true) }
    emojiShelf(open)
    item("games") {
        StoreShelf(model, categoryTitle(AppCategory.GAMES), "category:games",
            StoreFilter(category = AppCategory.GAMES, sort = StoreFilter.Sort.DOWNLOADS).apply(listed), open)
    }
    item("fmc") {
        StoreShelf(model, str(R.string.works_with_fmc), "companion:fmc-companion",
            StoreFilter(companion = AppCompanion.FMC_COMPANION, sort = StoreFilter.Sort.DOWNLOADS).apply(listed), open)
    }
    item("end") { Spacer(Modifier.height(24.dp)) }
}

/** Updates for the apps on the watch, above everything: they matter more than anything new. */
@Composable
private fun UpdatesBanner(count: Int, onClick: () -> Unit) =
    Surface(onClick, Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 4.dp), shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface) {
        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Icon(Icons.Default.KeyboardArrowDown, null, Modifier.size(32.dp).clip(CircleShape)
                .background(MaterialTheme.colorScheme.primary), tint = MaterialTheme.colorScheme.onPrimary)
            Column(Modifier.weight(1f)) {
                Text(pluralStringResource(R.plurals.apps_updates, count, count), fontWeight = FontWeight.SemiBold)
                Text(stringResource(R.string.updates_for_watch), style = MaterialTheme.typography.bodyMedium, color = Fmc.secondary)
            }
            Icon(Icons.Default.KeyboardArrowRight, null, tint = Fmc.secondary)
        }
    }

/** Big cards that page sideways: the app's icon blown up behind it, its first screenshot on a watch. */
@Composable
private fun FeaturedCarousel(model: AppModel, apps: List<WatchApp>, open: (String) -> Unit) {
    val state = rememberLazyListState()
    val width = LocalConfiguration.current.screenWidthDp.dp - 40.dp
    LazyRow(state = state, flingBehavior = rememberSnapFlingBehavior(state), contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(apps, key = { it.name }) { FeaturedCard(model, it, Modifier.width(width)) { open("store:${it.name}") } }
    }
}

@Composable
private fun FeaturedCard(model: AppModel, app: WatchApp, modifier: Modifier, onClick: () -> Unit) {
    val listing = StoreApps.listing(app.name)
    val icon = rememberImage(listing?.icon)
    Box(modifier.height(236.dp).clip(RoundedCornerShape(24.dp)).background(Color(0xFF48484A)).clickable(onClick = onClick)) {
        // ponytail: blur draws only on Android 12+; older phones get the icon dimmed by the gradient
        icon?.let { Image(it, null, Modifier.fillMaxSize().scale(1.6f).blur(40.dp), contentScale = ContentScale.Crop) }
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.05f), Color.Black.copy(alpha = 0.7f)))))
        listing?.screenshots?.firstOrNull()?.let { url ->
            val shot = rememberImage(url)
            WatchFrame(92.dp, Modifier.align(Alignment.TopEnd).padding(top = 26.dp, end = 30.dp)) {
                shot?.let { Image(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            }
        }
        Column(Modifier.align(Alignment.BottomStart).padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            listing?.let {
                Text(categoryTitle(it.catalog.category).uppercase(), style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.Bold, color = Color.White.copy(alpha = 0.7f))
            }
            Text(app.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, color = Color.White, maxLines = 1)
            listing?.summary?.takeIf { it.isNotEmpty() }?.let {
                Text(it, Modifier.widthIn(max = 240.dp), color = Color.White.copy(alpha = 0.85f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Row(Modifier.padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                AppIcon(app.name, 40.dp)
                Text(listing?.author.orEmpty(), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall,
                    color = Color.White.copy(alpha = 0.7f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                GetButton(model, app)
            }
        }
    }
}

/** A row of shelves: a title, See all, and columns of three apps that page sideways. */
@Composable
private fun StoreShelf(model: AppModel, title: String, kind: String, apps: List<WatchApp>, open: (String) -> Unit, ranked: Boolean = false) {
    if (apps.isEmpty()) return
    val columns = apps.take(12).chunked(3)
    val state = rememberLazyListState()
    val width = LocalConfiguration.current.screenWidthDp.dp - 64.dp
    Column(Modifier.padding(top = 12.dp)) {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            TextButton({ open("list:$kind") }) { Text(stringResource(R.string.see_all), color = Fmc.secondary, fontWeight = FontWeight.Medium) }
        }
        LazyRow(state = state, flingBehavior = rememberSnapFlingBehavior(state), contentPadding = PaddingValues(horizontal = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            items(columns.size) { c ->
                Column(Modifier.width(width)) {
                    columns[c].forEachIndexed { r, app ->
                        if (r > 0) HorizontalDivider(Modifier.padding(start = if (ranked) 88.dp else 60.dp))
                        StoreRow(model, app, if (ranked) c * 3 + r + 1 else null, 48.dp, compact = true) { open("store:${app.name}") }
                    }
                }
            }
        }
    }
}

/** One app in a shelf or a list: icon, name, summary, Get. Its page on a tap. */
@Composable
fun StoreRow(model: AppModel, app: WatchApp, rank: Int? = null, side: Dp = 48.dp, compact: Boolean = false, onClick: () -> Unit) {
    val listing = StoreApps.listing(app.name)
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = if (compact) 7.dp else 10.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        AppIcon(app.name, side)
        rank?.let { Text("$it", Modifier.widthIn(min = 16.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold) }
        Column(Modifier.weight(1f)) {
            Text(app.title, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listing?.let { it.summary.ifEmpty { categoryTitle(it.catalog.category) } } ?: app.detail,
                style = MaterialTheme.typography.bodySmall, color = Fmc.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        if (app.update != null || (app.slot == null && listing?.pkg != null)) GetButton(model, app)
        else if (app.slot != null) Text(stringResource(R.string.installed), style = MaterialTheme.typography.labelLarge, color = Fmc.secondary)
    }
}

/** A coloured tile a category, two a row, with how many apps it has. */
@Composable
private fun CategoryGrid(apps: List<WatchApp>, open: (String) -> Unit) =
    Column(Modifier.padding(start = 20.dp, end = 20.dp, top = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(stringResource(R.string.categories), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        AppCategory.entries.chunked(2).forEach { pair ->
            Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                pair.forEach { c ->
                    val n = apps.count { StoreApps.listing(it.name)?.catalog?.category == c }
                    Column(Modifier.weight(1f).fillMaxHeight().heightIn(min = 76.dp).clip(RoundedCornerShape(16.dp))
                        .background(Brush.linearGradient(listOf(c.color, c.color.copy(alpha = 0.75f))))
                        .clickable { open("list:category:${c.id}") }.padding(12.dp)) {
                        Icon(c.icon, null, Modifier.size(22.dp), tint = Color.White)
                        Spacer(Modifier.weight(1f).heightIn(min = 6.dp))
                        Text(categoryTitle(c), color = Color.White, fontWeight = FontWeight.Bold, maxLines = 2,
                            style = MaterialTheme.typography.bodyMedium)
                        Text(pluralStringResource(R.plurals.apps_count, n, n), color = Color.White.copy(alpha = 0.8f),
                            style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }
    }

/** See all and a category: every app of one kind ("new", "popular", "updates", "category:<id>", "companion:<id>"),
 *  with the filters as chips on top, each a menu with its value. */
@Composable
fun StoreListScreen(model: AppModel, kind: String, open: (String) -> Unit, back: () -> Unit) {
    LaunchedEffect(Unit) { StoreApps.load() }
    val base = remember(kind) {
        when {
            kind == "popular" -> StoreFilter(sort = StoreFilter.Sort.DOWNLOADS)
            kind == "updates" -> StoreFilter(show = StoreFilter.Show.UPDATES)
            kind.startsWith("category:") -> StoreFilter(category = AppCategory.entries.find { it.id == kind.removePrefix("category:") },
                sort = StoreFilter.Sort.DOWNLOADS)
            kind.startsWith("companion:") -> StoreFilter(companion = AppCompanion.entries.find { it.id == kind.removePrefix("companion:") },
                sort = StoreFilter.Sort.DOWNLOADS)
            else -> StoreFilter()
        }
    }
    var filter by remember(kind) { mutableStateOf(base) }
    val all = WatchApp.store(model.listedLoader, liveGrants()).filter { StoreApps.listing(it.name) != null }
    val apps = filter.apply(all)
    val title = when (kind) {
        "new" -> str(R.string.store_new)
        "popular" -> str(R.string.sort_popular)
        "updates" -> str(R.string.updates)
        else -> base.category?.let(::categoryTitle) ?: if (base.companion == AppCompanion.FMC_COMPANION) str(R.string.works_with_fmc)
            else base.companion?.let(::companionTitle) ?: str(R.string.all_apps)
    }
    InstallErrorDialog(model)
    Column {
        Bar(title, back)
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Chip(stringResource(filter.sort.title), false, StoreFilter.Sort.entries.map { stringResource(it.title) to (filter.sort == it) }) {
                filter = filter.copy(sort = StoreFilter.Sort.entries[it])
            }
            Chip(filter.category?.let(::categoryTitle) ?: stringResource(R.string.category), filter.category != null,
                listOf(stringResource(R.string.all_categories) to (filter.category == null)) +
                    AppCategory.entries.map { categoryTitle(it) to (filter.category == it) }) {
                filter = filter.copy(category = AppCategory.entries.getOrNull(it - 1))
            }
            Chip(if (filter.show == StoreFilter.Show.ALL) stringResource(R.string.show) else stringResource(filter.show.title),
                filter.show != StoreFilter.Show.ALL, StoreFilter.Show.entries.map { stringResource(it.title) to (filter.show == it) }) {
                filter = filter.copy(show = StoreFilter.Show.entries[it])
            }
            Chip(filter.companion?.let(::companionTitle) ?: stringResource(R.string.companion), filter.companion != null,
                listOf(stringResource(R.string.any_companion) to (filter.companion == null)) +
                    AppCompanion.entries.map { companionTitle(it) to (filter.companion == it) }) {
                filter = filter.copy(companion = AppCompanion.entries.getOrNull(it - 1))
            }
            if (filter != base) IconButton({ filter = base }) { Icon(Icons.Default.Close, stringResource(R.string.reset_filters)) }
        }
        LazyColumn {
            if (apps.isNotEmpty()) item {
                Section(footer = str(R.string.apps_of_count, apps.size, all.size)) {
                    apps.forEachIndexed { i, app ->
                        if (i > 0) HorizontalDivider()
                        StoreRow(model, app) { open("store:${app.name}") }
                    }
                }
            } else if (StoreApps.loaded) item {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.no_apps_match), style = MaterialTheme.typography.titleMedium, color = Fmc.secondary)
                    TextButton({ filter = if (base.category == null && base.companion == null) StoreFilter() else base }) {
                        Text(stringResource(R.string.clear_filters))
                    }
                }
            }
        }
    }
}

/** A chip that opens a menu: its value as the label, selected once it narrows the list. */
@Composable
private fun Chip(text: String, on: Boolean, options: List<Pair<String, Boolean>>, pick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(on, { open = true }, { Text(text, maxLines = 1) },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, null, Modifier.size(18.dp)) })
        DropdownMenu(open, { open = false }) {
            options.forEachIndexed { i, (label, picked) ->
                DropdownMenuItem({ Text(label) }, { pick(i); open = false },
                    trailingIcon = if (picked) {{ Icon(Icons.Default.Check, null) }} else null)
            }
        }
    }
}

val AppCategory.icon: ImageVector get() = when (this) {
    AppCategory.HEALTH_FITNESS -> Icons.Default.Favorite
    AppCategory.MEDIA_AUDIO -> Icons.Default.PlayArrow
    AppCategory.NAVIGATION_TRANSIT -> Icons.Default.LocationOn
    AppCategory.COMMUNICATION_ASSISTANTS -> Icons.Default.Email
    AppCategory.PRODUCTIVITY_UTILITIES -> Icons.Default.Build
    AppCategory.GAMES -> Icons.Default.Star
}

val AppCategory.color: Color get() = when (this) {
    AppCategory.HEALTH_FITNESS -> Color(0xFFFF2D55)
    AppCategory.MEDIA_AUDIO -> Color(0xFFAF52DE)
    AppCategory.NAVIGATION_TRANSIT -> Color(0xFF007AFF)
    AppCategory.COMMUNICATION_ASSISTANTS -> Color(0xFF34C759)
    AppCategory.PRODUCTIVITY_UTILITIES -> Color(0xFFFF9500)
    AppCategory.GAMES -> Color(0xFF5856D6)
}
