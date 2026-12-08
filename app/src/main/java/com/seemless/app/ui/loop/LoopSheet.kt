package com.seemless.app.ui.loop

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Stop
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.db.TransitionCandidateEntity
import com.seemless.app.loop.LoopUiState
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.formatPrecise
import com.seemless.app.ui.player.PlayerViewModel
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.playback.EndBehavior
import com.seemless.core.scan.AnalysisStatus
import com.seemless.loopengine.ConfidenceLevel
import com.seemless.loopengine.TransitionOutcome
import kotlinx.coroutines.flow.flowOf
import java.text.DateFormat
import java.util.Date

/**
 * Seamless repeat for the current song. The controls come first (on/off, unloopable, the
 * recommended joins with preview and use, edit); explanations stay behind "Read description".
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LoopSheet(vm: PlayerViewModel, track: TrackEntity?, onEdit: () -> Unit, onOpenScan: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val loop by vm.loop.collectAsStateWithLifecycle()
    val ui by remember(track?.id) { track?.let { c.loops.observe(it.id) } ?: flowOf(null) }.collectAsState(initial = null)
    var showDescription by rememberSaveable { mutableStateOf(false) }
    val state: LoopUiState? = ui
    val status = state?.status ?: AnalysisStatus.NOT_ANALYZED
    val bestAvailable = status == AnalysisStatus.COMPLETED && state?.outcome == TransitionOutcome.BEST_AVAILABLE

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.AllInclusive, null, tint = colors.accentText, modifier = Modifier.size(28.dp))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text("Seamless Repeat", style = MaterialTheme.typography.titleLarge)
                Text(behaviorLine(loop.enabled, loop.behavior, loop.unloopable), style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
            Switch(checked = loop.enabled, onCheckedChange = vm::setSeamless)
        }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Mark as unloopable", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
            Switch(checked = loop.unloopable, onCheckedChange = { vm.setUnloopable(it) }, enabled = track != null,
                modifier = Modifier.semantics { contentDescription = "Mark as unloopable" })
        }
        if (loop.analyzing) {
            Text("Analysing…", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 8.dp))
            LinearProgressIndicator(progress = { loop.progress }, modifier = Modifier.fillMaxWidth().padding(top = 4.dp), drawStopIndicator = {})
        }
        loop.message?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(top = 8.dp)) }

        val active = loop.resolved
        Spacer(Modifier.height(8.dp))
        if (active != null) Card {
            Text(when (active.type) {
                LoopSelectionType.MANUAL -> "Your transition"
                LoopSelectionType.AUTO_SELECTED -> "Transition #${(active.candidateRank ?: 0) + 1} (your choice)"
                LoopSelectionType.AUTO_DEFAULT -> "Automatic transition"
                LoopSelectionType.PLAIN_REPEAT -> "Plain repeat (your choice)"
            }, style = MaterialTheme.typography.titleSmall)
            if (active.transition != null) {
                Text("${formatPrecise(active.outStartMs)} → ${formatPrecise(active.inStartMs)} · ${seconds(active.crossfadeMs)} blend", style = MaterialTheme.typography.bodyMedium)
            }
        }

        when {
            state == null -> Unit
            status == AnalysisStatus.NO_LOOP -> Card { Text("No usable transition", style = MaterialTheme.typography.titleSmall) }
            bestAvailable -> Card {
                Text("No high-quality transition", style = MaterialTheme.typography.titleSmall)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { vm.selectCandidate(0) }) { Text("Use best available") }
                    OutlinedButton(onClick = vm::choosePlainRepeat) { Text("Use plain repeat") }
                }
            }
            status == AnalysisStatus.FAILED -> Card { Text("Analysis failed", style = MaterialTheme.typography.titleSmall) }
            status == AnalysisStatus.NEEDS_REANALYSIS || ((status == AnalysisStatus.NOT_ANALYZED || status == AnalysisStatus.WAITING) && !loop.analyzing) -> Card {
                Text(if (status == AnalysisStatus.NEEDS_REANALYSIS) "Needs analysis" else "Not analysed yet", style = MaterialTheme.typography.titleSmall)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = vm::reanalyze, enabled = !loop.analyzing) { Text("Find transitions") }
                    OutlinedButton(onClick = onOpenScan) { Text("Scan library") }
                }
            }
        }

        if (!state?.candidates.isNullOrEmpty()) {
            Text(if (bestAvailable) "Best available" else "Recommended", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 12.dp, bottom = 4.dp))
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
            if (active?.type != LoopSelectionType.PLAIN_REPEAT && !bestAvailable) OutlinedButton(onClick = vm::choosePlainRepeat, enabled = track != null) { Text("Plain repeat") }
            if (state?.selection != null) TextButton(onClick = vm::revertToAutomatic) { Text("Use automatic") }
        }

        // ---- optional explanations
        Row(
            Modifier.fillMaxWidth().padding(top = 16.dp).clip(RoundedCornerShape(8.dp)).clickable { showDescription = !showDescription }.padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Read description", style = MaterialTheme.typography.titleSmall, color = colors.accentText, modifier = Modifier.weight(1f))
            Icon(if (showDescription) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore, null, tint = colors.accentText)
        }
        AnimatedVisibility(showDescription) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    "Seemless plays the whole song from its first note. Near the end, the ending blends into the song's own introduction, " +
                        "and the song plays through again. Only the join is engineered; nothing inside the song is skipped or repeated.",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText,
                )
                Text(
                    "Each recommendation is checked on the decoded audio: tempo and beat grid at both ends (joins land on the beat), key, " +
                        "timbre, loudness, stereo image, silence and fades, and a rendered test of the overlap for gaps, dips and clicks. " +
                        "Songs whose ends do not fit are reported honestly; you choose between the best available join and plain repeat. " +
                        "Songs marked unloopable always play to their end and the queue moves on.",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText,
                )
                state?.analysis?.message?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                state?.candidates?.forEach { cand ->
                    Text("#${cand.rank + 1}: ${cand.explanation} Ending ${formatPrecise(cand.outStartMs)}–${formatPrecise(cand.outStartMs + cand.crossfadeMs)} overlaps the introduction " +
                        "${formatPrecise(cand.inStartMs)}–${formatPrecise(cand.inStartMs + cand.crossfadeMs)}.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
                state?.let { SavedDetails(it) }
            }
        }
    }
}

private fun behaviorLine(enabled: Boolean, b: EndBehavior, unloopable: Boolean) = when {
    unloopable -> "Plays to its end, then the queue continues"
    !enabled -> "Off"
    b == EndBehavior.SEAMLESS_LOOP -> "The whole song repeats seamlessly"
    b == EndBehavior.PLAIN_REPEAT -> "Repeats without a blend"
    else -> "No transition yet: plays to its end"
}

private fun seconds(ms: Long): String = if (ms < 1000) "$ms ms" else "%.1f s".format(ms / 1000.0)

@Composable
private fun Card(content: @Composable () -> Unit) {
    val colors = LocalSeemlessColors.current
    Column(
        Modifier.fillMaxWidth().padding(vertical = 4.dp).clip(RoundedCornerShape(12.dp))
            .background(if (colors.isDark) androidx.compose.ui.graphics.Color(0xFF2C2C2E) else androidx.compose.ui.graphics.Color(0xFFF2F2F7))
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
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
            Text("${formatPrecise(c.outStartMs)} → ${formatPrecise(c.inStartMs)}", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            if (chosen) Icon(Icons.Filled.CheckCircle, "Selected", tint = colors.accentText)
        }
        Text("${seconds(c.crossfadeMs)} blend · ${(c.quality * 100).toInt()}% · ${ConfidenceLevel.of(c.confidence).label} confidence",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onPreview) {
                Icon(if (previewing) Icons.Filled.Stop else Icons.Filled.PlayArrow, null, Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp)); Text(if (previewing) "Stop" else "Preview")
            }
            Button(onClick = onUse, enabled = !chosen, colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent)) {
                Text(if (chosen) "In use" else "Use")
            }
        }
    }
}

@Composable
private fun SavedDetails(state: LoopUiState) {
    val s = state.selection ?: return
    val colors = LocalSeemlessColors.current
    val type = when (s.selectionType) {
        LoopSelectionType.MANUAL.name -> "made by hand"
        LoopSelectionType.PLAIN_REPEAT.name -> "plain repeat"
        else -> "recommendation #${(s.candidateRank ?: 0) + 1}"
    }
    Text("Saved choice: $type, ${DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(s.createdAt))}." +
        (if (s.selectionType != LoopSelectionType.PLAIN_REPEAT.name) " Frames ${s.outStartFrame} → ${s.inStartFrame}, ${s.crossfadeFrames} frames at ${s.sampleRate} Hz, " +
            "${s.shape.lowercase().replace('_', ' ')} (correlation ${"%.2f".format(s.correlation)})." else "") +
        " Algorithm v${s.algorithmVersion ?: "–"}, file ${s.fileHash?.take(12) ?: "not hashed"}, ${if (s.valid) "verified" else "invalid: the file changed"}.",
        style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
}
