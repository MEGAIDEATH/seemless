package com.seemless.app.ui.loop

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.HourglassEmpty
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.RemoveCircleOutline
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.scan.ScanScope
import com.seemless.app.scan.ScanUiState
import com.seemless.app.ui.components.GroupCard
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.formatEta
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.scan.ScanMode
import kotlinx.coroutines.launch

private enum class Picker { NONE, FOLDER, ALBUM, TRACKS, REANALYZE_ALL, REANALYZE_TRACKS }

/** "Scan Library for Transitions": start scans by scope, watch progress, pause/resume/cancel, browse statuses. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ScanScreen() {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val scope = rememberCoroutineScope()
    val state by remember { c.scanManager.observe() }.collectAsState(initial = null)
    var picker by remember { mutableStateOf(Picker.NONE) }
    var filter by remember { mutableStateOf<AnalysisStatus?>(null) }
    var info by remember { mutableStateOf<String?>(null) }
    val tracks by remember(filter) { c.db.loops().observeTracksWithStatus(filter?.name, 300) }.collectAsState(initial = emptyList())

    fun start(s: ScanScope, mode: ScanMode) {
        scope.launch {
            val n = c.scanManager.start(s, mode)
            info = if (n == 0) "Everything in ${s.label.lowercase()} already has a valid transition analysis or a saved transition." else null
        }
    }

    LazyColumn(Modifier.fillMaxSize()) {
        item { LargeTitle("Seamless") }
        item {
            Row(Modifier.padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.AllInclusive, null, tint = colors.accentText)
                Spacer(Modifier.width(8.dp))
                Text("Scan Library for Transitions", style = MaterialTheme.typography.headlineSmall)
            }
            Text(
                "Find how the end of each song flows back into its beginning in advance, so seamless repeat is ready the moment a song plays. Songs that already have a valid analysis or a saved transition are skipped.",
                style = MaterialTheme.typography.bodyMedium, color = colors.secondaryText, modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp),
            )
        }
        item { state?.let { LibrarySummary(it) } }
        item { state?.let { s -> if (s.job != null) JobCard(s, onPause = { scope.launch { c.scanManager.pause() } }, onResume = { scope.launch { c.scanManager.resume() } }, onCancel = { scope.launch { c.scanManager.cancel() } }) } }
        item {
            info?.let { Text(it, Modifier.padding(horizontal = 20.dp, vertical = 4.dp), color = colors.secondaryText, style = MaterialTheme.typography.bodySmall) }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    onClick = { start(ScanScope.Library, ScanMode.MISSING_ONLY) }, modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent),
                ) { Text("Scan entire library") }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { picker = Picker.FOLDER }) { Text("A folder…") }
                    OutlinedButton(onClick = { picker = Picker.ALBUM }) { Text("An album…") }
                    OutlinedButton(onClick = { picker = Picker.TRACKS }) { Text("Selected tracks…") }
                    OutlinedButton(onClick = { picker = Picker.REANALYZE_TRACKS }) { Text("Reanalyse tracks…") }
                    TextButton(onClick = { picker = Picker.REANALYZE_ALL }) { Text("Reanalyse entire library") }
                }
            }
        }
        item {
            Text("Tracks", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(start = 20.dp, top = 12.dp))
            FlowRow(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(selected = filter == null, onClick = { filter = null }, label = { Text("All") })
                AnalysisStatus.entries.forEach { st -> FilterChip(selected = filter == st, onClick = { filter = st }, label = { Text(st.label) }) }
            }
        }
        items(tracks, key = { it.id }) { t ->
            val st = t.status?.let { runCatching { AnalysisStatus.valueOf(it) }.getOrNull() } ?: AnalysisStatus.NOT_ANALYZED
            Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                StatusIcon(st)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        listOfNotNull(st.label, t.message?.takeIf { st == AnalysisStatus.FAILED || st == AnalysisStatus.NO_LOOP || st == AnalysisStatus.NEEDS_REANALYSIS }).joinToString(" — "),
                        style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        item { Spacer(Modifier.height(120.dp)) }
    }

    when (picker) {
        Picker.FOLDER -> FolderPicker(onDismiss = { picker = Picker.NONE }) { f -> picker = Picker.NONE; start(ScanScope.Folder(f), ScanMode.MISSING_ONLY) }
        Picker.ALBUM -> AlbumPicker(onDismiss = { picker = Picker.NONE }) { a, ar -> picker = Picker.NONE; start(ScanScope.Album(a, ar), ScanMode.MISSING_ONLY) }
        Picker.TRACKS, Picker.REANALYZE_TRACKS -> {
            val re = picker == Picker.REANALYZE_TRACKS
            TrackPicker(if (re) "Reanalyse tracks" else "Scan tracks", onDismiss = { picker = Picker.NONE }) { ids ->
                picker = Picker.NONE; start(ScanScope.Tracks(ids), if (re) ScanMode.REANALYZE_ALL else ScanMode.MISSING_ONLY)
            }
        }
        Picker.REANALYZE_ALL -> AlertDialog(
            onDismissRequest = { picker = Picker.NONE },
            title = { Text("Reanalyse entire library?") },
            text = { Text("Every song is analysed again. This can take a long time and uses battery. Transitions you chose or made are kept.") },
            confirmButton = { TextButton(onClick = { picker = Picker.NONE; start(ScanScope.Library, ScanMode.REANALYZE_ALL) }) { Text("Reanalyse") } },
            dismissButton = { TextButton(onClick = { picker = Picker.NONE }) { Text("Cancel") } },
        )
        Picker.NONE -> Unit
    }
}

@Composable
private fun StatusIcon(st: AnalysisStatus) {
    val colors = LocalSeemlessColors.current
    val (icon, tint) = when (st) {
        AnalysisStatus.COMPLETED -> Icons.Filled.CheckCircle to colors.accentText
        AnalysisStatus.NO_LOOP -> Icons.Filled.RemoveCircleOutline to colors.secondaryText
        AnalysisStatus.FAILED -> Icons.Filled.ErrorOutline to MaterialTheme.colorScheme.error
        AnalysisStatus.ANALYZING -> Icons.Filled.Sync to colors.accentText
        AnalysisStatus.WAITING -> Icons.Filled.HourglassEmpty to colors.secondaryText
        AnalysisStatus.NEEDS_REANALYSIS -> Icons.Filled.Sync to MaterialTheme.colorScheme.error
        AnalysisStatus.NOT_ANALYZED -> Icons.Filled.HourglassEmpty to colors.tertiaryText
    }
    Icon(icon, st.label, tint = tint, modifier = Modifier.size(22.dp))
}

@Composable
private fun LibrarySummary(s: ScanUiState) {
    val colors = LocalSeemlessColors.current
    val lib = s.library
    val total = lib.values.sum()
    val analysed = (lib[AnalysisStatus.COMPLETED] ?: 0) + (lib[AnalysisStatus.NO_LOOP] ?: 0)
    GroupCard {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("$analysed of $total tracks analysed", style = MaterialTheme.typography.titleMedium)
            LinearProgressIndicator(progress = { if (total == 0) 0f else analysed.toFloat() / total }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
            Text(
                "With transitions: ${lib[AnalysisStatus.COMPLETED] ?: 0} · No usable transition: ${lib[AnalysisStatus.NO_LOOP] ?: 0} · Failed: ${lib[AnalysisStatus.FAILED] ?: 0} · Not analysed: ${(lib[AnalysisStatus.NOT_ANALYZED] ?: 0) + (lib[AnalysisStatus.WAITING] ?: 0)} · Needs reanalysis: ${lib[AnalysisStatus.NEEDS_REANALYSIS] ?: 0}",
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText,
            )
        }
    }
}

@Composable
private fun JobCard(s: ScanUiState, onPause: () -> Unit, onResume: () -> Unit, onCancel: () -> Unit) {
    val colors = LocalSeemlessColors.current
    val job = s.job ?: return
    val k = s.counts
    GroupCard {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            val title = when (job.state) {
                "RUNNING" -> "Scanning — ${(k.progress * 100).toInt()}%"
                "PAUSED" -> "Paused — ${(k.progress * 100).toInt()}%"
                "DEFERRED" -> "Waiting — ${(k.progress * 100).toInt()}%"
                "COMPLETED" -> "Scan complete"
                else -> "Scan cancelled"
            }
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(job.scopeLabel + if (job.mode == ScanMode.REANALYZE_ALL.name) " (reanalysis)" else "", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            LinearProgressIndicator(progress = { k.progress }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
            if (s.active) {
                s.currentTitle?.let { Text("Analysing: $it", style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                job.pauseReason?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.accentText) }
                s.etaMs?.let { Text("Estimated time left: ${formatEta(it)}", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText) }
            }
            Text(
                "Total ${k.total} · Done ${k.done} · Waiting ${k.waiting} · Analysing ${k.analyzing}\nTransitions found ${k.completed} · No usable transition ${k.noLoop} · Failed ${k.failed}",
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText,
            )
            if (s.active) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (s.running || s.deferred) OutlinedButton(onClick = onPause) { Icon(Icons.Filled.Pause, null, Modifier.size(18.dp)); Spacer(Modifier.width(4.dp)); Text("Pause") }
                if (s.paused || s.deferred) Button(onClick = onResume) { Icon(Icons.Filled.PlayArrow, null, Modifier.size(18.dp)); Spacer(Modifier.width(4.dp)); Text("Resume") }
                TextButton(onClick = onCancel) { Icon(Icons.Filled.Cancel, null, Modifier.size(18.dp)); Spacer(Modifier.width(4.dp)); Text("Cancel") }
            }
        }
    }
}

@Composable
private fun FolderPicker(onDismiss: () -> Unit, onPick: (String) -> Unit) {
    val c = LocalContainer.current
    val folders by remember { c.db.tracks().observeFolders() }.collectAsState(initial = emptyList())
    AlertDialog(
        onDismissRequest = onDismiss, title = { Text("Scan a folder") },
        text = {
            LazyColumn(Modifier.heightIn(max = 420.dp)) {
                items(folders) { f ->
                    Text("${f.folder.ifEmpty { "(root)" }}  ·  ${f.trackCount}", Modifier.fillMaxWidth().clickable { onPick(f.folder) }.padding(vertical = 12.dp))
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}

@Composable
private fun AlbumPicker(onDismiss: () -> Unit, onPick: (String, String) -> Unit) {
    val c = LocalContainer.current
    val albums by remember { c.db.tracks().observeAlbums() }.collectAsState(initial = emptyList())
    AlertDialog(
        onDismissRequest = onDismiss, title = { Text("Scan an album") },
        text = {
            LazyColumn(Modifier.heightIn(max = 420.dp)) {
                items(albums) { a ->
                    Column(Modifier.fillMaxWidth().clickable { onPick(a.album, a.artist ?: "") }.padding(vertical = 10.dp)) {
                        Text(a.album, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text("${a.artist ?: "Unknown Artist"} · ${a.trackCount} tracks", style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}

@Composable
fun TrackPicker(title: String, onDismiss: () -> Unit, onPick: (List<Long>) -> Unit) {
    val c = LocalContainer.current
    var query by remember { mutableStateOf("") }
    val selected = remember { mutableStateListOf<Long>() }
    val results by produceState<List<TrackEntity>>(emptyList(), query) {
        value = if (query.isBlank()) c.db.tracks().allAvailable().sortedBy { it.title.lowercase() }.take(300) else c.db.tracks().search(query)
    }
    AlertDialog(
        onDismissRequest = onDismiss, title = { Text(title) },
        text = {
            Column {
                OutlinedTextField(query, { query = it }, label = { Text("Search") }, singleLine = true, modifier = Modifier.fillMaxWidth(), keyboardOptions = KeyboardOptions.Default)
                LazyColumn(Modifier.heightIn(max = 380.dp)) {
                    items(results, key = { it.id }) { t ->
                        Row(Modifier.fillMaxWidth().clickable { if (t.id in selected) selected.remove(t.id) else selected.add(t.id) }, verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked = t.id in selected, onCheckedChange = { if (it) selected.add(t.id) else selected.remove(t.id) })
                            Column {
                                Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(t.displayArtist, style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText, maxLines = 1)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { onPick(selected.toList()) }, enabled = selected.isNotEmpty()) { Text("Start (${selected.size})") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
