package com.seemless.app.ui.home

import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Category
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.RecentItem
import com.seemless.app.ui.components.ArtworkById
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.SectionHeader
import com.seemless.app.ui.library.LibraryTab
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.launch

private fun LibraryTab.icon(): ImageVector = when (this) {
    LibraryTab.PLAYLISTS -> Icons.AutoMirrored.Filled.QueueMusic
    LibraryTab.ARTISTS -> Icons.Filled.Person
    LibraryTab.ALBUMS -> Icons.Filled.Album
    LibraryTab.SONGS -> Icons.Filled.MusicNote
    LibraryTab.GENRES -> Icons.Filled.Category
    LibraryTab.FOLDERS -> Icons.Filled.Folder
}

fun parseHomeItems(s: String): List<LibraryTab> =
    s.split(',').mapNotNull { n -> LibraryTab.entries.firstOrNull { it.name == n.trim() } }.distinct()

/** Home: "Library" with its sections (changed with "..." → Edit), then the newest albums and playlists. */
@Composable
fun HomeScreen(
    onOpenTab: (LibraryTab) -> Unit,
    onOpenAlbum: (album: String, artist: String) -> Unit,
    onOpenPlaylist: (Long) -> Unit,
    onSettings: () -> Unit,
    empty: @Composable () -> Unit,
) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val scope = rememberCoroutineScope()
    val settings by c.settings.settings.collectAsState(initial = null)
    val count by remember { c.db.tracks().observeCount() }.collectAsState(initial = -1)
    val recent by remember { c.db.tracks().observeRecentAlbumsAndPlaylists(24) }.collectAsState(initial = emptyList())
    val items = parseHomeItems(settings?.homeItems ?: "PLAYLISTS,ARTISTS,ALBUMS,SONGS")
    var menu by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf(false) }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item {
            LargeTitle("Library") {
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreHoriz, "More") }
                    DropdownMenu(menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text("Edit") }, onClick = { menu = false; editing = true })
                        DropdownMenuItem(text = { Text("Settings") }, onClick = { menu = false; onSettings() })
                    }
                }
            }
        }
        if (count == 0) { item { empty() }; return@LazyColumn }
        items(items, key = { "tab-" + it.name }) { tab ->
            Column {
                Row(
                    Modifier.fillMaxWidth().clickable { onOpenTab(tab) }.padding(horizontal = 20.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(tab.icon(), null, tint = colors.accentText, modifier = Modifier.size(26.dp))
                    Spacer(Modifier.width(16.dp))
                    Text(tab.label, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = colors.secondaryText)
                }
                HorizontalDivider(Modifier.padding(start = 62.dp))
            }
        }
        if (recent.isNotEmpty()) {
            item { Spacer(Modifier.height(16.dp)); SectionHeader("Recently Added") }
            items(recent.chunked(2), key = { row -> row.joinToString("|") { it.kind + it.key + it.title } }) { row ->
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    row.forEach { r ->
                        RecentTile(r, Modifier.weight(1f)) {
                            if (r.kind == "playlist") r.key.toLongOrNull()?.let(onOpenPlaylist) else onOpenAlbum(r.title, r.key)
                        }
                    }
                    if (row.size == 1) Spacer(Modifier.weight(1f))
                }
            }
        }
    }

    if (editing) EditHomeDialog(items, onDismiss = { editing = false }) { chosen ->
        editing = false
        scope.launch { c.settings.update { it.copy(homeItems = chosen.joinToString(",") { t -> t.name }) } }
    }
}

@Composable
private fun RecentTile(r: RecentItem, modifier: Modifier, onClick: () -> Unit) {
    val colors = LocalSeemlessColors.current
    Column(modifier.clickable(onClick = onClick)) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f)) {
            ArtworkById(r.artTrackId ?: -1L, Modifier.fillMaxSize(), 180.dp, 8.dp)
        }
        Spacer(Modifier.height(6.dp))
        Text(r.title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        r.subtitle?.takeIf { it.isNotBlank() }?.let {
            Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** Choose which library sections Home shows and their order. */
@Composable
private fun EditHomeDialog(current: List<LibraryTab>, onDismiss: () -> Unit, onSave: (List<LibraryTab>) -> Unit) {
    val order = remember { mutableStateListOf<LibraryTab>().apply { addAll(current); addAll(LibraryTab.entries.filter { it !in current }) } }
    val shown = remember { mutableStateListOf<LibraryTab>().apply { addAll(current) } }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Edit Library") },
        text = {
            Column {
                order.forEachIndexed { i, t ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(t in shown, { on -> if (on) shown += t else shown -= t })
                        Icon(t.icon(), null, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(t.label, modifier = Modifier.weight(1f))
                        IconButton(onClick = { if (i > 0) { order.removeAt(i); order.add(i - 1, t) } }, enabled = i > 0) { Icon(Icons.Filled.ArrowUpward, "Move ${t.label} up") }
                        IconButton(onClick = { if (i < order.size - 1) { order.removeAt(i); order.add(i + 1, t) } }, enabled = i < order.size - 1) { Icon(Icons.Filled.ArrowDownward, "Move ${t.label} down") }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { onSave(order.filter { it in shown }) }) { Text("Done") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
