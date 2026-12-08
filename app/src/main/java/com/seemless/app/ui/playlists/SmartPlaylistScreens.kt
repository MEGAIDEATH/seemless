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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.components.EmptyState
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.library.PlayShuffleButtons
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.components.TrackRow
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.library.LoopState
import com.seemless.core.library.SmartField
import com.seemless.core.library.SmartOp
import com.seemless.core.library.SmartPlaylist
import com.seemless.core.library.SmartPlaylists
import com.seemless.core.library.SmartRule
import com.seemless.core.library.SmartSort
import kotlinx.coroutines.launch

/** The smart playlists block shown at the top of Playlists. */
@Composable
fun SmartPlaylistList(onOpen: (String) -> Unit) {
    val c = LocalContainer.current
    val custom by remember { c.smart.custom }.collectAsState(initial = emptyList())
    var creating by remember { mutableStateOf(false) }
    val colors = LocalSeemlessColors.current
    Column {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Smart Playlists", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            TextButton(onClick = { creating = true }) { Text("New Smart Playlist") }
        }
        for (p in custom + SmartPlaylists.BUILT_IN) {
            Row(Modifier.fillMaxWidth().clickable { onOpen(p.id) }.padding(horizontal = 20.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.AutoAwesome, null, tint = colors.accentText, modifier = Modifier.size(28.dp))
                Spacer(Modifier.width(14.dp))
                Text(p.name, style = MaterialTheme.typography.bodyLarge)
            }
            Separator(startPadding = 62.dp)
        }
    }
    if (creating) SmartPlaylistEditor(null) { creating = false }
}

@Composable
fun SmartPlaylistScreen(id: String, onBack: () -> Unit) {
    val c = LocalContainer.current
    val actions = LocalTrackActions.current
    val scope = rememberCoroutineScope()
    val custom by remember { c.smart.custom }.collectAsState(initial = emptyList())
    // recomputed whenever the library changes (plays, ratings, loops, new songs)
    val libraryVersion by remember { c.db.tracks().observeAll() }.collectAsState(initial = null)
    val playlist by produceState<SmartPlaylist?>(null, id, custom) { value = c.smart.get(id) }
    val tracks by produceState<List<TrackEntity>?>(null, playlist, libraryVersion) { value = playlist?.let { c.smart.tracks(it) } }
    var editing by remember { mutableStateOf(false) }
    val p = playlist
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                Spacer(Modifier.weight(1f))
                if (p != null && !p.builtIn) {
                    IconButton(onClick = { editing = true }) { Icon(Icons.Filled.Edit, "Edit rules") }
                    IconButton(onClick = { scope.launch { c.smart.delete(p.id); onBack() } }) { Icon(Icons.Filled.Delete, "Delete smart playlist") }
                }
            }
        }
        item {
            Column(Modifier.padding(horizontal = 20.dp)) {
                Text(p?.name ?: "", style = MaterialTheme.typography.headlineMedium)
                if (p != null) Text(describe(p), style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText)
                Text(tracks?.let { "${it.size} songs · updates automatically" } ?: "…", style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText)
                val list = tracks.orEmpty()
                PlayShuffleButtons(onPlay = { actions.play(list, 0) }, onShuffle = { c.playback.play(list, -1, shuffle = true) }, Modifier.fillMaxWidth().padding(vertical = 12.dp))
            }
        }
        val list = tracks
        if (list != null && list.isEmpty()) item { EmptyState("No songs match", "Songs appear here as soon as they match the rules.") }
        if (list != null) itemsIndexed(list, key = { _, t -> t.id }) { i, t -> TrackRow(t, onClick = { actions.play(list, i) }); Separator() }
    }
    if (editing && p != null) SmartPlaylistEditor(p) { editing = false }
}

private fun describe(p: SmartPlaylist): String =
    if (p.rules.isEmpty()) "All songs" else p.rules.joinToString(if (p.matchAll) " and " else " or ") { r ->
        when (r.field.kind) {
            SmartField.Kind.FLAG -> (if ((r.op == SmartOp.IS) == (r.value != "false")) "" else "not ") + r.field.label.lowercase()
            SmartField.Kind.CHOICE -> "loop status ${r.op.label} " + (runCatching { LoopState.valueOf(r.value).label.lowercase() }.getOrDefault(r.value))
            else -> "${r.field.label.lowercase()} ${r.op.label} ${r.value}"
        }
    } + (if (p.limit > 0) " · top ${p.limit}" else "") + " · sorted by ${p.sort.label.lowercase()}"

/** Create or edit a smart playlist: name, AND/OR, rules, sort, limit. */
@Composable
fun SmartPlaylistEditor(existing: SmartPlaylist?, onDone: () -> Unit) {
    val c = LocalContainer.current
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf(existing?.name ?: "") }
    var matchAll by remember { mutableStateOf(existing?.matchAll ?: true) }
    val rules = remember { mutableStateListOf<SmartRule>().apply { addAll(existing?.rules ?: listOf(SmartRule(SmartField.ARTIST, SmartOp.IS, ""))) } }
    var sort by remember { mutableStateOf(existing?.sort ?: SmartSort.TITLE) }
    var limit by remember { mutableStateOf(existing?.limit?.takeIf { it > 0 }?.toString() ?: "") }
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(if (existing == null) "New Smart Playlist" else "Edit Smart Playlist") },
        text = {
            Column(Modifier.heightIn(max = 520.dp).verticalScroll(rememberScrollState())) {
                OutlinedTextField(name, { name = it }, singleLine = true, label = { Text("Name") }, modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(vertical = 8.dp)) {
                    FilterChip(matchAll, { matchAll = true }, { Text("Match all rules") })
                    FilterChip(!matchAll, { matchAll = false }, { Text("Match any rule") })
                }
                rules.forEachIndexed { i, r ->
                    RuleRow(r, onChange = { rules[i] = it }, onRemove = { rules.removeAt(i) })
                }
                TextButton(onClick = { rules += SmartRule(SmartField.GENRE, SmartOp.IS, "") }) { Text("Add rule") }
                Dropdown("Sort by", sort.label, SmartSort.entries.map { it.label }) { sort = SmartSort.entries[it] }
                OutlinedTextField(limit, { v -> limit = v.filter { it.isDigit() }.take(5) }, singleLine = true, label = { Text("Limit (empty = all)") }, modifier = Modifier.fillMaxWidth())
            }
        },
        confirmButton = {
            TextButton(enabled = name.isNotBlank(), onClick = {
                scope.launch {
                    c.smart.save(SmartPlaylist(existing?.id ?: "", name.trim(), matchAll, rules.toList(), sort, limit.toIntOrNull() ?: 0))
                    onDone()
                }
            }) { Text("Save") }
        },
        dismissButton = { TextButton(onClick = onDone) { Text("Cancel") } },
    )
}

@Composable
private fun RuleRow(r: SmartRule, onChange: (SmartRule) -> Unit, onRemove: () -> Unit) {
    Column(Modifier.padding(vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Dropdown(null, r.field.label, SmartField.entries.map { it.label }, Modifier.weight(1f)) { i ->
                val f = SmartField.entries[i]
                onChange(SmartRule(f, SmartOp.forKind(f.kind).first(), when (f.kind) { SmartField.Kind.FLAG -> "true"; SmartField.Kind.CHOICE -> LoopState.LOOPABLE.name; else -> "" }))
            }
            val ops = SmartOp.forKind(r.field.kind)
            Dropdown(null, r.op.label, ops.map { it.label }) { i -> onChange(r.copy(op = ops[i])) }
            IconButton(onClick = onRemove) { Icon(Icons.Filled.Close, "Remove rule") }
        }
        when (r.field.kind) {
            SmartField.Kind.FLAG -> Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(r.value != "false", { onChange(r.copy(value = "true")) }, { Text("Yes") })
                FilterChip(r.value == "false", { onChange(r.copy(value = "false")) }, { Text("No") })
            }
            SmartField.Kind.CHOICE -> Dropdown(null, runCatching { LoopState.valueOf(r.value).label }.getOrDefault(r.value), LoopState.entries.map { it.label }) { i -> onChange(r.copy(value = LoopState.entries[i].name)) }
            else -> OutlinedTextField(r.value, { onChange(r.copy(value = it)) }, singleLine = true, label = { Text("Value") }, modifier = Modifier.fillMaxWidth())
        }
    }
}

@Composable
private fun Dropdown(label: String?, current: String, options: List<String>, modifier: Modifier = Modifier, onPick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Column(modifier) {
        TextButton(onClick = { open = true }) { Text(if (label != null) "$label: $current" else current) }
        DropdownMenu(open, { open = false }) {
            options.forEachIndexed { i, o -> DropdownMenuItem(text = { Text(o) }, onClick = { open = false; onPick(i) }) }
        }
    }
}
