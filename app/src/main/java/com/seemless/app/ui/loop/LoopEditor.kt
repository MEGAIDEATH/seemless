package com.seemless.app.ui.loop

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.material3.Slider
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
import com.seemless.app.loop.toTransition
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.components.formatPrecise
import com.seemless.app.ui.player.PlayerViewModel
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.loopengine.FadeShape
import com.seemless.loopengine.SongTransition
import com.seemless.loopengine.TransitionRules
import kotlinx.coroutines.flow.flowOf
import kotlin.math.abs

/**
 * Full-song transition editor. The song always plays from its start to the ENDING point; there
 * the ending blends into the INTRODUCTION point and the whole song plays again. Both points are
 * held to the song's two ends ([TransitionRules]) so a transition can never become a loop of a
 * section in the middle.
 */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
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
                Text("Edit Transition", style = MaterialTheme.typography.titleLarge)
                Text(t?.title ?: "", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
        }
        val analysis = ui?.analysis
        val wave = analysis?.waveform
        val rate = analysis?.sampleRate
        val totalFrames = analysis?.totalFrames
        if (t == null) { Text("Nothing is playing.", Modifier.padding(20.dp)); return@Column }
        if (wave == null || rate == null || totalFrames == null || analysis.waveformHopSeconds == null || !analysis.isFullSong) {
            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("The waveform is created when the song is analysed.", style = MaterialTheme.typography.bodyMedium)
                if (loop.analyzing) LinearProgressIndicator(progress = { loop.progress }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
                else Button(onClick = vm::reanalyze) { Text("Analyse this song") }
            }
            return@Column
        }
        val totalMs = totalFrames * 1000 / rate
        val hopMs = analysis.waveformHopSeconds * 1000
        val bounds = remember(totalFrames, rate) { TransitionRules.bounds(totalFrames, rate) }
        val start: SongTransition = remember(t.id, ui?.candidates?.size, loop.resolved) {
            loop.resolved?.transition?.rescaled(loop.resolved!!.sampleRate, rate)
                ?: ui?.candidates?.firstOrNull()?.toTransition()
                ?: SongTransition(
                    outStartFrame = (analysis.contentEndFrame ?: totalFrames) - rate * 2L,
                    inStartFrame = analysis.introStartFrame ?: 0, crossfadeFrames = rate * 2,
                )
        }
        var outMs by remember(t.id, start) { mutableLongStateOf(start.outStartFrame * 1000 / rate) }
        var inMs by remember(t.id, start) { mutableLongStateOf(start.inStartFrame * 1000 / rate) }
        var xfIndex by remember(t.id, start) { mutableStateOf(CROSSFADES_MS.indices.minByOrNull { abs(CROSSFADES_MS[it] - start.crossfadeFrames * 1000L / rate) } ?: 5) }
        var shape by remember(t.id, start) { mutableStateOf(start.shape) }
        var focusOut by remember { mutableStateOf(true) }
        var error by remember { mutableStateOf<String?>(null) }
        val xfMs = CROSSFADES_MS[xfIndex]
        fun current(): SongTransition {
            // clamp before constructing: a transition always ends after it begins
            val out = (outMs * rate / 1000).coerceIn(bounds.minOut, bounds.maxOut).coerceAtLeast(2)
            val inn = (inMs * rate / 1000).coerceIn(bounds.minIn, bounds.maxIn).coerceAtMost(out - 2)
            val xf = (xfMs * rate / 1000).coerceIn(bounds.minCrossfade.toLong(), bounds.maxCrossfade.toLong()).coerceAtMost(out - inn - 1).toInt()
            return SongTransition(out, inn, xf, shape)
        }
        fun setOut(v: Long) { outMs = v.coerceIn(bounds.minOut * 1000 / rate, bounds.maxOut * 1000 / rate); error = null }
        fun setIn(v: Long) { inMs = v.coerceIn(bounds.minIn * 1000 / rate, bounds.maxIn * 1000 / rate); error = null }
        LaunchedEffect(outMs, inMs, xfIndex, shape) { if (loop.previewing == -1) vm.stopPreview() }

        Text("The song plays from its start to the ending point. There the ending blends into the introduction and the whole song plays again.",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(horizontal = 20.dp))
        Spacer(Modifier.height(8.dp))
        val bar = if (colors.isDark) Color(0xFF8E8E93) else Color(0xFF636366)
        // the whole song, with the two overlapping regions
        Waveform(wave, 0, totalMs, hopMs, inMs, outMs, xfMs, colors.accent, bar,
            Modifier.fillMaxWidth().height(110.dp).padding(horizontal = 16.dp).semantics { contentDescription = "Waveform of the whole song with the ending and introduction regions" },
            onDragMarker = { isOut, ms -> if (isOut) { focusOut = true; setOut(ms) } else { focusOut = false; setIn(ms) } },
        )
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Text("Introduction", style = MaterialTheme.typography.labelSmall, color = colors.secondaryText)
            Spacer(Modifier.weight(1f))
            Text("Ending", style = MaterialTheme.typography.labelSmall, color = colors.secondaryText)
        }
        Spacer(Modifier.height(12.dp))
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            SegmentedButton(selected = focusOut, onClick = { focusOut = true }, shape = SegmentedButtonDefaults.itemShape(0, 2)) { Text("Ending  ${formatPrecise(outMs)}") }
            SegmentedButton(selected = !focusOut, onClick = { focusOut = false }, shape = SegmentedButtonDefaults.itemShape(1, 2)) { Text("Intro  ${formatPrecise(inMs)}") }
        }
        Spacer(Modifier.height(8.dp))
        // zoomed view of the focused region: its overlap and 3 s around it
        val center = if (focusOut) outMs else inMs
        val from = (center - 3000).coerceAtLeast(0)
        val to = (center + xfMs + 3000).coerceAtMost(totalMs)
        Waveform(wave, from, to, hopMs, inMs, outMs, xfMs, colors.accent, bar,
            Modifier.fillMaxWidth().height(90.dp).padding(horizontal = 16.dp).semantics { contentDescription = "Zoomed waveform around the ${if (focusOut) "ending" else "introduction"} point" },
            onDragMarker = { isOut, ms -> if (isOut) setOut(ms) else setIn(ms) },
        )
        Spacer(Modifier.height(8.dp))
        val steps = listOf(-1000L, -100L, -10L, 10L, 100L, 1000L)
        FlowRow(Modifier.fillMaxWidth().padding(horizontal = 8.dp), horizontalArrangement = Arrangement.Center) {
            steps.forEach { d ->
                TextButton(onClick = { if (focusOut) setOut(outMs + d) else setIn(inMs + d) }) {
                    Text((if (d > 0) "+" else "−") + if (abs(d) >= 1000) "${abs(d) / 1000}s" else "${abs(d)}ms")
                }
            }
        }
        Text("Crossfade ${if (xfMs < 1000) "$xfMs ms" else "%.1f s".format(xfMs / 1000.0)}", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 20.dp))
        Slider(
            value = xfIndex.toFloat(), onValueChange = { xfIndex = it.toInt().coerceIn(CROSSFADES_MS.indices) },
            valueRange = 0f..(CROSSFADES_MS.size - 1).toFloat(), steps = CROSSFADES_MS.size - 2,
            modifier = Modifier.padding(horizontal = 16.dp).semantics { contentDescription = "Crossfade length" },
        )
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            SegmentedButton(selected = shape == FadeShape.EQUAL_POWER, onClick = { shape = FadeShape.EQUAL_POWER }, shape = SegmentedButtonDefaults.itemShape(0, 2)) { Text("Both blend") }
            SegmentedButton(selected = shape == FadeShape.INTRO_AT_FULL, onClick = { shape = FadeShape.INTRO_AT_FULL }, shape = SegmentedButtonDefaults.itemShape(1, 2)) { Text("Intro at full level") }
        }
        Text(
            "Each repetition plays ${formatDuration(outMs - inMs)} of the ${formatDuration(totalMs)} song" +
                (if (inMs > 0) "; it re-enters ${formatPrecise(inMs)} into the introduction." else "."),
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
        )
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 20.dp)) }
        Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = {
                if (loop.previewing == -1) vm.stopPreview() else c.playback.loops.previewTransition(current(), rate)
            }) { Text(if (loop.previewing == -1) "Stop preview" else "Preview transition") }
            Button(
                onClick = { c.playback.loops.saveManual(current(), rate, onSaved = { onBack() }, onError = { error = it }) },
                colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent),
            ) { Text("Save transition") }
        }
        if (!ui?.candidates.isNullOrEmpty() || ui?.selection != null) {
            TextButton(onClick = { vm.revertToAutomatic(); onBack() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Use the recommended transition instead") }
        }
        Text(
            "Preview starts 6 seconds before the ending point so you hear the end flowing into the beginning.",
            style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(20.dp),
        )
    }
}

private val CROSSFADES_MS = longArrayOf(20, 50, 100, 250, 500, 1000, 1500, 2000, 3000, 4000, 6000, 8000, 10000, 12000, 15000)

@Composable
private fun Waveform(
    wave: ByteArray, fromMs: Long, toMs: Long, hopMs: Double, inMs: Long, outMs: Long, xfMs: Long, accent: Color, bar: Color,
    modifier: Modifier, onDragMarker: (isOut: Boolean, ms: Long) -> Unit,
) {
    var dragging by remember { mutableStateOf<Boolean?>(null) }
    val span = (toMs - fromMs).coerceAtLeast(1)
    Canvas(
        modifier
            .pointerInput(fromMs, toMs, inMs, outMs) {
                detectTapGestures { o ->
                    val ms = fromMs + (o.x / size.width * span).toLong()
                    onDragMarker(abs(ms - outMs) < abs(ms - inMs), ms)
                }
            }
            .pointerInput(fromMs, toMs) {
                detectDragGestures(
                    onDragStart = { o ->
                        val ms = fromMs + (o.x / size.width * span).toLong()
                        dragging = abs(ms - outMs) < abs(ms - inMs)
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
            // the two regions that sound together during the transition are highlighted;
            // what is skipped on repetitions (before the intro point, after the ending's overlap) is dimmed
            val overlap = ms0 in inMs..(inMs + xfMs) || ms0 in outMs..(outMs + xfMs)
            val skipped = ms0 < inMs || ms0 > outMs + xfMs
            val color = when {
                overlap -> accent.copy(alpha = 0.9f)
                skipped -> bar.copy(alpha = 0.25f)
                else -> bar.copy(alpha = 0.6f)
            }
            drawRect(color, Offset(x, mid - amp), Size((w / bars - 1f).coerceAtLeast(1f), amp * 2 + 1))
        }
        fun marker(ms: Long) {
            if (ms < fromMs || ms > toMs) return
            val x = (ms - fromMs).toFloat() / span * w
            drawLine(accent, Offset(x, 0f), Offset(x, h), strokeWidth = 4f)
            drawCircle(accent, 9f, Offset(x, 9f))
        }
        marker(inMs)
        marker(outMs)
    }
}
