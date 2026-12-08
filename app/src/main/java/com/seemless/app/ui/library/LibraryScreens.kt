package com.seemless.app.ui.library

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Sort
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.scan.ScanScope
import com.seemless.app.ui.components.ArtworkById
import com.seemless.app.ui.components.Artwork
import com.seemless.app.ui.components.EmptyState
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.components.TrackRow
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.scan.ScanMode
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

enum class LibraryTab(val label: String) { PLAYLISTS("Playlists"), ARTISTS("Artists"), ALBUMS("Albums"), SONGS("Songs"), GENRES("Genres"), FOLDERS("Folders") }

enum class SongSort(val label: String) { TITLE("Title"), ARTIST("Artist"), ALBUM("Album"), ADDED("Recently added"), DURATION("Duration"), SKIPS("Most skipped") }

sealed interface LibraryDest {
    data class Album(val album: String, val artist: String) : LibraryDest
    data class Artist(val name: String) : LibraryDest
    data class Genre(val name: String) : LibraryDest
    data class Folder(val path: String) : LibraryDest
}

@Composable
fun LibraryScreen(onOpen: (LibraryDest) -> Unit, onSettings: () -> Unit, empty: @Composable () -> Unit, onOpenPlaylist: (Long) -> Unit = {}, onSearch: () -> Unit = {}, initialTab: LibraryTab = LibraryTab.SONGS, onOpenSmart: (String) -> Unit = {}) {
    val c = LocalContainer.current
    var tab by rememberSaveable { mutableStateOf(initialTab) }
    val count by remember { c.db.tracks().observeCount() }.collectAsState(initial = -1)
    Column(Modifier.fillMaxSize()) {
        LargeTitle("Library") {
            IconButton(onClick = onSearch) { Icon(Icons.Filled.Search, "Search") }
            IconButton(onClick = onSettings) { Icon(Icons.Filled.Settings, "Settings") }
        }
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LibraryTab.entries.forEach { t -> FilterChip(selected = tab == t, onClick = { tab = t }, label = { Text(t.label) }) }
        }
        if (count == 0) { empty(); return@Column }
        when (tab) {
            LibraryTab.SONGS -> SongsList()
            LibraryTab.ALBUMS -> AlbumsGrid(onOpen)
            LibraryTab.ARTISTS -> ArtistsList(onOpen)
            LibraryTab.PLAYLISTS -> com.seemless.app.ui.playlists.PlaylistsScreen(onOpen = onOpenPlaylist, onOpenSmart = onOpenSmart)
            LibraryTab.GENRES -> SimpleList(remember { c.db.tracks().observeGenres() }, { it.genre }, { "${it.trackCount} songs" }, { it.firstTrackId }) { onOpen(LibraryDest.Genre(it.genre)) }
            LibraryTab.FOLDERS -> SimpleList(remember { c.db.tracks().observeFolders() }, { it.folder.trimEnd('/').ifEmpty { "(root)" } }, { "${it.trackCount} songs" }, { null }) { onOpen(LibraryDest.Folder(it.folder)) }
        }
    }
}

@Composable
private fun SongsList() {
    val c = LocalContainer.current
    val actions = LocalTrackActions.current
    val all by remember { c.db.tracks().observeAll() }.collectAsState(initial = emptyList())
    val looped by remember { c.db.loops().observeTracksWithSavedLoops() }.collectAsState(initial = emptyList())
    val loopSet = remember(looped) { looped.toHashSet() }
    var sort by rememberSaveable { mutableStateOf(SongSort.TITLE) }
    var menu by remember { mutableStateOf(false) }
    val sorted = remember(all, sort) {
        when (sort) {
            SongSort.TITLE -> all
            SongSort.ARTIST -> all.sortedWith(compareBy({ it.artist?.lowercase() }, { it.title.lowercase() }))
            SongSort.ALBUM -> all.sortedWith(compareBy({ it.album?.lowercase() }, { it.discNumber ?: 0 }, { it.trackNumber ?: 0 }))
            SongSort.ADDED -> all.sortedByDescending { it.dateAdded }
            SongSort.DURATION -> all.sortedByDescending { it.durationMs }
            SongSort.SKIPS -> all.sortedByDescending { it.skipCount }
        }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                PlayShuffleButtons(onPlay = { actions.play(sorted, 0) }, onShuffle = { c.playback.play(sorted, -1, shuffle = true) }, Modifier.weight(1f))
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.AutoMirrored.Filled.Sort, "Sort: ${sort.label}") }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        SongSort.entries.forEach { s -> DropdownMenuItem(text = { Text(s.label + if (s == sort) "  ✓" else "") }, onClick = { sort = s; menu = false }) }
                    }
                }
            }
            LoopableShuffleButton(all, Modifier.padding(horizontal = 16.dp))
        }
        itemsIndexed(sorted, key = { _, t -> t.id }) { i, t ->
            val trailing: (@Composable () -> Unit)? = if (sort == SongSort.SKIPS && t.skipCount > 0) {
                { Text("${t.skipCount} skips", style = MaterialTheme.typography.labelSmall, color = LocalSeemlessColors.current.secondaryText) }
            } else null
            TrackRow(t, onClick = { actions.play(sorted, i) }, hasLoop = t.id in loopSet, trailing = trailing)
            Separator()
        }
    }
}

/** "Loopable tracks only" shuffle for a list of songs, with the number of eligible songs. */
@Composable
fun LoopableShuffleButton(tracks: List<com.seemless.app.data.db.TrackEntity>, modifier: Modifier = Modifier) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var message by remember { mutableStateOf<String?>(null) }
    val selection by androidx.compose.runtime.produceState<com.seemless.core.playback.LoopableSelection?>(null, tracks) { value = c.playback.loopableSelection(tracks) }
    Column(modifier) {
        androidx.compose.material3.OutlinedButton(
            onClick = { scope.launch { val s = c.playback.playLoopable(tracks); message = if (s.enough) null else s.summary } },
            modifier = Modifier.fillMaxWidth(),
        ) {
            Icon(Icons.Filled.Shuffle, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp))
            Text("Shuffle loopable" + (selection?.let { " (${it.eligible.size})" } ?: ""))
        }
        (message ?: selection?.takeIf { it.total > 0 }?.summary)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText) }
    }
}

@Composable
fun PlayShuffleButtons(onPlay: () -> Unit, onShuffle: () -> Unit, modifier: Modifier = Modifier) {
    val colors = LocalSeemlessColors.current
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Button(onClick = onPlay, modifier = Modifier.weight(1f), contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp), colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh, contentColor = colors.accentText)) {
            Icon(Icons.Filled.PlayArrow, null, Modifier.size(20.dp)); Spacer(Modifier.width(4.dp)); Text("Play", fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
        }
        Button(onClick = onShuffle, modifier = Modifier.weight(1f), contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp), colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh, contentColor = colors.accentText)) {
            Icon(Icons.Filled.Shuffle, null, Modifier.size(20.dp)); Spacer(Modifier.width(4.dp)); Text("Shuffle", fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
        }
    }
}

@Composable
private fun AlbumsGrid(onOpen: (LibraryDest) -> Unit) {
    val c = LocalContainer.current
    val all by remember { c.db.tracks().observeAlbums() }.collectAsState(initial = emptyList())
    val favKeys by remember { c.db.favorites().observeKeys(com.seemless.app.data.db.FavoriteKeys.ALBUM) }.collectAsState(initial = emptyList())
    var onlyFav by rememberSaveable { mutableStateOf(false) }
    val albums = if (onlyFav) all.filter { com.seemless.app.data.db.FavoriteKeys.album(it.album, it.artist) in favKeys } else all
    val colors = LocalSeemlessColors.current
    LazyVerticalGrid(GridCells.Adaptive(160.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 140.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item(span = { GridItemSpan(maxLineSpan) }) { FavoritesOnlyChip(onlyFav, favKeys.size) { onlyFav = it } }
        items(albums, key = { it.album + "\u001f" + it.artist }) { a ->
            Column(Modifier.clickable { onOpen(LibraryDest.Album(a.album, a.artist ?: "")) }) {
                ArtworkById(a.firstTrackId, Modifier.fillMaxWidth().aspectRatio(1f), 180.dp, 8.dp)
                Spacer(Modifier.height(6.dp))
                Text(a.album, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(a.artist ?: "Unknown Artist", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (albums.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
            if (onlyFav) EmptyState("No favourite albums", "Open an album and tap the heart to add it here.")
            else EmptyState("No albums", "Tracks without album tags appear under Songs.")
        }
    }
}

@Composable
private fun FavoritesOnlyChip(on: Boolean, count: Int, onChange: (Boolean) -> Unit) {
    Row(Modifier.padding(vertical = 4.dp)) {
        FilterChip(selected = on, onClick = { onChange(!on) }, label = { Text(if (count > 0) "Favourites only ($count)" else "Favourites only") },
            leadingIcon = { Icon(if (on) Icons.Filled.Favorite else Icons.Filled.FavoriteBorder, null, Modifier.size(18.dp)) })
    }
}

@Composable
private fun ArtistsList(onOpen: (LibraryDest) -> Unit) {
    val c = LocalContainer.current
    val all by remember { c.db.tracks().observeArtists() }.collectAsState(initial = emptyList())
    val favKeys by remember { c.db.favorites().observeKeys(com.seemless.app.data.db.FavoriteKeys.ARTIST) }.collectAsState(initial = emptyList())
    var onlyFav by rememberSaveable { mutableStateOf(false) }
    val list = if (onlyFav) all.filter { com.seemless.app.data.db.FavoriteKeys.artist(it.artist) in favKeys } else all
    Column(Modifier.fillMaxSize()) {
        Box(Modifier.padding(horizontal = 16.dp)) { FavoritesOnlyChip(onlyFav, favKeys.size) { onlyFav = it } }
        if (onlyFav && list.isEmpty()) EmptyState("No favourite artists", "Open an artist and tap the heart to add them here.")
        else SimpleItems(list, { it.artist }, { "${it.albumCount} albums · ${it.trackCount} songs" }, { it.firstTrackId }) { onOpen(LibraryDest.Artist(it.artist)) }
    }
}

@Composable
private fun <T> SimpleList(source: Flow<List<T>>, title: (T) -> String, subtitle: (T) -> String, artId: (T) -> Long?, onClick: (T) -> Unit) {
    val list by source.collectAsState(initial = emptyList())
    SimpleItems(list, title, subtitle, artId, onClick)
}

@Composable
private fun <T> SimpleItems(list: List<T>, title: (T) -> String, subtitle: (T) -> String, artId: (T) -> Long?, onClick: (T) -> Unit) {
    val colors = LocalSeemlessColors.current
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        items(list) { it ->
            Row(Modifier.fillMaxWidth().clickable { onClick(it) }.padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                val id = artId(it)
                if (id != null) ArtworkById(id, Modifier.size(48.dp), 48.dp, 24.dp) else Icon(Icons.Filled.Folder, null, Modifier.size(48.dp).padding(8.dp), tint = colors.accentText)
                Spacer(Modifier.width(12.dp))
                Column {
                    Text(title(it), style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(subtitle(it), style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
            }
            Separator()
        }
    }
}

/** Album, artist, genre and folder pages share one layout. */
@Composable
fun CollectionScreen(dest: LibraryDest, onBack: () -> Unit, onOpenScan: () -> Unit) {
    val c = LocalContainer.current
    val actions = LocalTrackActions.current
    val colors = LocalSeemlessColors.current
    val scope = rememberCoroutineScope()
    val flow = remember(dest) {
        when (dest) {
            is LibraryDest.Album -> c.db.tracks().observeAlbum(dest.album, dest.artist)
            is LibraryDest.Artist -> c.db.tracks().observeArtist(dest.name)
            is LibraryDest.Genre -> c.db.tracks().observeGenre(dest.name)
            is LibraryDest.Folder -> kotlinx.coroutines.flow.flow { emit(c.db.tracks().inFolder(dest.path).filter { it.folder == dest.path }) }
        }
    }
    val tracks by flow.collectAsState(initial = emptyList())
    val looped by remember { c.db.loops().observeTracksWithSavedLoops() }.collectAsState(initial = emptyList())
    var menu by remember { mutableStateOf(false) }
    val pickImage = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        val first = tracks.firstOrNull()
        if (uri != null && first != null) scope.launch { c.artwork.setManual(first, uri) }
    }
    val title = when (dest) {
        is LibraryDest.Album -> dest.album
        is LibraryDest.Artist -> dest.name
        is LibraryDest.Genre -> dest.name
        is LibraryDest.Folder -> dest.path.trimEnd('/').substringAfterLast('/').ifEmpty { dest.path }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                Spacer(Modifier.weight(1f))
                val fav = when (dest) {
                    is LibraryDest.Album -> com.seemless.app.data.db.FavoriteKeys.ALBUM to com.seemless.app.data.db.FavoriteKeys.album(dest.album, dest.artist)
                    is LibraryDest.Artist -> com.seemless.app.data.db.FavoriteKeys.ARTIST to com.seemless.app.data.db.FavoriteKeys.artist(dest.name)
                    else -> null
                }
                if (fav != null) {
                    val isFav by remember(fav) { c.db.favorites().observeIs(fav.first, fav.second) }.collectAsState(initial = 0)
                    val what = if (dest is LibraryDest.Album) "album" else "artist"
                    IconButton(onClick = {
                        scope.launch {
                            if (isFav > 0) c.db.favorites().remove(fav.first, fav.second)
                            else c.db.favorites().add(com.seemless.app.data.db.FavoriteGroupEntity(fav.first, fav.second, System.currentTimeMillis()))
                        }
                    }) { Icon(if (isFav > 0) Icons.Filled.Favorite else Icons.Filled.FavoriteBorder, if (isFav > 0) "Remove $what from favourites" else "Add $what to favourites") }
                }
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, "More") }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text("Find loops in these tracks") }, leadingIcon = { Icon(Icons.Filled.AllInclusive, null) }, onClick = {
                            menu = false
                            scope.launch {
                                val s = when (dest) {
                                    is LibraryDest.Album -> ScanScope.Album(dest.album, dest.artist)
                                    is LibraryDest.Folder -> ScanScope.Folder(dest.path)
                                    else -> ScanScope.Tracks(tracks.map { it.id })
                                }
                                c.scanManager.start(s, ScanMode.MISSING_ONLY)
                                onOpenScan()
                            }
                        })
                        if (dest is LibraryDest.Album) {
                            DropdownMenuItem(text = { Text("Choose artwork…") }, leadingIcon = { Icon(Icons.Filled.Image, null) }, onClick = {
                                menu = false; pickImage.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                            })
                            DropdownMenuItem(text = { Text("Use embedded artwork") }, onClick = {
                                menu = false; tracks.firstOrNull()?.let { scope.launch { c.artwork.clearManual(it) } }
                            })
                        }
                    }
                }
            }
        }
        item {
            Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                when (dest) {
                    is LibraryDest.Album -> Artwork(tracks.firstOrNull(), Modifier.size(240.dp), 240.dp, 10.dp, allowOnline = true)
                    is LibraryDest.Artist -> Icon(Icons.Filled.Person, null, Modifier.size(120.dp), tint = colors.tertiaryText)
                    else -> Icon(Icons.Filled.Folder, null, Modifier.size(96.dp), tint = colors.accentText)
                }
                Spacer(Modifier.height(12.dp))
                Text(title, style = MaterialTheme.typography.headlineSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val sub = when (dest) {
                    is LibraryDest.Album -> listOfNotNull(dest.artist.ifEmpty { null }, tracks.mapNotNull { it.year }.maxOrNull()?.toString()).joinToString(" · ")
                    else -> null
                }
                if (!sub.isNullOrEmpty()) Text(sub, style = MaterialTheme.typography.bodyLarge, color = colors.accentText)
                Text("${tracks.size} songs, ${formatDuration(tracks.sumOf { it.durationMs })}", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Spacer(Modifier.height(12.dp))
                PlayShuffleButtons(onPlay = { actions.play(tracks, 0) }, onShuffle = { c.playback.play(tracks, -1, shuffle = true) }, Modifier.fillMaxWidth())
                LoopableShuffleButton(tracks, Modifier.padding(top = 8.dp))
                if (dest is LibraryDest.Album && tracks.isNotEmpty()) {
                    com.seemless.app.ui.portable.ExportLoopsButton(
                        com.seemless.app.portable.ExportScope.Album(tracks.first().albumKey, title), "Export this album's loops",
                    )
                } else if (tracks.isNotEmpty()) {
                    com.seemless.app.ui.portable.ExportLoopsButton(
                        com.seemless.app.portable.ExportScope.Tracks(tracks.map { it.id }, title), "Export these songs' loops",
                    )
                }
                Spacer(Modifier.height(8.dp))
            }
        }
        itemsIndexed(tracks, key = { _, t -> t.id }) { i, t ->
            TrackRow(t, onClick = { actions.play(tracks, i) }, showArtwork = dest !is LibraryDest.Album, leadingNumber = if (dest is LibraryDest.Album) (t.trackNumber ?: (i + 1)) else null, hasLoop = t.id in looped)
            Separator(startPadding = if (dest is LibraryDest.Album) 48.dp else 80.dp)
        }
    }
}

/** Used by search results (tracks matching a query). */
@Composable
fun TrackList(tracks: List<TrackEntity>) {
    val actions = LocalTrackActions.current
    Column { tracks.forEachIndexed { i, t -> TrackRow(t, onClick = { actions.play(tracks, i) }); Separator() } }
}
