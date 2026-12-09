package com.seemless.desktop.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.seemless.core.recap.AchievementState
import com.seemless.core.recap.MedalArt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.awt.BasicStroke
import java.awt.Font
import java.awt.GradientPaint
import java.awt.RenderingHints
import java.awt.geom.Ellipse2D
import java.awt.geom.Path2D
import java.awt.geom.RoundRectangle2D
import java.awt.image.BufferedImage
import java.io.File
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import javax.imageio.ImageIO

/** Achievements as a grid of Seemless medals: in colour once unlocked, grey while locked. */
@Composable
fun AchievementsScreen() {
    val s = LocalServices.current
    val list by produceState(emptyList<AchievementState>()) { value = withContext(Dispatchers.IO) { s.history.checkAchievements(); s.history.achievements() } }
    var open by remember { mutableStateOf<AchievementState?>(null) }
    LazyVerticalGrid(GridCells.Adaptive(150.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 24.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item(span = { GridItemSpan(maxLineSpan) }) { Title("Achievements", "${list.count { it.unlocked }} of ${list.size} unlocked") }
        for ((cat, group) in list.groupBy { it.def.category }) {
            item(span = { GridItemSpan(maxLineSpan) }) { Text(cat.title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 8.dp)) }
            items(group.size) { i ->
                val a = group[i]
                Column(Modifier.clip(RoundedCornerShape(14.dp)).background(MaterialTheme.colorScheme.surface).clickable { open = a }.padding(10.dp),
                    horizontalAlignment = Alignment.CenterHorizontally) {
                    Medal(a, 72.dp)
                    Spacer(Modifier.height(6.dp))
                    Text(a.def.title, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center, maxLines = 2,
                        color = if (a.unlocked) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
                    if (a.unlocked) Text(a.unlockedAt!!.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.SHORT)), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                    else LinearProgressIndicator(progress = { a.fraction }, modifier = Modifier.fillMaxWidth().padding(top = 4.dp))
                }
            }
        }
    }
    open?.let { a ->
        var msg by remember(a) { mutableStateOf<String?>(null) }
        AlertDialog(
            onDismissRequest = { open = null },
            icon = { Medal(a, 96.dp) },
            title = { Text(a.def.title) },
            text = {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(a.def.description)
                    Text(a.def.category.title, style = MaterialTheme.typography.labelMedium)
                    Text(if (a.unlocked) "Unlocked ${a.unlockedAt!!.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG))}" else "%,d of %,d".format(a.progress.coerceAtMost(a.def.target), a.def.target),
                        style = MaterialTheme.typography.labelMedium)
                    msg?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                }
            },
            confirmButton = {
                if (a.unlocked) TextButton(onClick = {
                    saveFile("Seemless ${a.def.title.replace(Regex("[^A-Za-z0-9 ]"), "")}.png")?.let { f -> msg = if (runCatching { AchievementImage.write(a, f) }.isSuccess) "Saved to ${f.name}" else "Couldn't save the image" }
                }) { Text("Save image to share") }
            },
            dismissButton = { TextButton(onClick = { open = null }) { Text("Close") } },
        )
    }
}

@Composable
fun Medal(a: AchievementState, size: Dp) {
    Canvas(Modifier.size(size)) {
        val s = this.size.minDimension
        val hue = if (a.unlocked) Color(MedalArt.hue(a.def.category)) else Color(0xFF8E8E93)
        val light = if (a.unlocked) Color(MedalArt.lighten(MedalArt.hue(a.def.category))) else Color(0xFFC7C7CC)
        val p = Path()
        val m = s * 0.9f
        for (op in MedalArt.outline(a.def.category, m)) when (op) {
            is MedalArt.MoveTo -> p.moveTo(op.x + s * 0.05f, op.y)
            is MedalArt.LineTo -> p.lineTo(op.x + s * 0.05f, op.y)
            is MedalArt.QuadTo -> p.quadraticBezierTo(op.cx + s * 0.05f, op.cy, op.x + s * 0.05f, op.y)
            MedalArt.Close -> p.close()
            is MedalArt.Circle -> p.addOval(androidx.compose.ui.geometry.Rect(Offset(op.cx + s * 0.05f, op.cy), op.r))
            is MedalArt.RoundRect -> p.addRoundRect(androidx.compose.ui.geometry.RoundRect(op.l + s * 0.05f, op.t, op.r + s * 0.05f, op.b, androidx.compose.ui.geometry.CornerRadius(op.radius)))
        }
        drawPath(p, Brush.linearGradient(listOf(light, hue), Offset.Zero, Offset(s, s)))
        drawPath(p, Color.White.copy(alpha = 0.33f), style = Stroke(s * 0.025f))
        drawCircle(Color.White.copy(alpha = 0.5f), s * 0.25f * 0.9f, Offset(s / 2, m / 2), style = Stroke(s * 0.012f))
        val (t, n) = MedalArt.tier(a)
        val pip = s * 0.03f
        for (i in 0 until n) drawCircle(if (i < t) hue else Color.White.copy(alpha = 0.27f), pip, Offset(s / 2 - n * pip * 1.5f + pip * 1.5f + i * pip * 3, s * 0.97f))
    }
}

/** The shareable image (1080×1350) drawn with Java 2D: medal, name, description, milestone, date, Seemless. */
object AchievementImage {
    fun write(a: AchievementState, f: File) {
        val w = 1080; val h = 1350
        val img = BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB)
        val g = img.createGraphics()
        g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
        g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON)
        g.paint = GradientPaint(0f, 0f, java.awt.Color(0x15151C), 0f, h.toFloat(), java.awt.Color(0x07070A)); g.fillRect(0, 0, w, h)
        val hue = MedalArt.hue(a.def.category)
        val size = 420f; val ox = (w - size) / 2 + size * 0.05f; val oy = 260f
        val path = Path2D.Float()
        val shapes = ArrayList<java.awt.Shape>()
        for (op in MedalArt.outline(a.def.category, size * 0.9f)) when (op) {
            is MedalArt.MoveTo -> path.moveTo(ox + op.x, oy + op.y)
            is MedalArt.LineTo -> path.lineTo(ox + op.x, oy + op.y)
            is MedalArt.QuadTo -> path.quadTo(ox + op.cx, oy + op.cy, ox + op.x, oy + op.y)
            MedalArt.Close -> path.closePath()
            is MedalArt.Circle -> shapes += Ellipse2D.Float(ox + op.cx - op.r, oy + op.cy - op.r, op.r * 2, op.r * 2)
            is MedalArt.RoundRect -> shapes += RoundRectangle2D.Float(ox + op.l, oy + op.t, op.r - op.l, op.b - op.t, op.radius * 2, op.radius * 2)
        }
        shapes += path
        g.paint = GradientPaint(ox, oy, java.awt.Color(MedalArt.lighten(hue)), ox + size, oy + size, java.awt.Color(hue))
        shapes.forEach(g::fill)
        g.paint = java.awt.Color(255, 255, 255, 85); g.stroke = BasicStroke(size * 0.025f); shapes.forEach(g::draw)
        fun text(s: String, y: Int, sizePt: Int, bold: Boolean, color: java.awt.Color) {
            g.font = Font(Font.SANS_SERIF, if (bold) Font.BOLD else Font.PLAIN, sizePt); g.color = color
            g.drawString(s, (w - g.fontMetrics.stringWidth(s)) / 2, y)
        }
        text(MedalArt.short(a.def.target), (oy + size * 0.45f + size * 0.07f).toInt(), (size * 0.19f).toInt(), true, java.awt.Color.WHITE)
        text("ACHIEVEMENT UNLOCKED", 170, 34, true, java.awt.Color(hue))
        text(a.def.title, 830, 78, true, java.awt.Color.WHITE)
        text(a.def.description, 905, 42, false, java.awt.Color(255, 255, 255, 204))
        text("Milestone %,d · %s".format(a.def.target, a.def.category.title), 980, 38, false, java.awt.Color(255, 255, 255, 153))
        a.unlockedAt?.let { text("Unlocked " + it.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG)), 1040, 38, false, java.awt.Color(255, 255, 255, 153)) }
        text("Seemless", h - 90, 44, true, java.awt.Color(255, 255, 255, 221))
        g.dispose()
        ImageIO.write(img, "png", f)
    }
}
