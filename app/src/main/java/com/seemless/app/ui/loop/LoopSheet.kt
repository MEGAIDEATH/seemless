package com.seemless.app.ui.loop

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.seemless.app.data.db.LoopCandidateEntity
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.loop.LoopUiState
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.components.formatPrecise
import com.seemless.app.ui.player.PlayerViewModel
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.scan.AnalysisStatus
import kotlinx.coroutines.flow.flowOf
import java.text.DateFormat
import java.util.Date

/** Loop controls for the current track: on/off, active loop, top-3 candidates with preview, actions. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LoopSheet(vm: PlayerViewModel, track: TrackEntity?, onEdit: () -> Unit, onOpenScan: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val loop by vm.loop.collectAsStateWithLifecycle()
    val player by vm.state.collectAsStateWithLifecycle()
    val ui by remember(track?.id) { track?.let { c.loops.observe(it.id) } ?: flowOf(null) }.collectAsState(initial = null)
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.AllInclusive, null, tint = colors.accentText, modifier = Modifier.size(28.dp))
            Spacer(Modifier.width(10.dp))
            Text("Loop settings", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
        }
        // how songs play: one mode at a time, always visible
        val mode = com.seemless.app.ui.player.SongMode.of(loop.enabled, player.repeatMode)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 8.dp)) {
            for (m in com.seemless.app.ui.player.SongMode.entries) androidx.compose.material3.FilterChip(
                selected = mode == m, onClick = { vm.setSongMode(m) }, label = { Text(m.label, maxLines = 1, softWrap = false) },
            )
        }
        Text(
            if (loop.finishing) "Playing this song once to its end; ${mode.label} applies again from the next song" else mode.description,
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(top = 4.dp),
        )
        if (!loop.finishing) TextButton(onClick = { vm.playOnce() }, enabled = track != null, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 0.dp)) {
            Text("Play this song once")
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 8.dp)) {
            Column(Modifier.weight(1f)) {
                Text("Mark as unloopable", style = MaterialTheme.typography.bodyLarge)
                if (loop.unloopable) Text("This song always plays to its end", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
            Switch(checked = loop.unloopable, onCheckedChange = vm::setUnloopable, enabled = track != null)
        }
        Spacer(Modifier.height(12.dp))
        if (loop.analyzing) {
            Text("Analysing this track for loop points…", style = MaterialTheme.typography.bodyMedium)
            Spacer(Modifier.height(6.dp))
            LinearProgressIndicator(progress = { loop.progress }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
            Spacer(Modifier.height(12.dp))
        }
        loop.message?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = colors.secondaryText); Spacer(Modifier.height(12.dp)) }

        val active = loop.loop
        if (active != null) {
            val label = when (active.type) {
                LoopSelectionType.MANUAL -> "Your manual loop"
                LoopSelectionType.AUTO_SELECTED -> "Recommendation #${(active.candidateRank ?: 0) + 1}, chosen by you"
                LoopSelectionType.AUTO_DEFAULT -> "Best automatic recommendation"
            }
            Card {
                Text(label, style = MaterialTheme.typography.titleSmall)
                Text("${formatPrecise(active.startMs)} → ${formatPrecise(active.endMs)}  ·  ${formatDuration(active.durationMs)}", style = MaterialTheme.typography.bodyMedium)
                ui?.selectionCoverage?.takeIf { active.saved }?.let { Text("Repeats ${(it * 100).toInt()} % of the song", style = MaterialTheme.typography.bodySmall) }
                    ?: ui?.candidates?.firstOrNull { it.startFrame == active.startFrame && it.endFrame == active.endFrame }?.let {
                        Text("Repeats ${(it.coverage * 100).toInt()} % of the song", style = MaterialTheme.typography.bodySmall)
                    }
                Text(
                    if (active.saved) "Saved — used automatically every time this song plays" else "Not saved yet — choose it below to keep it",
                    style = MaterialTheme.typography.bodySmall, color = if (active.saved) colors.accentText else colors.secondaryText,
                )
            }
        }

        val state: LoopUiState? = ui
        val status = state?.status ?: AnalysisStatus.NOT_ANALYZED
        when {
            state == null -> Unit
            status == AnalysisStatus.NO_LOOP -> Card {
                Text("No suitable long loop found", style = MaterialTheme.typography.titleSmall)
                Text("Smart Loop only uses loops that repeat at least 70 % of the song, so the song keeps its character. " +
                    "Nothing that long repeats closely enough here." + if (state.analysis?.exhaustive == true) " A thorough search was already done." else "",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                if (state.analysis?.exhaustive != true) OutlinedButton(onClick = vm::reanalyzeThorough, enabled = !loop.analyzing) { Text("Search thoroughly (slower)") }
            }
            status == AnalysisStatus.FAILED -> Card {
                Text("Analysis failed", style = MaterialTheme.typography.titleSmall)
                Text(state.analysis?.message ?: "The file could not be analysed.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
            status == AnalysisStatus.NEEDS_REANALYSIS -> Card {
                Text("Needs reanalysis", style = MaterialTheme.typography.titleSmall)
                Text(state.analysis?.message ?: "The file changed since it was analysed.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
            (status == AnalysisStatus.NOT_ANALYZED || status == AnalysisStatus.WAITING) && !loop.analyzing -> Card {
                Text("Not analysed yet", style = MaterialTheme.typography.titleSmall)
                Text("Find loop points now, or analyse your whole library in advance.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = vm::reanalyze) { Text("Find loops") }
                    OutlinedButton(onClick = onOpenScan) { Text("Scan Library") }
                }
            }
        }

        if (state?.selectionTooShort == true) Card {
            Text("Saved loop not used", style = MaterialTheme.typography.titleSmall)
            Text("Your saved loop repeats ${((state.selectionCoverage ?: 0.0) * 100).toInt()} % of the song. Smart Loop needs at least 70 %, " +
                "so it is kept but not played. Choose a recommendation or set a longer loop.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        }
        if (!state?.candidates.isNullOrEmpty()) {
            Text("Recommended loops", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 12.dp, bottom = 4.dp))
            state!!.candidates.forEach { cand ->
                val chosen = state.selection?.let { s -> s.valid && s.selectionType == LoopSelectionType.AUTO_SELECTED.name && s.candidateRank == cand.rank && s.startFrame == cand.startFrame } == true
                CandidateCard(cand, chosen, previewing = loop.previewing == cand.rank,
                    onPreview = { if (loop.previewing == cand.rank) vm.stopPreview() else vm.previewCandidate(cand.rank) },
                    onUse = { vm.selectCandidate(cand.rank) })
            }
        }

        Spacer(Modifier.height(12.dp))
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onEdit, enabled = track != null) {
                Icon(Icons.Filled.Edit, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Edit manually")
            }
            OutlinedButton(onClick = vm::reanalyze, enabled = track != null && !loop.analyzing) {
                Icon(Icons.Filled.Refresh, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Reanalyse")
            }
        }
        if (state?.selection != null) {
            TextButton(onClick = vm::revertToAutomatic) { Text("Use the automatic loop") }
            ReadDescription { SavedDetails(state) }
        }
    }
}

/** Longer explanations stay folded until the user asks for them. */
@Composable
private fun ReadDescription(content: @Composable () -> Unit) {
    var open by rememberSaveable { mutableStateOf(false) }
    TextButton(onClick = { open = !open }, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 0.dp)) {
        Text(if (open) "Hide description" else "Read description")
    }
    if (open) content()
}

@Composable
private fun Card(content: @Composable () -> Unit) {
    val colors = LocalSeemlessColors.current
    Column(
        Modifier.fillMaxWidth().padding(vertical = 4.dp).clip(RoundedCornerShape(12.dp))
            .background(if (colors.isDark) androidx.compose.ui.graphics.Color(0xFF2C2C2E) else androidx.compose.ui.graphics.Color(0xFFF2F2F7))
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) { content() }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CandidateCard(c: LoopCandidateEntity, chosen: Boolean, previewing: Boolean, onPreview: () -> Unit, onUse: () -> Unit) {
    val colors = LocalSeemlessColors.current
    Column(
        Modifier.fillMaxWidth().padding(vertical = 4.dp).clip(RoundedCornerShape(12.dp))
            .border(if (chosen) 2.dp else 0.5.dp, if (chosen) colors.accent else colors.separator, RoundedCornerShape(12.dp))
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("#${c.rank + 1}", style = MaterialTheme.typography.titleMedium, color = colors.accentText, fontWeight = FontWeight.Bold)
            Spacer(Modifier.width(8.dp))
            Text("${formatPrecise(c.startMs)} → ${formatPrecise(c.endMs)}", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            if (chosen) Icon(Icons.Filled.CheckCircle, "Selected", tint = colors.accentText)
        }
        Text("Length ${formatDuration(c.durationMs)}  ·  repeats ${(c.coverage * 100).toInt()} % of the song", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        Text("Compatibility ${(c.score * 100).toInt()} %  ·  confidence ${(c.confidence * 100).toInt()} %", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        ReadDescription { Text(c.explanation, style = MaterialTheme.typography.bodySmall) }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
            OutlinedButton(onClick = onPreview) {
                Icon(if (previewing) Icons.Filled.Stop else Icons.Filled.PlayArrow, null, Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp)); Text(if (previewing) "Stop preview" else "Preview seam")
            }
            Button(onClick = onUse, enabled = !chosen, colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent)) {
                Text(if (chosen) "In use" else "Use this loop")
            }
        }
    }
}

@Composable
private fun SavedDetails(state: LoopUiState) {
    val s = state.selection ?: return
    val colors = LocalSeemlessColors.current
    Card {
        Text("Saved loop details", style = MaterialTheme.typography.titleSmall)
        Text("Type: ${if (s.selectionType == LoopSelectionType.MANUAL.name) "Manual" else "Chosen recommendation #${(s.candidateRank ?: 0) + 1}"}", style = MaterialTheme.typography.bodySmall)
        Text("A ${formatPrecise(s.startMs)}  ·  B ${formatPrecise(s.endMs)}  ·  ${formatDuration(s.durationMs)}" + (state.selectionCoverage?.let { "  ·  ${(it * 100).toInt()} % of the song" } ?: ""), style = MaterialTheme.typography.bodySmall)
        Text("Saved ${DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(s.createdAt))}", style = MaterialTheme.typography.bodySmall)
        Text("Frames ${s.startFrame}–${s.endFrame} @ ${s.sampleRate} Hz · crossfade ${s.crossfadeMs} ms (seam correlation ${"%.2f".format(s.correlation)})", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        Text("Algorithm v${s.algorithmVersion ?: "–"} · file ${s.fileHash?.take(12) ?: "not hashed"} · ${if (s.valid) "verified" else "invalid — needs a new loop"}", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
    }
}
