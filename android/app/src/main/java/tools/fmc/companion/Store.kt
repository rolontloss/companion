package tools.fmc.companion

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import tools.fmc.companion.wire.AppCategory
import tools.fmc.companion.wire.AppCompanion

// The Store segment of the Apps tab (ios/App/Apps/Store.swift): every app in one list, narrowed in place by the category
// chips, the search and the sort menu; before any of that, updates and what's new on top. Categories and companion
// kinds: wire/AppCatalog.kt, docs/apps.md.

/** The Store, as items of the tab's LazyColumn. [apps]: the store's apps for this watch (WatchApp.store). */
fun LazyListScope.storeHome(model: AppModel, apps: List<WatchApp>, query: String, filter: StoreFilter, set: (StoreFilter) -> Unit, open: (String) -> Unit) {
    fun category(app: WatchApp) = StoreApps.listing(app.name)?.catalog?.category
    val listed = apps.filter { StoreApps.listing(it.name) != null }
    // the chips count what the search and the menu leave, so they say where the matches are
    val found = filter.copy(category = null).apply(listed, query)
    val shown = if (filter.category == null) found else found.filter { category(it) == filter.category }
    item("chips") { CategoryChips(listed.groupingBy(::category).eachCount(), found.groupingBy(::category).eachCount(), found.size, filter, set) }
    if (filter == StoreFilter() && query.isBlank()) {
        val updates = listed.count { it.update != null }
        if (updates > 0) item("updates") { UpdatesBanner(updates) { set(filter.copy(show = StoreFilter.Show.UPDATES)) } }
        item("new") {
            StoreShelf(model, str(R.string.store_new), StoreFilter(sort = StoreFilter.Sort.NEWEST).apply(listed), open) {
                set(filter.copy(sort = StoreFilter.Sort.NEWEST))
            }
        }
    }
    item("header") { ListHeader(filter, set) }
    items(shown, key = { "app:${it.name}" }) { app ->
        Column(Modifier.padding(horizontal = 20.dp)) {
            StoreRow(model, app) { open("store:${app.name}") }
            HorizontalDivider(Modifier.padding(start = 60.dp))
        }
    }
    if (shown.isEmpty()) item("none") {
        Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.no_apps_match), style = MaterialTheme.typography.titleMedium, color = Fmc.secondary, textAlign = TextAlign.Center)
            if (filter != StoreFilter()) TextButton({ set(StoreFilter()) }) { Text(stringResource(R.string.clear_filters)) }
        }
    }
    item("end") { Spacer(Modifier.height(80.dp)) }
}

/** All, then the categories the store has apps in, the biggest first; the order doesn't move with a search. */
@Composable
private fun CategoryChips(sizes: Map<AppCategory?, Int>, counts: Map<AppCategory?, Int>, total: Int, filter: StoreFilter, set: (StoreFilter) -> Unit) =
    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        @Composable
        fun chip(title: String, count: Int, on: Boolean, category: AppCategory? = null, onClick: () -> Unit) =
            FilterChip(on, onClick, { Text("$title  $count", maxLines = 1) },
                leadingIcon = category?.let { c -> { Icon(c.icon, null, Modifier.size(18.dp), tint = if (on) LocalContentColor.current else c.color) } })
        chip(stringResource(R.string.shelf_all), total,
            filter.category == null && filter.show == StoreFilter.Show.ALL && filter.companion == null) { set(StoreFilter()) }
        AppCategory.entries.filter { it in sizes }.sortedByDescending { sizes[it] }.forEach { c ->
            chip(categoryTitle(c), counts[c] ?: 0, filter.category == c, c) { set(filter.copy(category = if (filter.category == c) null else c)) }
        }
    }

/** What the list is of (the chips say how many), and the menu: sort, what's on the watch, companion. */
@Composable
private fun ListHeader(filter: StoreFilter, set: (StoreFilter) -> Unit) =
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 12.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val title = listOfNotNull(filter.category?.let(::categoryTitle),
            if (filter.show == StoreFilter.Show.ALL) null else stringResource(filter.show.title), filter.companion?.let(::companionTitle))
        Text(title.joinToString(" · ").ifEmpty { stringResource(R.string.all_apps) }, Modifier.weight(1f),
            style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        var open by remember { mutableStateOf(false) }
        Box {
            TextButton({ open = true }) {
                Text(stringResource(filter.sort.title), color = Fmc.secondary, maxLines = 1)
                Icon(Icons.Default.ArrowDropDown, null, tint = Fmc.secondary)
            }
            DropdownMenu(open, { open = false }) {
                @Composable
                fun pick(label: String, on: Boolean, to: StoreFilter) = DropdownMenuItem({ Text(label) }, { set(to); open = false },
                    trailingIcon = if (on) {{ Icon(Icons.Default.Check, null) }} else null)
                @Composable
                fun title(id: Int) = Text(stringResource(id), Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                    style = MaterialTheme.typography.labelMedium, color = Fmc.secondary)
                StoreFilter.Sort.entries.forEach { pick(stringResource(it.title), filter.sort == it, filter.copy(sort = it)) }
                HorizontalDivider()
                title(R.string.show)
                StoreFilter.Show.entries.forEach { pick(stringResource(it.title), filter.show == it, filter.copy(show = it)) }
                HorizontalDivider()
                title(R.string.companion)
                pick(stringResource(R.string.any_companion), filter.companion == null, filter.copy(companion = null))
                AppCompanion.entries.forEach { pick(companionTitle(it), filter.companion == it, filter.copy(companion = it)) }
            }
        }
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

/** A row of shelves: a title, See all, and columns of three apps that page sideways. */
@Composable
private fun StoreShelf(model: AppModel, title: String, apps: List<WatchApp>, open: (String) -> Unit, seeAll: () -> Unit) {
    if (apps.isEmpty()) return
    val columns = apps.take(12).chunked(3)
    val state = rememberLazyListState()
    val width = LocalConfiguration.current.screenWidthDp.dp - 64.dp
    Column(Modifier.padding(top = 12.dp)) {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            TextButton(seeAll) { Text(stringResource(R.string.see_all), color = Fmc.secondary, fontWeight = FontWeight.Medium) }
        }
        LazyRow(state = state, flingBehavior = rememberSnapFlingBehavior(state), contentPadding = PaddingValues(horizontal = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            items(columns.size) { c ->
                Column(Modifier.width(width)) {
                    columns[c].forEachIndexed { r, app ->
                        if (r > 0) HorizontalDivider(Modifier.padding(start = 60.dp))
                        StoreRow(model, app, compact = true) { open("store:${app.name}") }
                    }
                }
            }
        }
    }
}

/** One app in a shelf or a list: icon, name, summary, Get. Its page on a tap. */
@Composable
fun StoreRow(model: AppModel, app: WatchApp, compact: Boolean = false, onClick: () -> Unit) {
    val listing = StoreApps.listing(app.name)
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = if (compact) 7.dp else 10.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        AppIcon(app.name, 48.dp)
        Column(Modifier.weight(1f)) {
            Text(app.title, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listing?.let { it.summary.ifEmpty { categoryTitle(it.catalog.category) } } ?: app.detail,
                style = MaterialTheme.typography.bodySmall, color = Fmc.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        if (app.update != null || (app.slot == null && listing?.pkg != null)) GetButton(model, app)
        else if (app.slot != null) Text(stringResource(R.string.installed), style = MaterialTheme.typography.labelLarge, color = Fmc.secondary)
    }
}

/** The Watch faces tab on a watch with figOS: the store's figOS apps that draw the face, as the catalog shows faces. */
@Composable
fun FigosFacesScreen(model: AppModel, open: (String) -> Unit) {
    LaunchedEffect(Unit) { StoreApps.load() }
    val faces = StoreFilter(sort = StoreFilter.Sort.NEWEST).apply(WatchApp.figosFaces(model.listedLoader, liveGrants()))
    InstallErrorDialog(model)
    Column {
        Bar(stringResource(R.string.watch_faces))
        LazyVerticalGrid(GridCells.Adaptive(150.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(faces, key = { it.name }) { app ->
                val l = StoreApps.listing(app.name)
                Surface({ open("store:${app.name}") }, shape = RoundedCornerShape(18.dp), color = MaterialTheme.colorScheme.surface) {
                    Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        FacePreview(l?.screenshots?.firstOrNull() ?: l?.icon, Modifier.fillMaxWidth().padding(bottom = 2.dp))
                        Text(app.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(l?.author.orEmpty(), style = MaterialTheme.typography.bodySmall, color = Fmc.secondary,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        GetButton(model, app)
                    }
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                val note = if (faces.isNotEmpty()) R.string.figos_faces_hold else if (StoreApps.loaded) R.string.no_watch_faces_yet else R.string.loading
                Text(stringResource(note), Modifier.padding(top = if (faces.isEmpty()) 80.dp else 0.dp),
                    style = MaterialTheme.typography.bodySmall, color = Fmc.secondary, textAlign = TextAlign.Center)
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
    AppCategory.WATCH_FACES -> Icons.Default.DateRange
}

val AppCategory.color: Color get() = when (this) {
    AppCategory.HEALTH_FITNESS -> Color(0xFFFF2D55)
    AppCategory.MEDIA_AUDIO -> Color(0xFFAF52DE)
    AppCategory.NAVIGATION_TRANSIT -> Color(0xFF007AFF)
    AppCategory.COMMUNICATION_ASSISTANTS -> Color(0xFF34C759)
    AppCategory.PRODUCTIVITY_UTILITIES -> Color(0xFFFF9500)
    AppCategory.GAMES -> Color(0xFF5856D6)
    AppCategory.WATCH_FACES -> Color(0xFF30B0C7)
}
