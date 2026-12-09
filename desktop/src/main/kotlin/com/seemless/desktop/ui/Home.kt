package com.seemless.desktop.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.desktop.data.Database
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Something to open when the Albums or Playlists screen appears (set by Home). */
object OpenRequest {
    var album: String? = null
    var playlist: Long? = null
}

private val HOME_CHOICES = listOf(Section.PLAYLISTS, Section.ARTISTS, Section.ALBUMS, Section.SONGS)
private const val HOME_KEY = "home_items"

fun homeItems(raw: String?): List<Section> =
    (raw ?: "PLAYLISTS,ARTISTS,ALBUMS,SONGS").split(',').mapNotNull { n -> HOME_CHOICES.firstOrNull { it.name == n.trim() } }.distinct()

/** Home: "Library" with its sections (changed with "..." → Edit), then the newest albums and playlists. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun HomeScreen(onSection: (Section) -> Unit) {
    val s = LocalServices.current
    val tracks = tracksState()
    var tick by remember { mutableIntStateOf(0) }
    val items = remember(tick) { homeItems(s.db.setting(HOME_KEY)) }
    val recent by produceState(emptyList<Database.RecentItem>(), tracks, tick) { value = withContext(Dispatchers.IO) { s.db.recentAlbumsAndPlaylists(24) } }
    var menu by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Row(Modifier.fillMaxWidth().padding(end = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { Title("Library") }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreHoriz, "More") }
                DropdownMenu(menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text("Edit") }, onClick = { menu = false; editing = true })
                    DropdownMenuItem(text = { Text("Settings") }, onClick = { menu = false; onSection(Section.SETTINGS) })
                }
            }
        }
        if (tracks.isEmpty()) {
            Column(Modifier.padding(28.dp)) {
                Text("Add a music folder to start.")
                Button(onClick = { chooseFolder()?.let { s.db.addFolder(it.absolutePath); scanAsync(s) } }) { Text("Add music folder") }
            }
            return@Column
        }
        Column(Modifier.widthIn(max = 720.dp).padding(horizontal = 16.dp)) {
            items.forEach { sec ->
                Row(Modifier.fillMaxWidth().clickable { onSection(sec) }.padding(horizontal = 12.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(sec.icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(26.dp))
                    Spacer(Modifier.width(16.dp))
                    Text(sec.title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                HorizontalDivider(Modifier.padding(start = 54.dp))
            }
        }
        if (recent.isNotEmpty()) {
            Text("Recently Added", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(start = 28.dp, top = 24.dp, bottom = 8.dp))
            FlowRow(Modifier.padding(horizontal = 28.dp), horizontalArrangement = Arrangement.spacedBy(18.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                recent.forEach { r ->
                    val art = remember(r.artTrackId) { r.artTrackId?.let { s.db.track(it) } }
                    Column(Modifier.width(160.dp).clickable {
                        if (r.kind == "playlist") { OpenRequest.playlist = r.key.toLongOrNull(); onSection(Section.PLAYLISTS) }
                        else { OpenRequest.album = art?.let { it.displayAlbum + "\u0001" + (it.albumArtist ?: it.displayArtist) }; onSection(Section.ALBUMS) }
                    }) {
                        Artwork(art, 160.dp, 8.dp)
                        Text(r.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 6.dp))
                        r.subtitle?.takeIf { it.isNotBlank() }?.let { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
            }
        }
        Spacer(Modifier.size(24.dp))
    }

    if (editing) {
        val order = remember { mutableStateListOf<Section>().apply { addAll(items); addAll(HOME_CHOICES.filter { it !in items }) } }
        val shown = remember { mutableStateListOf<Section>().apply { addAll(items) } }
        AlertDialog(
            onDismissRequest = { editing = false },
            title = { Text("Edit Library") },
            text = {
                Column {
                    order.forEachIndexed { i, t ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(t in shown, { on -> if (on) shown += t else shown -= t })
                            Icon(t.icon, null, modifier = Modifier.size(20.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(t.title, modifier = Modifier.width(160.dp))
                            IconButton(onClick = { order.removeAt(i); order.add(i - 1, t) }, enabled = i > 0) { Icon(Icons.Filled.ArrowUpward, "Move ${t.title} up") }
                            IconButton(onClick = { order.removeAt(i); order.add(i + 1, t) }, enabled = i < order.size - 1) { Icon(Icons.Filled.ArrowDownward, "Move ${t.title} down") }
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { s.db.setSetting(HOME_KEY, order.filter { it in shown }.joinToString(",") { it.name }); editing = false; tick++ }) { Text("Done") } },
            dismissButton = { TextButton(onClick = { editing = false }) { Text("Cancel") } },
        )
    }
}
