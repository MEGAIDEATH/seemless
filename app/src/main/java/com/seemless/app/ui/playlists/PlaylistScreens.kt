package com.seemless.app.ui.playlists

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.PlaylistPlay
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.PlaylistEntity
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.components.ArtworkById
import com.seemless.app.ui.components.EmptyState
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.components.TrackRow
import com.seemless.app.ui.library.PlayShuffleButtons
import com.seemless.app.ui.loop.TrackPicker
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.launch

@Composable
fun PlaylistsScreen(onOpen: (Long) -> Unit, onOpenSmart: (String) -> Unit = {}) {
    val c = LocalContainer.current
    val scope = rememberCoroutineScope()
    val playlists by remember { c.db.playlists().observePlaylists() }.collectAsState(initial = emptyList())
    var creating by remember { mutableStateOf(false) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item { LargeTitle("Playlists") { IconButton(onClick = { creating = true }) { Icon(Icons.Filled.Add, "New playlist") } } }
        item { SmartPlaylistList(onOpenSmart) }
        item { Text("My Playlists", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 20.dp, top = 16.dp, bottom = 4.dp)) }
        if (playlists.isEmpty()) item {
            EmptyState("No playlists yet", "Create a playlist, then add songs from any track's menu.") {
                TextButton(onClick = { creating = true }) { Text("New Playlist") }
            }
        }
        items(playlists, key = { it.id }) { p ->
            Row(Modifier.fillMaxWidth().clickable { onOpen(p.id) }.padding(horizontal = 20.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Filled.PlaylistPlay, null, tint = LocalSeemlessColors.current.accentText, modifier = Modifier.size(32.dp))
                Spacer(Modifier.width(14.dp))
                Text(p.name, style = MaterialTheme.typography.bodyLarge)
            }
            Separator(startPadding = 66.dp)
        }
    }
    if (creating) NameDialog("New Playlist", "") { name ->
        creating = false
        if (name != null) scope.launch { val now = System.currentTimeMillis(); c.db.playlists().insert(PlaylistEntity(name = name, createdAt = now, updatedAt = now)) }
    }
}

@Composable
fun NameDialog(title: String, initial: String, onDone: (String?) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = { onDone(null) },
        title = { Text(title) },
        text = { OutlinedTextField(text, { text = it }, singleLine = true, label = { Text("Name") }) },
        confirmButton = { TextButton(onClick = { onDone(text.trim()) }, enabled = text.isNotBlank()) { Text("Save") } },
        dismissButton = { TextButton(onClick = { onDone(null) }) { Text("Cancel") } },
    )
}

@Composable
fun PlaylistDetailScreen(id: Long, onBack: () -> Unit) {
    val c = LocalContainer.current
    val actions = LocalTrackActions.current
    val scope = rememberCoroutineScope()
    val playlist by remember(id) { c.db.playlists().observePlaylist(id) }.collectAsState(initial = null)
    val tracks by remember(id) { c.db.playlists().observeTracks(id) }.collectAsState(initial = emptyList())
    val entries by remember(id) { c.db.playlists().observeEntries(id) }.collectAsState(initial = emptyList())
    var editing by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var adding by remember { mutableStateOf(false) }
    val byId = remember(tracks) { tracks.associateBy { it.id } }
    val rows = entries.mapNotNull { e -> byId[e.trackId]?.let { e to it } }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                Spacer(Modifier.weight(1f))
                IconButton(onClick = { adding = true }) { Icon(Icons.Filled.Add, "Add songs") }
                IconButton(onClick = { renaming = true }) { Icon(Icons.Filled.Edit, "Rename playlist") }
                IconButton(onClick = { deleting = true }) { Icon(Icons.Filled.Delete, "Delete playlist") }
            }
        }
        item {
            Column(Modifier.padding(horizontal = 20.dp)) {
                Text(playlist?.name ?: "", style = MaterialTheme.typography.headlineMedium)
                Text("${rows.size} songs", style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText)
                PlayShuffleButtons(onPlay = { actions.play(rows.map { it.second }, 0) }, onShuffle = { c.playback.play(rows.map { it.second }, -1, shuffle = true) }, Modifier.fillMaxWidth().padding(vertical = 12.dp))
                com.seemless.app.ui.library.LoopableShuffleButton(rows.map { it.second }, Modifier.padding(bottom = 8.dp))
                com.seemless.app.ui.portable.ExportLoopsButton(com.seemless.app.portable.ExportScope.Playlist(id, playlist?.name ?: "Playlist"), "Export this playlist's loops")
                Row(horizontalArrangement = Arrangement.End, modifier = Modifier.fillMaxWidth()) {
                    TextButton(onClick = { editing = !editing }, enabled = rows.isNotEmpty()) { Text(if (editing) "Done" else "Edit order") }
                }
            }
        }
        if (rows.isEmpty()) item { EmptyState("Empty playlist", "Add songs with the + button or from any track's menu.") }
        itemsIndexed(rows, key = { _, r -> r.first.id }) { i, (entry, t) ->
            if (editing) {
                Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 4.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    ArtworkById(t.id, Modifier.size(44.dp), 44.dp)
                    Spacer(Modifier.width(12.dp))
                    Text(t.title, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    IconButton(onClick = { scope.launch { c.db.playlists().reorder(id, rows.map { it.first.id }.toMutableList().apply { add(i - 1, removeAt(i)) }) } }, enabled = i > 0) { Icon(Icons.Filled.KeyboardArrowUp, "Move up") }
                    IconButton(onClick = { scope.launch { c.db.playlists().reorder(id, rows.map { it.first.id }.toMutableList().apply { add(i + 1, removeAt(i)) }) } }, enabled = i < rows.size - 1) { Icon(Icons.Filled.KeyboardArrowDown, "Move down") }
                    IconButton(onClick = { scope.launch { c.db.playlists().removeAndCompact(id, entry.id) } }) { Icon(Icons.Filled.Close, "Remove from playlist") }
                }
            } else TrackRow(t, onClick = { actions.play(rows.map { it.second }, i) })
            Separator()
        }
    }
    if (renaming) NameDialog("Rename Playlist", playlist?.name ?: "") { n -> renaming = false; if (n != null) scope.launch { c.db.playlists().rename(id, n) } }
    if (deleting) AlertDialog(
        onDismissRequest = { deleting = false }, title = { Text("Delete “${playlist?.name}”?") },
        text = { Text("The songs stay in your library.") },
        confirmButton = { TextButton(onClick = { deleting = false; scope.launch { c.db.playlists().delete(id); onBack() } }) { Text("Delete") } },
        dismissButton = { TextButton(onClick = { deleting = false }) { Text("Cancel") } },
    )
    if (adding) TrackPicker("Add songs", onDismiss = { adding = false }) { ids -> adding = false; scope.launch { c.db.playlists().append(id, ids) } }
}

/** "Add to playlist…" chooser used by every track menu. */
@Composable
fun AddToPlaylistDialog(track: TrackEntity, onDismiss: () -> Unit) {
    val c = LocalContainer.current
    val scope = rememberCoroutineScope()
    val playlists by remember { c.db.playlists().observePlaylists() }.collectAsState(initial = emptyList())
    var creating by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Add to Playlist") },
        text = {
            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                item {
                    Text("New Playlist…", color = LocalSeemlessColors.current.accentText, modifier = Modifier.fillMaxWidth().clickable { creating = true }.padding(vertical = 12.dp))
                }
                items(playlists, key = { it.id }) { p ->
                    Text(p.name, Modifier.fillMaxWidth().clickable { scope.launch { c.db.playlists().append(p.id, listOf(track.id)) }; onDismiss() }.padding(vertical = 12.dp))
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
    if (creating) NameDialog("New Playlist", "") { n ->
        creating = false
        if (n != null) scope.launch {
            val now = System.currentTimeMillis()
            val id = c.db.playlists().insert(PlaylistEntity(name = n, createdAt = now, updatedAt = now))
            c.db.playlists().append(id, listOf(track.id))
            onDismiss()
        }
    }
}
