package com.seemless.app.ui.loop

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.components.formatPrecise
import com.seemless.app.ui.player.PlayerViewModel
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.flow.flowOf
import kotlin.math.abs

/** Manual A/B loop editor with waveform overview, zoomed precision view and fine adjustment. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun LoopEditorScreen(vm: PlayerViewModel, onBack: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val track by vm.currentTrack.collectAsStateWithLifecycle()
    val loop by vm.loop.collectAsStateWithLifecycle()
    val t = track
    val ui by remember(t?.id) { t?.let { c.loops.observe(it.id) } ?: flowOf(null) }.collectAsState(initial = null)
    BackHandler { vm.stopPreview(); onBack() }

    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState())) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(4.dp)) {
            IconButton(onClick = { vm.stopPreview(); onBack() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            Column {
                Text("Edit Loop", style = MaterialTheme.typography.titleLarge)
                Text(t?.title ?: "", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
        }
        val analysis = ui?.analysis
        val wave = analysis?.waveform
        val rate = analysis?.sampleRate
        val totalFrames = analysis?.totalFrames
        if (t == null) { Text("Nothing is playing.", Modifier.padding(20.dp)); return@Column }
        if (wave == null || rate == null || totalFrames == null || analysis.waveformHopSeconds == null) {
            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("The waveform is created when the track is analysed.", style = MaterialTheme.typography.bodyMedium)
                if (loop.analyzing) LinearProgressIndicator(progress = { loop.progress }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
                else Button(onClick = vm::reanalyze) { Text("Analyse this track") }
            }
            return@Column
        }
        val totalMs = totalFrames * 1000 / rate
        val usableMs = (analysis.usableFrames ?: totalFrames) * 1000 / rate
        // Smart Loop rule: the loop repeats at least 70 % of the song (manual loops too)
        val minMs = kotlin.math.ceil(com.seemless.loopengine.MIN_LOOP_COVERAGE * usableMs).toLong()
        val hopMs = analysis.waveformHopSeconds * 1000
        val initial = (loop.loop?.let { it.startMs to it.endMs } ?: ui?.candidates?.firstOrNull()?.let { it.startMs to it.endMs } ?: (usableMs / 20 to usableMs / 20 + usableMs * 9 / 10))
            .let { (a, b) -> if (b - a >= minMs) a to b else a.coerceAtMost(totalMs - minMs) to (a.coerceAtMost(totalMs - minMs) + minMs) }
        var aMs by remember(t.id, initial.first) { mutableLongStateOf(initial.first) }
        var bMs by remember(t.id, initial.second) { mutableLongStateOf(initial.second) }
        var focusB by remember { mutableStateOf(true) }
        fun setA(v: Long) { aMs = v.coerceIn(0, (bMs - minMs).coerceAtLeast(0)) }
        fun setB(v: Long) { bMs = v.coerceIn((aMs + minMs).coerceAtMost(totalMs), totalMs) }
        LaunchedEffect(aMs, bMs) { if (loop.previewing == -1) vm.stopPreview() }

        Text("Drag the A and B markers, or tap a marker below to fine-tune it. The loop always repeats at least 70 % of the song.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(horizontal = 20.dp))
        Spacer(Modifier.height(8.dp))
        // overview
        Waveform(wave, 0, totalMs, hopMs, aMs, bMs, colors.accent, if (colors.isDark) Color(0xFF8E8E93) else Color(0xFF636366),
            Modifier.fillMaxWidth().height(110.dp).padding(horizontal = 16.dp).semantics { contentDescription = "Waveform of the whole track with loop markers" },
            onDragMarker = { isB, ms -> if (isB) { focusB = true; setB(ms) } else { focusB = false; setA(ms) } },
        )
        Spacer(Modifier.height(16.dp))
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            SegmentedButton(selected = !focusB, onClick = { focusB = false }, shape = SegmentedButtonDefaults.itemShape(0, 2)) { Text("A  ${formatPrecise(aMs)}") }
            SegmentedButton(selected = focusB, onClick = { focusB = true }, shape = SegmentedButtonDefaults.itemShape(1, 2)) { Text("B  ${formatPrecise(bMs)}") }
        }
        Spacer(Modifier.height(8.dp))
        // zoomed view around the focused marker (±3 s)
        val center = if (focusB) bMs else aMs
        val from = (center - 3000).coerceAtLeast(0)
        val to = (center + 3000).coerceAtMost(totalMs)
        Waveform(wave, from, to, hopMs, aMs, bMs, colors.accent, if (colors.isDark) Color(0xFF8E8E93) else Color(0xFF636366),
            Modifier.fillMaxWidth().height(90.dp).padding(horizontal = 16.dp).semantics { contentDescription = "Zoomed waveform around marker ${if (focusB) "B" else "A"}" },
            onDragMarker = { isB, ms -> if (isB) setB(ms) else setA(ms) },
        )
        Spacer(Modifier.height(8.dp))
        val steps = listOf(-1000L, -100L, -10L, 10L, 100L, 1000L)
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
            steps.forEach { d ->
                TextButton(onClick = { if (focusB) setB(bMs + d) else setA(aMs + d) }) {
                    Text((if (d > 0) "+" else "−") + if (abs(d) >= 1000) "${abs(d) / 1000}s" else "${abs(d)}ms")
                }
            }
        }
        Text("Loop length ${formatDuration(bMs - aMs)} (${formatPrecise(bMs - aMs)}) · ${(100 * (bMs - aMs) / usableMs.coerceAtLeast(1))} % of the song", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 20.dp))
        Spacer(Modifier.height(16.dp))
        Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = {
                if (loop.previewing == -1) vm.stopPreview()
                else c.playback.loops.previewRegion(aMs * rate / 1000, bMs * rate / 1000, rate)
            }) { Text(if (loop.previewing == -1) "Stop preview" else "Preview seam") }
            Button(
                onClick = { c.playback.loops.saveManual(aMs * rate / 1000, bMs * rate / 1000, rate) { onBack() } },
                colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent),
            ) { Text("Save loop") }
        }
        if (!ui?.candidates.isNullOrEmpty() || ui?.selection != null) {
            TextButton(onClick = { vm.revertToAutomatic(); onBack() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Use the recommended loop instead") }
        }
        Text(
            "Preview jumps to 4 seconds before B so you can hear the transition back to A. A short crossfade tuned to the audio at the seam is applied automatically.",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(20.dp),
        )
    }
}

private const val MIN_LOOP_MS = 1000L

@Composable
private fun Waveform(
    wave: ByteArray, fromMs: Long, toMs: Long, hopMs: Double, aMs: Long, bMs: Long, accent: Color, bar: Color,
    modifier: Modifier, onDragMarker: (isB: Boolean, ms: Long) -> Unit,
) {
    var dragging by remember { mutableStateOf<Boolean?>(null) }
    val span = (toMs - fromMs).coerceAtLeast(1)
    Canvas(
        modifier
            .pointerInput(fromMs, toMs, aMs, bMs) {
                detectTapGestures { o ->
                    val ms = fromMs + (o.x / size.width * span).toLong()
                    onDragMarker(abs(ms - bMs) < abs(ms - aMs), ms)
                }
            }
            .pointerInput(fromMs, toMs) {
                detectDragGestures(
                    onDragStart = { o ->
                        val ms = fromMs + (o.x / size.width * span).toLong()
                        dragging = abs(ms - bMs) < abs(ms - aMs)
                    },
                    onDragEnd = { dragging = null },
                    onDragCancel = { dragging = null },
                ) { change, _ ->
                    val ms = fromMs + (change.position.x / size.width * span).toLong().coerceIn(0, span)
                    dragging?.let { onDragMarker(it, ms) }
                }
            },
    ) {
        val w = size.width
        val h = size.height
        val mid = h / 2
        val bars = (w / 3f).toInt().coerceAtLeast(1)
        for (i in 0 until bars) {
            val ms0 = fromMs + span * i / bars
            val ms1 = fromMs + span * (i + 1) / bars
            var pk = 0
            var idx = (ms0 / hopMs).toInt()
            val end = (ms1 / hopMs).toInt().coerceAtLeast(idx + 1)
            while (idx < end && idx < wave.size) { pk = maxOf(pk, wave[idx].toInt() and 0xff); idx++ }
            val amp = (pk / 255f) * (h / 2 - 2)
            val x = i * w / bars
            val inside = ms0 in aMs..bMs
            drawRect(if (inside) accent.copy(alpha = 0.85f) else bar.copy(alpha = 0.6f), Offset(x, mid - amp), Size((w / bars - 1f).coerceAtLeast(1f), amp * 2 + 1))
        }
        fun marker(ms: Long, label: Color) {
            if (ms < fromMs || ms > toMs) return
            val x = (ms - fromMs).toFloat() / span * w
            drawLine(label, Offset(x, 0f), Offset(x, h), strokeWidth = 4f)
            drawCircle(label, 9f, Offset(x, 9f))
        }
        marker(aMs, accent)
        marker(bMs, accent)
    }
}
