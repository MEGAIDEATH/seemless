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
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.seemless.app.data.db.TransitionCandidateEntity
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.loop.LoopUiState
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.components.formatPrecise
import com.seemless.app.ui.player.PlayerViewModel
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.scan.AnalysisStatus
import com.seemless.loopengine.ConfidenceLevel
import com.seemless.loopengine.TransitionOutcome
import kotlinx.coroutines.flow.flowOf
import java.text.DateFormat
import java.util.Date

/**
 * Seamless repeat for the current song: on/off, how its end joins its beginning, up to three
 * recommended transitions with preview, and honest options when no seamless join exists.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LoopSheet(vm: PlayerViewModel, track: TrackEntity?, onEdit: () -> Unit, onOpenScan: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val loop by vm.loop.collectAsStateWithLifecycle()
    val ui by remember(track?.id) { track?.let { c.loops.observe(it.id) } ?: flowOf(null) }.collectAsState(initial = null)
    val legacy by produceState(false, track?.id) { value = track?.let { c.db.loops().legacySelection(it.id) } != null }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.AllInclusive, null, tint = colors.accentText, modifier = Modifier.size(28.dp))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text("Seamless Repeat", style = MaterialTheme.typography.titleLarge)
                Text(
                    if (loop.enabled) "The whole song repeats; its ending flows into its beginning" else "Off — the song plays once to its end",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText,
                )
            }
            Switch(checked = loop.enabled, onCheckedChange = vm::setSeamless)
        }
        Spacer(Modifier.height(12.dp))
        if (loop.analyzing) {
            Text("Analysing how the end of this song can flow into its beginning…", style = MaterialTheme.typography.bodyMedium)
            Spacer(Modifier.height(6.dp))
            LinearProgressIndicator(progress = { loop.progress }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
            Spacer(Modifier.height(12.dp))
        }
        loop.message?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = colors.secondaryText); Spacer(Modifier.height(12.dp)) }

        val active = loop.resolved
        if (active != null) {
            val label = when (active.type) {
                LoopSelectionType.MANUAL -> "Your transition"
                LoopSelectionType.AUTO_SELECTED -> "Transition #${(active.candidateRank ?: 0) + 1}, chosen by you"
                LoopSelectionType.AUTO_DEFAULT -> "Best automatic transition"
                LoopSelectionType.PLAIN_REPEAT -> "Plain repeat, chosen by you"
            }
            Card {
                Text(label, style = MaterialTheme.typography.titleSmall)
                if (active.transition != null) {
                    Text("The ending blends from ${formatPrecise(active.outStartMs)} over ${seconds(active.crossfadeMs)} into the introduction at ${formatPrecise(active.inStartMs)}",
                        style = MaterialTheme.typography.bodyMedium)
                } else {
                    Text("The song restarts the ordinary way when it ends.", style = MaterialTheme.typography.bodyMedium)
                }
                Text(
                    if (active.saved) "Saved — used every time this song repeats" else "Not saved yet — choose it below to keep it",
                    style = MaterialTheme.typography.bodySmall, color = if (active.saved) colors.accentText else colors.secondaryText,
                )
            }
        } else if (loop.enabled && !loop.analyzing) {
            Card {
                Text("Plain repeat", style = MaterialTheme.typography.titleSmall)
                Text("No transition is in use for this song yet, so it restarts the ordinary way.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
        }

        val state: LoopUiState? = ui
        val status = state?.status ?: AnalysisStatus.NOT_ANALYZED
        val bestAvailable = status == AnalysisStatus.COMPLETED && state?.outcome == TransitionOutcome.BEST_AVAILABLE
        when {
            state == null -> Unit
            status == AnalysisStatus.NO_LOOP -> Card {
                Text("No usable transition", style = MaterialTheme.typography.titleSmall)
                Text(state.analysis?.message ?: "The end of this song does not flow naturally into its beginning. It repeats the ordinary way.",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Text("You can still make a transition by hand.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
            bestAvailable -> Card {
                Text("No high-quality transition", style = MaterialTheme.typography.titleSmall)
                Text(state.analysis?.message ?: "Only lower-confidence transitions were found.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { vm.selectCandidate(0) }) { Text("Use best available") }
                    OutlinedButton(onClick = vm::choosePlainRepeat) { Text("Use plain repeat") }
                }
            }
            status == AnalysisStatus.FAILED -> Card {
                Text("Analysis failed", style = MaterialTheme.typography.titleSmall)
                Text(state.analysis?.message ?: "The file could not be analysed.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
            status == AnalysisStatus.NEEDS_REANALYSIS -> Card {
                Text("Needs analysis", style = MaterialTheme.typography.titleSmall)
                Text(state.analysis?.message ?: "The file changed since it was analysed.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Button(onClick = vm::reanalyze, enabled = !loop.analyzing) { Text("Find transitions") }
            }
            (status == AnalysisStatus.NOT_ANALYZED || status == AnalysisStatus.WAITING) && !loop.analyzing -> Card {
                Text("Not analysed yet", style = MaterialTheme.typography.titleSmall)
                Text("Find how the end of this song can flow into its beginning now, or analyse your whole library in advance.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = vm::reanalyze) { Text("Find transitions") }
                    OutlinedButton(onClick = onOpenScan) { Text("Scan Library") }
                }
            }
        }

        if (!state?.candidates.isNullOrEmpty()) {
            Text(if (bestAvailable) "Best available (lower confidence)" else "Recommended transitions",
                style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 12.dp, bottom = 4.dp))
            state!!.candidates.forEach { cand ->
                val chosen = state.selection?.let { s -> s.valid && s.selectionType == LoopSelectionType.AUTO_SELECTED.name && s.candidateRank == cand.rank && s.outStartFrame == cand.outStartFrame } == true
                CandidateCard(cand, chosen, previewing = loop.previewing == cand.rank,
                    onPreview = { if (loop.previewing == cand.rank) vm.stopPreview() else vm.previewCandidate(cand.rank) },
                    onUse = { vm.selectCandidate(cand.rank) })
            }
        }

        Spacer(Modifier.height(12.dp))
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onEdit, enabled = track != null) {
                Icon(Icons.Filled.Edit, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Edit transition")
            }
            OutlinedButton(onClick = vm::reanalyze, enabled = track != null && !loop.analyzing) {
                Icon(Icons.Filled.Refresh, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Reanalyse")
            }
            if (active?.type != LoopSelectionType.PLAIN_REPEAT && !bestAvailable) {
                OutlinedButton(onClick = vm::choosePlainRepeat, enabled = track != null) { Text("Use plain repeat") }
            }
        }
        if (state?.selection != null) {
            TextButton(onClick = vm::revertToAutomatic) { Text("Remove my choice and use the automatic transition") }
            SavedDetails(state)
        }
        if (legacy) {
            Text("A section loop saved by Seemless 1.0 is kept for this song but is no longer used: Seemless now repeats the whole song.",
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(top = 8.dp))
        }
    }
}

private fun seconds(ms: Long): String = if (ms < 1000) "$ms ms" else "%.1f s".format(ms / 1000.0)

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
private fun CandidateCard(c: TransitionCandidateEntity, chosen: Boolean, previewing: Boolean, onPreview: () -> Unit, onUse: () -> Unit) {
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
            Text("End ${formatPrecise(c.outStartMs)} → intro ${formatPrecise(c.inStartMs)}", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            if (chosen) Icon(Icons.Filled.CheckCircle, "Selected", tint = colors.accentText)
        }
        Text("Crossfade ${seconds(c.crossfadeMs)}  ·  Quality ${(c.quality * 100).toInt()}%  ·  Confidence ${ConfidenceLevel.of(c.confidence).label.lowercase()}",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        Text("Overlap: ending ${formatPrecise(c.outStartMs)}–${formatPrecise(c.outStartMs + c.crossfadeMs)} with introduction ${formatPrecise(c.inStartMs)}–${formatPrecise(c.inStartMs + c.crossfadeMs)}",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        Text(c.explanation, style = MaterialTheme.typography.bodySmall)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
            OutlinedButton(onClick = onPreview) {
                Icon(if (previewing) Icons.Filled.Stop else Icons.Filled.PlayArrow, null, Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp)); Text(if (previewing) "Stop preview" else "Preview transition")
            }
            Button(onClick = onUse, enabled = !chosen, colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent)) {
                Text(if (chosen) "In use" else "Use this transition")
            }
        }
    }
}

@Composable
private fun SavedDetails(state: LoopUiState) {
    val s = state.selection ?: return
    val colors = LocalSeemlessColors.current
    Card {
        Text("Saved choice", style = MaterialTheme.typography.titleSmall)
        val type = when (s.selectionType) {
            LoopSelectionType.MANUAL.name -> "Made by hand"
            LoopSelectionType.PLAIN_REPEAT.name -> "Plain repeat"
            else -> "Chosen recommendation #${(s.candidateRank ?: 0) + 1}"
        }
        Text("Type: $type", style = MaterialTheme.typography.bodySmall)
        if (s.selectionType != LoopSelectionType.PLAIN_REPEAT.name) {
            Text("Ending from ${formatPrecise(s.outStartMs)} · introduction from ${formatPrecise(s.inStartMs)} · crossfade ${seconds(s.crossfadeMs)}", style = MaterialTheme.typography.bodySmall)
            Text("Frames ${s.outStartFrame} → ${s.inStartFrame}, ${s.crossfadeFrames} frames @ ${s.sampleRate} Hz · ${s.shape.lowercase().replace('_', ' ')} (correlation ${"%.2f".format(s.correlation)})",
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        }
        Text("Saved ${DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(s.createdAt))}", style = MaterialTheme.typography.bodySmall)
        Text("Algorithm v${s.algorithmVersion ?: "–"} · file ${s.fileHash?.take(12) ?: "not hashed"} · ${if (s.valid) "verified" else "invalid — the file changed"}",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
    }
}
