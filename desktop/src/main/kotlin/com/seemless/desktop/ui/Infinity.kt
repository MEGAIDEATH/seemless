package com.seemless.desktop.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.cos
import kotlin.math.sin

/**
 * Shown instead of the progress bar while Smart Loop repeats a loop: the position travels around an
 * infinity sign (the intro is the lead-in on the right). Clicking moves within the loop.
 */
@Composable
fun InfinityProgress(posMs: Long, aMs: Long, bMs: Long, passes: Int, width: Dp, onSeek: (Long) -> Unit) {
    val fg = MaterialTheme.colorScheme.onSurface
    val accent = MaterialTheme.colorScheme.primary
    val len = (bMs - aMs).coerceAtLeast(1)
    val inIntro = posMs < aMs
    val frac = if (inIntro) posMs.toFloat() / aMs.coerceAtLeast(1) else ((posMs - aMs).toFloat() / len).coerceIn(0f, 1f)
    Column {
        Canvas(Modifier.width(width).height(34.dp).pointerInput(aMs, bMs) {
            detectTapGestures { o -> onSeek(aMs + ((o.x / size.width).coerceIn(0f, 1f) * len).toLong()) }
        }) {
            val cx = size.width / 2; val cy = size.height / 2; val ax = size.width * 0.3f
            fun pt(t: Double): Offset { val d = 1 + sin(t) * sin(t); return Offset(cx + (ax * cos(t) / d).toFloat(), cy + (ax * sin(t) * cos(t) / d).toFloat() * 0.9f) }
            val path = Path()
            for (i in 0..200) { val p = pt(2 * Math.PI * i / 200); if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y) }
            drawPath(path, fg.copy(alpha = 0.2f), style = Stroke(4f, cap = StrokeCap.Round))
            val start = pt(0.0); val lead = Offset(size.width - 2f, cy)
            if (inIntro) {
                drawLine(fg.copy(alpha = 0.2f), lead, start, 4f, StrokeCap.Round)
                val p = Offset(lead.x + (start.x - lead.x) * frac, cy)
                drawLine(fg, lead, p, 4f, StrokeCap.Round); drawCircle(accent, 6f, p)
            } else {
                val done = Path(); val steps = (200 * frac).toInt().coerceAtLeast(1)
                for (i in 0..steps) { val p = pt(2 * Math.PI * frac * i / steps); if (i == 0) done.moveTo(p.x, p.y) else done.lineTo(p.x, p.y) }
                drawPath(done, accent, style = Stroke(4f, cap = StrokeCap.Round)); drawCircle(accent, 7f, pt(2 * Math.PI * frac))
            }
        }
        Row(Modifier.width(width)) {
            Text(if (inIntro) "Intro · ${fmt(posMs)}" else "Loop ${passes + 1}", style = MaterialTheme.typography.labelSmall)
            Spacer(Modifier.weight(1f))
            Text("Smart Loop · ${fmt(aMs)} – ${fmt(bMs)}", style = MaterialTheme.typography.labelSmall)
        }
    }
}
