package com.seemless.desktop.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.key
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.seemless.core.portable.ImportAction
import com.seemless.core.portable.ImportPlan
import com.seemless.core.portable.LoopArchive
import com.seemless.core.recap.AchievementState
import com.seemless.core.recap.PeriodRecap
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.recap.Tally
import com.seemless.core.scrobble.ScrobbleService
import com.seemless.desktop.data.DTrack
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.awt.FileDialog
import java.awt.Frame
import java.io.File
import java.time.LocalDate
import javax.swing.JFileChooser

@Composable
fun Title(text: String, sub: String? = null) {
    Column(Modifier.padding(start = 28.dp, top = 24.dp, bottom = 12.dp)) {
        Text(text, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        sub?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
    }
}

/** Library contents, refreshed whenever something changes (scan, edits). */
@Composable
fun tracksState(): List<DTrack> {
    val s = LocalServices.current
    val tick by Refresh.tick.collectAsState()
    return produceState(emptyList<DTrack>(), tick) { value = withContext(Dispatchers.IO) { s.db.tracks() } }.value
}

object Refresh { val tick = kotlinx.coroutines.flow.MutableStateFlow(0); fun bump() { tick.value++ } }

@Composable
fun TrackList(tracks: List<DTrack>, header: (@Composable () -> Unit)? = null) {
    val s = LocalServices.current
    val loopable by produceState(emptySet<Long>(), tracks) { value = withContext(Dispatchers.IO) { s.loops.loopableIds() } }
    var editing by remember { mutableStateOf<DTrack?>(null) }
    editing?.let { e -> EditDetailsDialog(e) { editing = null; Refresh.bump() } }
    LazyColumn(Modifier.fillMaxSize().padding(horizontal = 20.dp)) {
        header?.let { item { it() } }
        itemsIndexed(tracks, key = { _, t -> t.id }) { i, t ->
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).clickable { s.player.play(tracks, i) }.padding(horizontal = 8.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Artwork(t, 40.dp)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(listOfNotNull(t.displayArtist, t.album).joinToString(" · "), maxLines = 1, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (t.unloopable) Text("Unloopable", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(end = 10.dp))
                else if (t.id in loopable) Text("∞", color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(end = 10.dp))
                Text(listOfNotNull(t.codec, t.sampleRate?.let { "${it / 1000.0} kHz" }).joinToString(" · "), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.width(140.dp))
                Text(fmt(t.durationMs), style = MaterialTheme.typography.bodySmall, modifier = Modifier.width(50.dp))
                if (!t.playable) Text("Cannot play", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.labelSmall)
                TextButton(onClick = { s.player.playNext(t) }) { Text("Next") }
                TextButton(onClick = { editing = t }) { Text("Edit") }
            }
        }
    }
}

/** Edit a song's details; optionally write them into the file (a copy of the original is kept for undo). */
@Composable
fun EditDetailsDialog(t: DTrack, onClose: () -> Unit) {
    val s = LocalServices.current
    val md = s.metadata
    val fields = remember(t.id) { androidx.compose.runtime.mutableStateMapOf<com.seemless.core.metadata.TagField, String>().apply { com.seemless.core.metadata.TagField.entries.forEach { put(it, md.valueOf(t, it)) } } }
    var msg by remember { mutableStateOf<String?>(null) }
    var matches by remember { mutableStateOf<List<com.seemless.core.metadata.RecognitionMatch>?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val last = remember(t.id, msg) { md.lastEdit(t.id) }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text("Edit details · ${t.file.name}") },
        text = {
            Column(Modifier.width(520.dp).verticalScroll(rememberScrollState())) {
                for (f in com.seemless.core.metadata.TagField.entries)
                    OutlinedTextField(fields[f].orEmpty(), { fields[f] = it }, label = { Text(f.name.lowercase().replace('_', ' ').replaceFirstChar { it.uppercase() }) }, singleLine = true, modifier = Modifier.fillMaxWidth())
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TextButton(enabled = !busy, onClick = {
                        busy = true; msg = null
                        scope.launch {
                            matches = withContext(Dispatchers.IO) {
                                runCatching { md.identify(t, fields[com.seemless.core.metadata.TagField.TITLE].orEmpty().ifBlank { t.file.nameWithoutExtension }, fields[com.seemless.core.metadata.TagField.ARTIST]?.ifBlank { null }) }
                                    .onFailure { msg = "Identification failed: ${it.message}" }.getOrNull()
                            }
                            busy = false
                        }
                    }) { Text("Identify song") }
                    Text(if (md.fingerprintAvailable) "Sends a fingerprint (not audio) to AcoustID and the title/artist to MusicBrainz"
                        else "Sends the title/artist and length to MusicBrainz (fingerprints need Chromaprint's fpcalc and an AcoustID key in Settings)",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                matches?.let { list ->
                    if (list.isEmpty()) Text("No matches")
                    list.take(8).forEach { m ->
                        Column(Modifier.fillMaxWidth().clickable {
                            fields[com.seemless.core.metadata.TagField.TITLE] = m.title
                            m.artist?.let { fields[com.seemless.core.metadata.TagField.ARTIST] = it }
                            m.album?.let { fields[com.seemless.core.metadata.TagField.ALBUM] = it }
                            m.year?.let { fields[com.seemless.core.metadata.TagField.YEAR] = it.toString() }
                            m.trackNumber?.let { fields[com.seemless.core.metadata.TagField.TRACK] = it.toString() }
                            matches = null; msg = "Filled in from ${m.provider}. Check, then save."
                        }.padding(vertical = 4.dp)) {
                            Text(m.title + (m.artist?.let { " — $it" } ?: ""), fontWeight = FontWeight.SemiBold)
                            Text("${m.releaseInfo ?: ""} · ${m.provider} · ${(m.confidence * 100).toInt()} % · ${m.recordingId}", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
                msg?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                if (last != null) TextButton(onClick = { runCatching { md.undo(t) }.onSuccess { onClose() }.onFailure { msg = it.message } }) {
                    Text(if (last.second.isNotEmpty()) "Undo last edit (restores the original file)" else "Undo last edit")
                }
            }
        },
        confirmButton = {
            Row {
                if (md.canWriteFile(t)) TextButton(onClick = { runCatching { md.saveToFile(t, fields.toMap()) }.onSuccess { onClose() }.onFailure { msg = it.message ?: "Could not write the file" } }) { Text("Save into the file") }
                Button(onClick = { md.saveToLibrary(t, fields.toMap()); onClose() }) { Text("Save") }
            }
        },
        dismissButton = { TextButton(onClick = onClose) { Text("Cancel") } },
    )
}

@Composable
fun PlayButtons(tracks: List<DTrack>, exportScope: LoopArchive.Scope? = null) {
    val s = LocalServices.current
    var msg by remember { mutableStateOf<String?>(null) }
    val sel by produceState<com.seemless.core.playback.LoopableSelection?>(null, tracks) { value = withContext(Dispatchers.IO) { s.player.loopableSelection(tracks) } }
    Row(Modifier.padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        Button(onClick = { s.player.play(tracks, 0) }, enabled = tracks.isNotEmpty()) { Text("Play") }
        OutlinedButton(onClick = { s.player.play(tracks, -1, shuffle = true) }, enabled = tracks.isNotEmpty()) { Text("Shuffle") }
        OutlinedButton(onClick = { val r = s.player.playLoopable(tracks); msg = if (r.enough) null else r.summary }) { Text("Shuffle loopable (${sel?.eligible?.size ?: 0})") }
        if (exportScope != null) TextButton(onClick = {
            saveFile("Seemless loops - ${exportScope.name ?: "library"}.zip")?.let { f -> msg = "Exported ${s.portability.export(tracks, exportScope, f)} songs to ${f.name}" }
        }) { Text("Export loops") }
    }
    (msg ?: sel?.takeIf { it.total > 0 }?.summary)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
}

fun saveFile(name: String): File? {
    val d = FileDialog(null as Frame?, "Save", FileDialog.SAVE).apply { file = name; isVisible = true }
    return d.file?.let { File(d.directory, it) }
}

fun openFile(): File? {
    val d = FileDialog(null as Frame?, "Open", FileDialog.LOAD).apply { isVisible = true }
    return d.file?.let { File(d.directory, it) }
}

// ---------------------------------------------------------------------- library screens

@Composable
fun HomeScreen(onSection: (Section) -> Unit) {
    val s = LocalServices.current
    val tracks = tracksState()
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Title("Listen Now", "${tracks.size} songs")
        if (tracks.isEmpty()) Column(Modifier.padding(28.dp)) {
            Text("Add a music folder to start.")
            Button(onClick = { chooseFolder()?.let { s.db.addFolder(it.absolutePath); scanAsync(s) } }) { Text("Add music folder") }
        } else {
            Column(Modifier.padding(horizontal = 28.dp)) { PlayButtons(tracks) }
            Text("Recently added", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 28.dp, top = 16.dp))
            Row(Modifier.padding(start = 28.dp, top = 8.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                tracks.sortedByDescending { it.id }.distinctBy { it.album }.take(6).forEach { t ->
                    Column(Modifier.width(150.dp).clickable { s.player.play(tracks.filter { it.album == t.album }, 0) }) {
                        Artwork(t, 150.dp, 8.dp)
                        Text(t.displayAlbum, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
                        Text(t.displayArtist, maxLines = 1, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            TextButton(onClick = { onSection(Section.RECAP) }, modifier = Modifier.padding(start = 20.dp, top = 12.dp)) { Text("Your listening recap →") }
        }
    }
}

fun chooseFolder(): File? {
    val c = JFileChooser().apply { fileSelectionMode = JFileChooser.DIRECTORIES_ONLY; dialogTitle = "Choose a music folder" }
    return if (c.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) c.selectedFile else null
}

fun scanAsync(s: com.seemless.desktop.AppServices) {
    Thread({ runCatching { s.library.scan() }; Refresh.bump() }, "SeemlessScan").apply { isDaemon = true; priority = Thread.MIN_PRIORITY; start() }
}

@Composable
fun SongsScreen() {
    val tracks = tracksState()
    var q by remember { mutableStateOf("") }
    val shown = remember(tracks, q) { if (q.isBlank()) tracks else tracks.filter { t -> listOfNotNull(t.title, t.artist, t.album).any { it.contains(q, true) } } }
    Column {
        Title("Songs", "${tracks.size} songs")
        Row(Modifier.padding(horizontal = 28.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(q, { q = it }, label = { Text("Search") }, singleLine = true, modifier = Modifier.width(360.dp))
            Spacer(Modifier.width(16.dp))
            PlayButtons(shown, LoopArchive.Scope("all", null))
        }
        TrackList(shown)
    }
}

@Composable
fun AlbumsScreen() {
    val s = LocalServices.current
    val tracks = tracksState()
    var open by remember { mutableStateOf<String?>(null) }
    var favTick by remember { mutableStateOf(0) }
    var onlyFav by remember { mutableStateOf(false) }
    val favs = remember(favTick) { s.db.favoriteKeys("ALBUM") }
    fun keyOf(t: com.seemless.desktop.data.DTrack) = t.displayAlbum.trim().lowercase() + "\u001f" + (t.albumArtist ?: t.displayArtist).trim().lowercase()
    val allAlbums = remember(tracks) { tracks.groupBy { it.displayAlbum + "\u0001" + (it.albumArtist ?: it.displayArtist) } }
    val albums = if (onlyFav) allAlbums.filterValues { keyOf(it.first()) in favs } else allAlbums
    val o = open
    if (o != null) {
        val list = allAlbums[o].orEmpty().sortedWith(compareBy({ it.discNumber ?: 0 }, { it.trackNumber ?: 0 }))
        Column {
            Row(Modifier.padding(start = 20.dp, top = 16.dp)) { TextButton(onClick = { open = null }) { Text("← Albums") } }
            Row(Modifier.padding(horizontal = 28.dp), verticalAlignment = Alignment.CenterVertically) {
                Artwork(list.firstOrNull(), 160.dp, 10.dp)
                Spacer(Modifier.width(20.dp))
                Column {
                    Text(list.firstOrNull()?.displayAlbum ?: "", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    Text(list.firstOrNull()?.displayArtist ?: "", color = MaterialTheme.colorScheme.primary)
                    list.firstOrNull()?.let { f ->
                        val isFav = keyOf(f) in favs
                        TextButton(onClick = { s.db.setFavoriteGroup("ALBUM", keyOf(f), !isFav); favTick++ }) { Text(if (isFav) "♥ Favourite album" else "♡ Add to favourites") }
                    }
                    PlayButtons(list, LoopArchive.Scope("album", list.firstOrNull()?.displayAlbum))
                }
            }
            TrackList(list)
        }
        return
    }
    Column {
        Title("Albums", "${albums.size} albums")
        Row(Modifier.padding(horizontal = 28.dp)) { FilterChip(onlyFav, { onlyFav = !onlyFav }, { Text("Favourites only (${favs.size})") }) }
        LazyVerticalGrid(GridCells.Adaptive(170.dp), Modifier.fillMaxSize().padding(horizontal = 20.dp)) {
            items(albums.entries.toList().sortedBy { it.key.lowercase() }) { (k, list) ->
                Column(Modifier.padding(8.dp).clickable { open = k }) {
                    Artwork(list.first(), 160.dp, 8.dp)
                    Text(list.first().displayAlbum, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
                    Text(list.first().albumArtist ?: list.first().displayArtist, maxLines = 1, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@Composable
fun ArtistsScreen() {
    val s = LocalServices.current
    val tracks = tracksState()
    var open by remember { mutableStateOf<String?>(null) }
    var favTick by remember { mutableStateOf(0) }
    var onlyFav by remember { mutableStateOf(false) }
    val favs = remember(favTick) { s.db.favoriteKeys("ARTIST") }
    val allArtists = remember(tracks) { tracks.groupBy { it.displayArtist }.toSortedMap(String.CASE_INSENSITIVE_ORDER) }
    val artists = if (onlyFav) allArtists.filterKeys { it.trim().lowercase() in favs } else allArtists
    val o = open
    Column {
        if (o != null) {
            Row(Modifier.padding(start = 20.dp, top = 16.dp)) { TextButton(onClick = { open = null }) { Text("← Artists") } }
            Title(o)
            Column(Modifier.padding(horizontal = 28.dp)) {
                val isFav = o.trim().lowercase() in favs
                TextButton(onClick = { s.db.setFavoriteGroup("ARTIST", o.trim().lowercase(), !isFav); favTick++ }) { Text(if (isFav) "♥ Favourite artist" else "♡ Add to favourites") }
                PlayButtons(allArtists[o].orEmpty(), LoopArchive.Scope("tracks", o))
            }
            TrackList(allArtists[o].orEmpty())
        } else {
            Title("Artists", "${artists.size} artists")
            Row(Modifier.padding(horizontal = 28.dp)) { FilterChip(onlyFav, { onlyFav = !onlyFav }, { Text("Favourites only (${favs.size})") }) }
            LazyColumn(Modifier.padding(horizontal = 20.dp)) {
                itemsIndexed(artists.keys.toList()) { _, a ->
                    Row(Modifier.fillMaxWidth().clickable { open = a }.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Artwork(artists[a]!!.first(), 44.dp, 22.dp); Spacer(Modifier.width(12.dp))
                        Text(a, modifier = Modifier.weight(1f)); Text("${artists[a]!!.size} songs", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

@Composable
fun PlaylistsScreen() {
    val s = LocalServices.current
    var tick by remember { mutableIntStateOf(0) }
    val lists by produceState(emptyList<com.seemless.desktop.data.Database.Playlist>(), tick) { value = withContext(Dispatchers.IO) { s.db.playlists() } }
    var open by remember { mutableStateOf<Long?>(null) }
    var name by remember { mutableStateOf("") }
    val o = open
    Column {
        if (o != null) {
            val p = lists.firstOrNull { it.id == o }
            val tracks by produceState(emptyList<DTrack>(), o, tick) { value = withContext(Dispatchers.IO) { s.db.playlistTracks(o) } }
            Row(Modifier.padding(start = 20.dp, top = 16.dp)) { TextButton(onClick = { open = null }) { Text("← Playlists") }; TextButton(onClick = { s.db.deletePlaylist(o); open = null; tick++ }) { Text("Delete playlist") } }
            Title(p?.name ?: "", "${tracks.size} songs")
            Column(Modifier.padding(horizontal = 28.dp)) { PlayButtons(tracks, LoopArchive.Scope("playlist", p?.name)) }
            TrackList(tracks)
        } else {
            Title("Playlists")
            Row(Modifier.padding(horizontal = 28.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(name, { name = it }, label = { Text("New playlist") }, singleLine = true)
                TextButton(onClick = { if (name.isNotBlank()) { s.db.createPlaylist(name.trim()); name = ""; tick++ } }) { Text("Create") }
                val cur = s.player.state.collectAsState().value.current
                if (cur != null && lists.isNotEmpty()) Text("Add “${cur.title}” to:", modifier = Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodySmall)
            }
            val cur = s.player.state.collectAsState().value.current
            lists.forEach { p ->
                Row(Modifier.fillMaxWidth().clickable { open = p.id }.padding(horizontal = 28.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(p.name, modifier = Modifier.weight(1f)); Text("${p.size} songs", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (cur != null) TextButton(onClick = { s.db.addToPlaylist(p.id, listOf(cur.id)); tick++ }) { Text("Add current song") }
                }
            }
        }
    }
}

@Composable
fun QueueScreen() {
    val s = LocalServices.current
    val st by s.player.state.collectAsState()
    Column {
        Title("Queue", "${st.queue.size} songs")
        LazyColumn(Modifier.padding(horizontal = 20.dp)) {
            itemsIndexed(st.queue) { i, t ->
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(if (i == st.index) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent)
                    .clickable { s.player.jumpTo(i) }.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("${i + 1}", modifier = Modifier.width(36.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Artwork(t, 36.dp); Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) { Text(t.title, maxLines = 1); Text(t.displayArtist, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    if (i != st.index) TextButton(onClick = { s.player.removeFromQueue(i) }) { Text("Remove") }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------- now playing, lyrics and loops

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NowPlayingScreen() {
    val s = LocalServices.current
    val st by s.player.state.collectAsState()
    val t = st.current ?: run { Title("Now Playing", "Nothing is playing"); return }
    var pos by remember { mutableStateOf(0L) }
    var showDesc by remember { mutableStateOf(false) }
    var editing by remember(t.id) { mutableStateOf(false) }
    LaunchedEffect(Unit) { while (true) { pos = s.player.positionMs(); delay(200) } }
    val lyrics by produceState<com.seemless.core.lyrics.LyricsDocument?>(null, t.id) { value = withContext(Dispatchers.IO) { s.library.lyrics(t) } }
    val cands by produceState(emptyList<com.seemless.desktop.service.Candidate>(), t.id, st.resolved) { value = withContext(Dispatchers.IO) { s.loops.candidates(t.id) } }
    val analysis by produceState<com.seemless.desktop.service.AnalysisInfo?>(null, t.id, st.resolved, cands) { value = withContext(Dispatchers.IO) { s.loops.analysis(t.id) } }
    Row(Modifier.fillMaxSize().padding(28.dp)) {
        Column(Modifier.width(380.dp).verticalScroll(rememberScrollState())) {
            Artwork(t, 360.dp, 14.dp)
            if (s.db.flag("visualizer", false)) {
                androidx.compose.runtime.DisposableEffect(Unit) { s.engine.visualize = true; onDispose { s.engine.visualize = false } }
                var levels by remember { mutableStateOf(FloatArray(0)) }
                LaunchedEffect(st.playing) { while (st.playing) { androidx.compose.runtime.withFrameNanos { }; s.engine.spectrumLevels()?.let { levels = it } } }
                val barColor = MaterialTheme.colorScheme.primary
                androidx.compose.foundation.Canvas(Modifier.width(360.dp).height(40.dp).padding(top = 8.dp)) {
                    val n = levels.size
                    if (n > 0) for (i in 0 until n) {
                        val w = size.width / n; val h = (size.height * levels[i]).coerceAtLeast(2f)
                        drawRect(barColor.copy(alpha = 0.6f), topLeft = androidx.compose.ui.geometry.Offset(i * w + w * 0.15f, size.height - h), size = androidx.compose.ui.geometry.Size(w * 0.7f, h))
                    }
                }
            }
            Text(t.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 12.dp))
            Text(t.displayArtist + " — " + t.displayAlbum, color = MaterialTheme.colorScheme.primary)
            Text(listOfNotNull(t.codec, t.bitDepth?.let { "$it-bit" }, t.sampleRate?.let { "${it / 1000.0} kHz" }).joinToString(" · ") + " · " + s.engine.decodedFormat, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("Output: " + s.engine.outputDescription, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            var gainTick by remember { mutableStateOf(0) }
            key(gainTick, t.id) {
                val d = s.loops.decision(t.id)
                s.loops.loudness(t.id)?.let { l -> Text("Loudness %.1f LUFS · true peak %.1f dBTP".format(l.integratedLufs, l.truePeakDb), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                Text(if (!s.loops.normalizationEnabled) "Normalization off" else "Gain: automatic %+.1f dB, your correction %+.1f dB, applied %+.1f dB%s".format(d.automaticDb, d.manualDb, d.appliedDb, if (d.peakLimited) " (true-peak limited)" else ""),
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = { s.loops.setManual(t.id, (s.loops.manualDb(t.id) ?: 0.0) - 0.5); gainTick++ }) { Text("−0.5 dB") }
                    TextButton(onClick = { s.loops.setManual(t.id, (s.loops.manualDb(t.id) ?: 0.0) + 0.5); gainTick++ }) { Text("+0.5 dB") }
                    if (s.loops.manualDb(t.id) != null) TextButton(onClick = { s.loops.resetManual(t.id); gainTick++ }) { Text("Reset to automatic") }
                }
            }
            Spacer(Modifier.height(16.dp))
            Text("Loop settings", style = MaterialTheme.typography.titleMedium)
            val mode = com.seemless.desktop.service.SongMode.of(st.seamless, st.repeat)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (m in com.seemless.desktop.service.SongMode.entries) FilterChip(mode == m, { s.player.setSongMode(m) }, { Text(m.label) })
            }
            Text(if (st.finishing) "Playing this song once to its end; ${mode.label} applies again from the next song" else mode.description, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (!st.finishing) TextButton(onClick = { s.player.playOnce() }) { Text("Play this song once") }
            Row(verticalAlignment = Alignment.CenterVertically) { Text("Mark as unloopable", modifier = Modifier.weight(1f)); Switch(t.unloopable, { s.player.setUnloopable(t, it); Refresh.bump() }) }
            st.resolved?.let { r ->
                val label = when (r.type) {
                    com.seemless.core.identity.LoopSelectionType.MANUAL -> "Your manual loop"
                    com.seemless.core.identity.LoopSelectionType.AUTO_SELECTED -> "Recommendation #${(r.rank ?: 0) + 1}, chosen by you"
                    com.seemless.core.identity.LoopSelectionType.AUTO_DEFAULT -> "Best automatic recommendation"
                }
                Text("$label: ${fmtPrecise(r.startMs)} → ${fmtPrecise(r.endMs)} · ${fmt(r.durationMs)} · repeats ${(s.loops.coverage(t, r.startFrame, r.endFrame, r.sampleRate) * 100).toInt()} % of the song", style = MaterialTheme.typography.bodySmall)
            }
            when (analysis?.status) {
                null, "WAITING", "NEEDS_REANALYSIS" -> OutlinedButton(onClick = { s.loops.analyze(t) { s.player.applyLoop() } }) { Text("Find loops") }
                "ANALYZING" -> LinearProgressIndicator(Modifier.fillMaxWidth())
                "NO_LOOP" -> Column {
                    Text("No suitable long loop found. Smart Loop only uses loops that repeat at least 70 % of the song." + if (analysis?.exhaustive == true) " A thorough search was already done." else "", style = MaterialTheme.typography.bodySmall)
                    if (analysis?.exhaustive != true) OutlinedButton(onClick = { s.loops.analyze(t, thorough = true) { s.player.applyLoop() } }) { Text("Search thoroughly (slower)") }
                }
                "FAILED" -> Text("Analysis failed: ${analysis?.message}", style = MaterialTheme.typography.bodySmall)
                else -> Unit
            }
            if (cands.isNotEmpty()) Text("Recommended loops", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))
            cands.forEach { c ->
                Column(Modifier.fillMaxWidth().padding(vertical = 4.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceVariant).padding(10.dp)) {
                    Text("#${c.rank + 1}  ${fmtPrecise(c.startMs)} → ${fmtPrecise(c.endMs)} · ${fmt(c.durationMs)} · repeats ${(c.coverage * 100).toInt()} % of the song", style = MaterialTheme.typography.bodySmall)
                    Text("Compatibility ${(c.score * 100).toInt()} % · confidence ${(c.confidence * 100).toInt()} % · ${c.crossfadeMs} ms blend", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row {
                        TextButton(onClick = { s.player.preview(c.startFrame, c.endFrame, c.sampleRate, c.crossfadeMs, c.correlation) }) { Text("Preview seam") }
                        TextButton(onClick = { s.loops.selectCandidate(t, c.rank); s.player.applyLoop() }) { Text("Use this loop") }
                    }
                }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                TextButton(onClick = { editing = !editing }) { Text(if (editing) "Close editor" else "Edit manually") }
                TextButton(onClick = { s.loops.analyze(t) { s.player.applyLoop() } }) { Text("Reanalyse") }
                if (st.resolved?.saved == true) TextButton(onClick = { s.loops.clearSelection(t); s.player.applyLoop() }) { Text("Use the automatic loop") }
            }
            TextButton(onClick = { showDesc = !showDesc }) { Text(if (showDesc) "Hide description" else "Read description") }
            if (showDesc) {
                Text("With Smart Loop on, the intro plays once, then the song plays until the loop end (B) and continues from the loop start (A) so smoothly that the repeat is not heard. " +
                    "Every loop repeats at least 70 % of the song. When looping stops, the current pass finishes and the outro plays. " +
                    "Loop points are found by comparing harmony, sound and beat around every candidate pair, then aligned to the sample.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                analysis?.message?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                cands.forEach { Text("#${it.rank + 1}: ${it.explanation}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
        Spacer(Modifier.width(28.dp))
        Column(Modifier.weight(1f)) {
            if (editing && analysis?.waveform != null) LoopEditor(t, analysis!!, st.resolved?.let { it.startFrame to it.endFrame to it.sampleRate }
                ?: cands.firstOrNull()?.let { it.startFrame to it.endFrame to it.sampleRate }, onDone = { editing = false })
            else Lyrics(lyrics, pos)
        }
    }
}

@Composable
private fun Lyrics(doc: com.seemless.core.lyrics.LyricsDocument?, pos: Long) {
    if (doc == null) { Text("No lyrics for this song.", color = MaterialTheme.colorScheme.onSurfaceVariant); return }
    val active = doc.indexAt(pos)
    Column(Modifier.verticalScroll(rememberScrollState())) {
        Text("Lyrics · ${doc.source.label}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        doc.lines.forEachIndexed { i, l ->
            Text(l.text, style = if (i == active) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.titleMedium,
                fontWeight = if (i == active) FontWeight.Bold else FontWeight.Normal,
                color = if (i == active || !doc.synced) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 4.dp))
        }
    }
}

/** Manual loop editor: the whole waveform with loop start (A) and loop end (B). */
@Composable
private fun LoopEditor(t: DTrack, a: com.seemless.desktop.service.AnalysisInfo, start: Pair<Pair<Long, Long>, Int>?, onDone: () -> Unit) {
    val s = LocalServices.current
    val rate = a.sampleRate ?: return
    val total = a.totalFrames ?: return
    // Smart Loop rule: at least 70 % of the song (manual loops too)
    val minLen = com.seemless.loopengine.SmartLoopRules.minimumFrames(a.usableFrames ?: total).coerceAtMost(total)
    var la by remember { mutableStateOf(start?.let { it.first.first * rate / it.second } ?: (total / 20)) }
    var lb by remember { mutableStateOf(start?.let { it.first.second * rate / it.second } ?: (total / 20 + total * 9 / 10)) }
    var msg by remember { mutableStateOf<String?>(null) }
    val wave = a.waveform!!
    val aa = la.coerceIn(0, total - minLen)
    val bb = lb.coerceIn(aa + minLen, total)
    Column {
        Text("Edit loop", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Canvas(Modifier.fillMaxWidth().height(160.dp).padding(vertical = 8.dp)) {
            val w = size.width; val h = size.height; val n = wave.size
            fun x(frame: Long) = (frame.toFloat() / total) * w
            drawRect(Color(0x33FA2D48), Offset(x(aa), 0f), Size(x(bb) - x(aa), h))
            for (i in 0 until n) {
                val v = (wave[i].toInt() and 0xff) / 255f * h / 2
                val xx = i * w / n
                drawLine(Color(0xFF8E8E93), Offset(xx, h / 2 - v), Offset(xx, h / 2 + v))
            }
            drawLine(Color(0xFFFA2D48), Offset(x(aa), 0f), Offset(x(aa), h), strokeWidth = 3f)
            drawLine(Color(0xFFFA2D48), Offset(x(bb), 0f), Offset(x(bb), h), strokeWidth = 3f)
        }
        Text("Loop start (A) ${fmtPrecise(aa * 1000 / rate)}")
        Slider(aa.toFloat() / total, { la = (it * total).toLong() })
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            for ((label, d) in listOf("-1s" to -rate.toLong(), "-100ms" to -rate / 10L, "-10ms" to -rate / 100L, "+10ms" to rate / 100L, "+100ms" to rate / 10L, "+1s" to rate.toLong()))
                TextButton(onClick = { la = (aa + d).coerceIn(0, total - minLen) }) { Text(label) }
        }
        Text("Loop end (B) ${fmtPrecise(bb * 1000 / rate)} · length ${fmt((bb - aa) * 1000 / rate)} · ${(100 * (bb - aa) / (a.usableFrames ?: total).coerceAtLeast(1))} % of the song (at least 70 %)")
        Slider(bb.toFloat() / total, { lb = (it * total).toLong() })
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            for ((label, d) in listOf("-1s" to -rate.toLong(), "-100ms" to -rate / 10L, "-10ms" to -rate / 100L, "+10ms" to rate / 100L, "+100ms" to rate / 10L, "+1s" to rate.toLong()))
                TextButton(onClick = { lb = (bb + d).coerceIn(aa + minLen, total) }) { Text(label) }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = { s.player.preview(aa, bb, rate, 60, 0.5) }) { Text("Preview seam") }
            Button(onClick = { runCatching { s.loops.saveManual(t, aa, bb, rate) }.onSuccess { s.player.applyLoop(); onDone() }.onFailure { msg = it.message } }) { Text("Save loop") }
            TextButton(onClick = onDone) { Text("Cancel") }
        }
        msg?.let { Text(it, color = MaterialTheme.colorScheme.error) }
    }
}

// ---------------------------------------------------------------------- recap and achievements

private fun minutes(ms: Long) = "%,d".format(ms / 60_000)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RecapScreen() {
    val s = LocalServices.current
    var period by remember { mutableStateOf(RecapPeriod.DAY) }
    var date by remember { mutableStateOf(LocalDate.now()) }
    var compare by remember { mutableStateOf(false) }
    val tick by Refresh.tick.collectAsState()
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 40.dp)) {
        Title("Listening Recap")
        Row(Modifier.padding(horizontal = 28.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            RecapPeriod.entries.forEach { p -> FilterChip(period == p && !compare, { period = p; compare = false }, { Text(when (p) { RecapPeriod.DAY -> "Daily"; RecapPeriod.WEEK -> "Weekly"; RecapPeriod.MONTH -> "Monthly"; RecapPeriod.YEAR -> "Yearly" }) }) }
            FilterChip(compare, { compare = !compare }, { Text("Compare years") })
            Spacer(Modifier.width(20.dp))
            TextButton(onClick = { date = step(period, date, -1) }) { Text("←") }
            Text(date.toString())
            TextButton(onClick = { date = step(period, date, 1) }, enabled = step(period, date, 1) <= LocalDate.now()) { Text("→") }
        }
        if (compare) {
            val years by produceState(emptyList<Int>(), tick) { value = withContext(Dispatchers.IO) { s.history.finalizeCompletedYears(); s.history.years() } }
            if (years.size < 2) Text("Comparisons need two years of listening; each finished year is kept permanently.", modifier = Modifier.padding(28.dp))
            else {
                val cmp by produceState<com.seemless.core.recap.YearComparison?>(null, years) { value = withContext(Dispatchers.IO) { s.history.compare(years[1], years[0]) } }
                cmp?.let { c ->
                    Row(Modifier.padding(28.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                        for (r in listOf(c.a, c.b)) Column(Modifier.width(320.dp)) {
                            Text("${r.start.year}", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                            Text("${minutes(r.listenedMs)} minutes · ${r.uniqueArtists} artists · ${r.newArtists.size} new"); Text("Top artist: ${r.topArtists.firstOrNull()?.label ?: "—"}")
                            Text("Top genre: ${r.topGenres.firstOrNull()?.label ?: "—"}"); r.topTracks.take(5).forEachIndexed { i, t -> Text("${i + 1}. ${t.label}", style = MaterialTheme.typography.bodySmall) }
                        }
                    }
                    Text((if (c.listenedMore) "More" else "Less") + " listening in ${c.b.start.year}; " + (if (c.discoveredMore) "more" else "fewer") + " discoveries; favourite artist " + (if (c.favoriteArtistChanged) "changed." else "stayed the same."), modifier = Modifier.padding(horizontal = 28.dp))
                }
            }
            return@Column
        }
        if (period == RecapPeriod.DAY) {
            val day by produceState<com.seemless.core.recap.DaySummary?>(null, date, tick) { value = withContext(Dispatchers.IO) { s.history.day(date) } }
            val listens by produceState(emptyList<com.seemless.desktop.service.ListenRow>(), date, tick) { value = withContext(Dispatchers.IO) { s.history.listensOn(date) } }
            val d = day
            if (d == null || !d.hasListening) { Text("No listening recorded on this day.", modifier = Modifier.padding(28.dp)); return@Column }
            Hero("Your day in music", minutes(d.listenedMs), "${d.plays} songs · ${d.artists.size} artists · ${d.albums.size} albums" + if (d.newArtists.isNotEmpty()) " · new: ${d.newArtists.take(3).joinToString()}" else "")
            Bars("Through the day", d.hourlyMs.toList())
            Feature("Most played song", d.tracks.values.maxWithOrNull(compareBy<Tally> { it.plays }.thenBy { it.ms }))
            Feature("Most played artist", d.artists.values.maxByOrNull { it.ms })
            Feature("Most played album", d.albums.values.maxByOrNull { it.ms })
            Text("What you heard", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 28.dp, top = 12.dp))
            listens.forEach { l -> Text("${java.time.Instant.ofEpochMilli(l.startedAt).atOffset(java.time.ZoneOffset.ofTotalSeconds(l.offset)).toLocalTime().withNano(0)}  ${l.title} — ${l.artist ?: "?"}" + if (l.loopPass > 0) "  (seamless pass ${l.loopPass + 1})" else "", modifier = Modifier.padding(horizontal = 28.dp, vertical = 2.dp)) }
        } else {
            val r by produceState<PeriodRecap?>(null, period, date, tick) { value = withContext(Dispatchers.IO) { s.history.period(period, date) } }
            val x = r ?: return@Column
            if (!x.hasListening) { Text("No listening recorded in this period.", modifier = Modifier.padding(28.dp)); return@Column }
            Hero(when (period) { RecapPeriod.WEEK -> "Your week"; RecapPeriod.MONTH -> "Your month"; else -> "Your ${x.start.year} in music" }, minutes(x.listenedMs),
                "${x.plays} plays · ${x.uniqueTracks} songs · ${x.uniqueArtists} artists · ${x.uniqueAlbums} albums · ${x.activeDays} days" + if (x.complete) "" else " · so far")
            x.change?.minutesPercent?.let { Text("${if (it >= 0) "▲" else "▼"} ${kotlin.math.abs(it)}% compared with the previous ${period.name.lowercase()}", modifier = Modifier.padding(horizontal = 28.dp)) }
            Bars(if (period == RecapPeriod.YEAR) "Month by month" else "Day by day", if (period == RecapPeriod.YEAR) x.monthlyMs else x.dailyMs.map { it.second })
            FlowRow(Modifier.padding(horizontal = 28.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                Top("Top songs", x.topTracks, true); Top("Top artists", x.topArtists, false); Top("Top albums", x.topAlbums, false); Top("Top genres", x.topGenres, false)
            }
            if (x.newArtists.isNotEmpty()) Text("Discoveries: " + x.newArtists.take(15).joinToString(), modifier = Modifier.padding(28.dp))
            x.milestones.forEach { Text("• $it", modifier = Modifier.padding(horizontal = 28.dp)) }
        }
    }
}

private fun step(p: RecapPeriod, d: LocalDate, n: Long): LocalDate = when (p) { RecapPeriod.DAY -> d.plusDays(n); RecapPeriod.WEEK -> d.plusWeeks(n); RecapPeriod.MONTH -> d.plusMonths(n); RecapPeriod.YEAR -> d.plusYears(n) }

@Composable
private fun Hero(title: String, value: String, sub: String) {
    Column(Modifier.padding(28.dp).fillMaxWidth().clip(RoundedCornerShape(22.dp))
        .background(Brush.linearGradient(listOf(SeemlessColors.accent, Color(0xFFD42A7A), Color(0xFF5B2BD9)))).padding(26.dp)) {
        Text(title.uppercase(), color = Color.White.copy(alpha = 0.85f), letterSpacing = 1.5.sp)
        Row(verticalAlignment = Alignment.Bottom) { Text(value, color = Color.White, fontSize = 64.sp, fontWeight = FontWeight.Black); Text(" minutes", color = Color.White, modifier = Modifier.padding(bottom = 14.dp)) }
        Text(sub, color = Color.White.copy(alpha = 0.9f))
    }
}

@Composable
private fun Feature(caption: String, t: Tally?) {
    t ?: return
    val s = LocalServices.current
    Row(Modifier.padding(horizontal = 28.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Artwork(t.artTrackId?.let { s.db.track(it) }, 56.dp, 8.dp); Spacer(Modifier.width(12.dp))
        Column { Text(caption.uppercase(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary); Text(t.label, fontWeight = FontWeight.SemiBold); Text("${t.plays} plays · ${minutes(t.ms)} min", style = MaterialTheme.typography.bodySmall) }
    }
}

@Composable
private fun Top(title: String, items: List<Tally>, byPlays: Boolean) {
    if (items.isEmpty()) return
    Column(Modifier.width(260.dp).padding(vertical = 8.dp)) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        items.take(5).forEachIndexed { i, t -> Text("${i + 1}. ${t.label} · " + if (byPlays) "${t.plays} plays" else "${minutes(t.ms)} min", maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall) }
    }
}

@Composable
private fun Bars(title: String, values: List<Long>) {
    if (values.all { it == 0L }) return
    val max = values.max().coerceAtLeast(1)
    Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 28.dp))
    Canvas(Modifier.fillMaxWidth().height(110.dp).padding(horizontal = 28.dp, vertical = 8.dp)) {
        val w = size.width / values.size
        values.forEachIndexed { i, v -> val h = v.toFloat() / max * size.height; drawRect(SeemlessColors.accent.copy(alpha = 0.7f), Offset(i * w + w * 0.15f, size.height - h), Size(w * 0.7f, h.coerceAtLeast(1f))) }
    }
}

// ---------------------------------------------------------------------- settings

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen() {
    val s = LocalServices.current
    val scope = rememberCoroutineScope()
    var tick by remember { mutableIntStateOf(0) }
    var msg by remember { mutableStateOf<String?>(null) }
    var plan by remember { mutableStateOf<Pair<LoopArchive.Archive, ImportPlan>?>(null) }
    var lbToken by remember { mutableStateOf("") }
    var apiKey by remember { mutableStateOf("") }
    var apiSecret by remember { mutableStateOf("") }
    var alsoArchives by remember { mutableStateOf(false) }
    val folders by produceState(emptyList<String>(), tick) { value = s.db.folders() }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 28.dp)) {
        Title("Settings")
        Section("Music folders")
        folders.forEach { f -> Row(verticalAlignment = Alignment.CenterVertically) { Text(f, modifier = Modifier.weight(1f)); TextButton(onClick = { s.db.removeFolder(f); tick++ }) { Text("Remove") } } }
        Row { Button(onClick = { chooseFolder()?.let { s.db.addFolder(it.absolutePath); tick++; scanAsync(s) } }) { Text("Add folder") }; TextButton(onClick = { scanAsync(s) }) { Text("Scan now") } }
        var dups by remember { mutableStateOf<List<com.seemless.core.library.DuplicateGroup>?>(null) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = {
                dups = com.seemless.core.library.Duplicates.find(s.db.tracks().map { com.seemless.core.library.DupCandidate(it.id, it.title, it.artist, it.durationMs, it.size, it.hash, it.codec, it.sampleRate, it.bitDepth, null) })
            }) { Text("Find duplicates") }
            dups?.let { Text(if (it.isEmpty()) "No duplicates found" else "${it.size} sets (nothing is deleted)") }
        }
        dups?.let { groups ->
            val byId = s.db.tracks().associateBy { it.id }
            for (g in groups) {
                Text(g.kind.label, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 6.dp))
                for (t in g.tracks) byId[t.id]?.let { d ->
                    Text("${d.title} · ${d.displayArtist} · ${d.codec ?: "?"}${d.bitDepth?.let { b -> " $b-bit" } ?: ""}${if (t.id == g.keep) " · best quality" else ""}\n    ${d.path}")
                }
            }
        }
        Section("Playback")
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Closing the window")
            val close = s.db.setting("closeAction") ?: "tray-when-playing"
            for ((k, label) in listOf("tray-when-playing" to "Keeps music playing in the tray", "tray" to "Always goes to the tray", "quit" to "Quits"))
                FilterChip(close == k, { s.db.setSetting("closeAction", k); tick++ }, { Text(label) })
        }
        Toggle("Gapless playback (the next song starts with no silence in between)", s.player.gapless) { s.player.setGapless(it); tick++ }
        Toggle("Visualizer on Now Playing", s.db.flag("visualizer", false)) { s.db.setSetting("visualizer", it.toString()); tick++ }
        Toggle("Volume normalization (EBU R128, no compression, files never changed)", s.loops.normalizationEnabled) { s.loops.setNormalization(it); s.player.applyLoop(); tick++ }
        if (s.loops.normalizationEnabled) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Target loudness")
            for (v in com.seemless.loopengine.LoudnessNormalization.TARGETS)
                FilterChip(s.loops.targetLufs == v, { s.loops.setTarget(v); s.player.state.value.current?.let { c -> s.loops.onChanged(c.id) }; tick++ }, { Text("%.0f LUFS".format(v)) })
        }
        if (s.loops.normalizationEnabled) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Level by")
            for (m in com.seemless.loopengine.GainMode.entries)
                FilterChip(s.loops.gainMode == m, { s.loops.setGainMode(m); s.player.state.value.current?.let { c -> s.loops.onChanged(c.id) }; tick++ }, { Text(m.label) })
        }
        if (s.loops.normalizationEnabled) Toggle("Use ReplayGain tags when a file has them", s.loops.useReplayGain) { s.loops.setUseReplayGain(it); s.player.state.value.current?.let { c -> s.loops.onChanged(c.id) }; tick++ }
        Section("Song identification")
        var acoustKey by remember { mutableStateOf(s.metadata.acoustIdKey.orEmpty()) }
        Text(if (s.metadata.fpcalc() != null) "Chromaprint's fpcalc was found: fingerprints can be matched with AcoustID (enter your own key; it is stored on this computer only)."
            else "Fingerprint matching needs Chromaprint's fpcalc on the PATH (not bundled) and your own AcoustID key; without them songs are matched by title and artist on MusicBrainz.",
            style = MaterialTheme.typography.bodySmall)
        Row(verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(acoustKey, { acoustKey = it }, label = { Text("AcoustID API key") }, singleLine = true, modifier = Modifier.width(360.dp))
            TextButton(onClick = { s.metadata.acoustIdKey = acoustKey; tick++ }) { Text("Save key") }
        }
        Section("AutoMix")
        Toggle("AutoMix (blends one song into the next on the beat; Smart Loop is separate)", s.autoMix.enabled) { s.autoMix.setEnabled(it); tick++ }
        if (s.autoMix.enabled) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Transition")
                for (st in com.seemless.loopengine.MixStyle.entries)
                    FilterChip(s.autoMix.style == st, { s.autoMix.setStyle(st); tick++ }, { Text(st.label) })
            }
            if (s.autoMix.style != com.seemless.loopengine.MixStyle.NONE) Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Crossfade length (when songs can't be beat-matched)")
                Slider(s.autoMix.crossfadeSec.toFloat(), { v -> s.autoMix.setCrossfadeSec(Math.round(v)); tick++ }, valueRange = 1f..12f, steps = 10, modifier = Modifier.width(240.dp))
                Text("${s.autoMix.crossfadeSec} s")
            }
            Text("Tempo, beats, key and sections are measured on this computer. Mixes start on a phrase in the outgoing song's outro, whose tempo is adjusted by up to 6 % (pitch unchanged) so the beats line up. Songs of one album played in order stay gapless; songs without a steady beat or too far apart in tempo get a crossfade.",
                style = MaterialTheme.typography.bodySmall)
        }
        Section("Equalizer")
        Toggle("Equalizer (applied during playback; files are never changed)", s.equalizer.enabled) { s.equalizer.setEnabled(it); tick++ }
        if (s.equalizer.enabled) {
            val ep = s.equalizer.profile
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (p in com.seemless.loopengine.EqProfile.PRESETS + s.equalizer.custom)
                    FilterChip(ep.name == p.name && ep.gainsDb == p.gainsDb, { s.equalizer.setProfile(p); tick++ }, { Text(p.name) })
            }
            com.seemless.loopengine.GraphicEqualizer.BANDS_HZ.forEachIndexed { i, hz ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(if (hz >= 1000) "${(hz / 1000).toInt()} kHz" else "${hz.toInt()} Hz", Modifier.width(70.dp))
                    Slider(ep.gainsDb[i].toFloat(), { v -> s.equalizer.setProfile(ep.copy(name = "Custom", gainsDb = ep.gainsDb.toMutableList().also { it[i] = Math.round(v * 2) / 2.0 })); tick++ },
                        valueRange = -12f..12f, modifier = Modifier.width(360.dp))
                    Text("%+.1f dB".format(ep.gainsDb[i]))
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Preamp", Modifier.width(70.dp))
                Slider(ep.preampDb.toFloat(), { v -> s.equalizer.setProfile(ep.copy(preampDb = Math.round(v * 2) / 2.0)); tick++ }, valueRange = -12f..6f, modifier = Modifier.width(360.dp))
                Text("%+.1f dB".format(ep.preampDb))
            }
            Toggle("Clipping protection (lowers the level by the largest boost: %.1f dB)".format(ep.effectivePreampDb), ep.clippingProtection) { s.equalizer.setProfile(ep.copy(clippingProtection = it)); tick++ }
            var presetName by remember { mutableStateOf("") }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(presetName, { presetName = it }, singleLine = true, label = { Text("Preset name") }, modifier = Modifier.width(220.dp))
                TextButton(enabled = presetName.isNotBlank(), onClick = { val p = ep.copy(name = presetName.trim()); s.equalizer.savePreset(p); s.equalizer.setProfile(p); presetName = ""; tick++ }) { Text("Save as preset") }
                if (s.equalizer.custom.any { it.name == ep.name }) TextButton(onClick = { s.equalizer.deletePreset(ep.name); tick++ }) { Text("Delete preset") }
                TextButton(onClick = { s.equalizer.setProfile(com.seemless.loopengine.EqProfile.FLAT); tick++ }) { Text("Reset to flat") }
            }
        }
        Section("Seamless loops")
        Toggle("Smart Loop", s.player.state.collectAsState().value.seamless) { s.player.setSeamless(it) }
        // library scan: every song analysed once; the counts follow the 70 % rule
        val ls = s.loops.scan
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!ls.running) {
                OutlinedButton(onClick = { s.loops.startScan(s.db.tracks()) { tick++ } }) { Text("Scan library for loops") }
                TextButton(onClick = { s.loops.startScan(s.db.tracks(), reanalyze = true) { tick++ } }) { Text("Reanalyse all") }
            } else {
                OutlinedButton(onClick = { s.loops.pauseScan(!ls.paused); tick++ }) { Text(if (ls.paused) "Resume" else "Pause") }
                TextButton(onClick = { s.loops.cancelScan(); tick++ }) { Text("Cancel") }
            }
        }
        if (ls.total > 0) {
            LinearProgressIndicator(progress = { ls.done.toFloat() / ls.total }, modifier = Modifier.width(420.dp))
            Text("${ls.done} of ${ls.total}" + (ls.current?.let { " · analysing $it" } ?: "") + "\nLong loops found (70 % of the song or more) ${ls.withLoop} · No suitable long loop ${ls.noLoop} · Failed ${ls.failed}" +
                if (!ls.running && ls.done < ls.total) " · stopped; start again to continue" else "", style = MaterialTheme.typography.bodySmall)
        }
        Toggle("Play the intro first (let the song develop once before it starts looping)", s.loops.playIntroOnce) { s.loops.savePlayIntroOnce(it); tick++ }
        Toggle("Use the best detected loop when you haven't chosen one", s.loops.useAutomatic) { s.loops.saveUseAutomatic(it); s.player.applyLoop(); tick++ }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Transition crossfade")
            for ((label, ms) in listOf("Automatic" to null, "40 ms" to 40, "120 ms" to 120, "300 ms" to 300))
                FilterChip(s.loops.crossfadeOverrideMs == ms, { s.loops.setCrossfadeOverride(ms); s.player.applyLoop(); tick++ }, { Text(label) })
        }
        Row {
            TextButton(onClick = { saveFile("Seemless loops ${LocalDate.now()}.zip")?.let { msg = "Exported ${s.portability.export(s.db.tracks(), LoopArchive.Scope("all", null), it)} songs." } }) { Text("Export all loops") }
            TextButton(onClick = { openFile()?.let { f -> runCatching { val a = s.portability.read(f); plan = a to s.portability.plan(a, false) }.onFailure { msg = it.message } } }) { Text("Import loops") }
        }
        plan?.let { (a, p) ->
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceVariant).padding(12.dp)) {
                Text("Import from Seemless ${a.appVersion} on ${a.platform}: ${a.entries.size} songs", fontWeight = FontWeight.SemiBold)
                Text("Will import ${p.count(ImportAction.APPLY)} · already saved ${p.count(ImportAction.ALREADY_PRESENT)} · your manual kept ${p.count(ImportAction.CONFLICT_MANUAL)} · not in library ${p.count(ImportAction.UNMATCHED)} · not valid here ${p.count(ImportAction.INVALID)}")
                p.items.take(200).forEach { i -> Text("${i.entry.metadata.title} — ${i.entry.metadata.artist ?: "?"}: ${i.action.name.lowercase().replace('_', ' ')} (${i.note})", style = MaterialTheme.typography.bodySmall) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    var replace by remember { mutableStateOf(false) }
                    Checkbox(replace, { replace = it; plan = a to s.portability.plan(a, it) }); Text("Replace my manual loops")
                    Spacer(Modifier.width(12.dp))
                    Button(onClick = { val r = s.portability.apply(p); msg = "Imported ${r.applied} loops, ${r.flags} unloopable flags" + if (r.failedAudioCheck > 0) "; ${r.failedAudioCheck} skipped (audio differs)" else ""; plan = null; Refresh.bump() }) { Text("Import") }
                    TextButton(onClick = { plan = null }) { Text("Cancel") }
                }
            }
        }
        Section("Scrobbling")
        val sc = s.scrobbles
        Text("Off until you connect a service. Only eligible listens (over 30 s, heard for half or 4 minutes) are sent: title, artist, album and time. Credentials are stored with ${sc.credentials.mechanism}.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("Last.fm", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
        when {
            sc.lastFmUser != null -> { Toggle("Scrobble as ${sc.lastFmUser} (${sc.pending(ScrobbleService.LASTFM)} waiting)", sc.lastFmEnabled) { sc.lastFmEnabled = it; tick++ }; TextButton(onClick = { sc.disconnect(ScrobbleService.LASTFM); tick++ }) { Text("Disconnect") } }
            !sc.lastFmAvailable -> Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(apiKey, { apiKey = it }, label = { Text("API key") }, singleLine = true); Spacer(Modifier.width(8.dp))
                OutlinedTextField(apiSecret, { apiSecret = it }, label = { Text("Shared secret") }, singleLine = true)
                TextButton(onClick = { sc.setLastFmApiKey(apiKey, apiSecret); tick++ }) { Text("Save key") }
            }
            sc.lastFmPending -> TextButton(onClick = { scope.launch(Dispatchers.IO) { sc.completeLastFmAuth(); tick++ } }) { Text("I approved Seemless on last.fm — finish connecting") }
            else -> TextButton(onClick = { scope.launch(Dispatchers.IO) { sc.startLastFmAuth().onSuccess { runCatching { java.awt.Desktop.getDesktop().browse(java.net.URI(it)) } }; tick++ } }) { Text("Connect Last.fm") }
        }
        Text("ListenBrainz", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
        if (sc.listenBrainzUser != null) { Toggle("Submit as ${sc.listenBrainzUser} (${sc.pending(ScrobbleService.LISTENBRAINZ)} waiting)", sc.listenBrainzEnabled) { sc.listenBrainzEnabled = it; tick++ }; TextButton(onClick = { sc.disconnect(ScrobbleService.LISTENBRAINZ); tick++ }) { Text("Disconnect") } }
        else Row(verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(lbToken, { lbToken = it }, label = { Text("User token") }, singleLine = true, modifier = Modifier.width(420.dp))
            TextButton(onClick = { scope.launch(Dispatchers.IO) { sc.connectListenBrainz(lbToken); tick++ } }) { Text("Connect") }
        }
        sc.lastError?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
        Section("Listening history")
        Toggle("Record listening history (recaps, achievements)", s.history.enabled) { s.history.enabled = it; s.db.setSetting("history", it.toString()); tick++ }
        Text("Clearing deletes every listen; daily, weekly and monthly recaps are calculated from them and disappear too. Archived yearly recaps and achievements are kept unless you tick the box.", style = MaterialTheme.typography.bodySmall)
        Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(alsoArchives, { alsoArchives = it }); Text("Also delete yearly recaps and achievements"); TextButton(onClick = { s.history.clear(alsoArchives); Refresh.bump(); msg = "Listening history cleared." }) { Text("Clear history") } }
        msg?.let { Text(it, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(vertical = 8.dp)) }
        Section("About")
        Text("Seemless 1.2.0 · decoding: Seemless (WAV, AIFF, ALAC) and FFmpeg ${runCatching { org.bytedeco.ffmpeg.global.avutil.av_version_info().getString() }.getOrDefault("")} (LGPL) · data in ${s.dataDir}", style = MaterialTheme.typography.bodySmall)
        Spacer(Modifier.height(40.dp))
    }
}

@Composable private fun Section(t: String) { HorizontalDivider(Modifier.padding(top = 16.dp)); Text(t, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, modifier = Modifier.padding(vertical = 8.dp)) }

@Composable private fun Toggle(label: String, value: Boolean, on: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) { Text(label, modifier = Modifier.weight(1f)); Switch(value, on) }
}
