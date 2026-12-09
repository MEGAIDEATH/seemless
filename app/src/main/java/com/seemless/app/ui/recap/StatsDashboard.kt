package com.seemless.app.ui.recap

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DateRangePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDateRangePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.SectionHeader
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.recap.PeriodRecap
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.recap.Tally
import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlin.math.atan2
import kotlin.math.hypot

/** Distinct, saturated colours for categories (the last one is "other"). */
private val PALETTE = listOf(
    Color(0xFF5B8FF9), Color(0xFF61DDAA), Color(0xFFF6BD16), Color(0xFFE8684A),
    Color(0xFF9270CA), Color(0xFF6DC8EC), Color(0xFFFF9D4D), Color(0xFFFF99C3),
)
private val OTHER = Color(0xFF8E8E93)

private enum class StatRange(val label: String) { DAY("Daily"), WEEK("Weekly"), MONTH("Monthly"), YEAR("Yearly"), ALL("All time"), CUSTOM("Custom") }

/** The statistics dashboard: listening of a day, week, month, year, all time or any range, as charts. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun StatsDashboard(changes: Long?) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    var range by rememberSaveable { mutableStateOf(StatRange.MONTH) }
    var customStart by rememberSaveable { mutableStateOf(LocalDate.now().minusDays(29).toEpochDay()) }
    var customEnd by rememberSaveable { mutableStateOf(LocalDate.now().toEpochDay()) }
    var picking by remember { mutableStateOf(false) }
    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        for (r in StatRange.entries) FilterChip(selected = range == r, onClick = { range = r; if (r == StatRange.CUSTOM) picking = true }, label = { Text(r.label, maxLines = 1) })
    }
    if (picking) {
        val state = rememberDateRangePickerState(
            initialSelectedStartDateMillis = LocalDate.ofEpochDay(customStart).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
            initialSelectedEndDateMillis = LocalDate.ofEpochDay(customEnd).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
        )
        DatePickerDialog(onDismissRequest = { picking = false }, confirmButton = {
            TextButton(onClick = {
                val s = state.selectedStartDateMillis; val e = state.selectedEndDateMillis ?: s
                if (s != null && e != null) {
                    customStart = Instant.ofEpochMilli(s).atZone(ZoneOffset.UTC).toLocalDate().toEpochDay()
                    customEnd = Instant.ofEpochMilli(e).atZone(ZoneOffset.UTC).toLocalDate().toEpochDay()
                }
                picking = false
            }) { Text("Show") }
        }, dismissButton = { TextButton(onClick = { picking = false }) { Text("Cancel") } }) {
            DateRangePicker(state, Modifier.height(480.dp))
        }
    }
    val today = LocalDate.now()
    val r by produceState<PeriodRecap?>(null, range, customStart, customEnd, changes) {
        value = when (range) {
            StatRange.DAY -> c.recaps.period(RecapPeriod.DAY, today)
            StatRange.WEEK -> c.recaps.period(RecapPeriod.WEEK, today)
            StatRange.MONTH -> c.recaps.period(RecapPeriod.MONTH, today)
            StatRange.YEAR -> c.recaps.period(RecapPeriod.YEAR, today)
            StatRange.ALL -> c.recaps.range(null, today)
            StatRange.CUSTOM -> c.recaps.range(LocalDate.ofEpochDay(customStart), LocalDate.ofEpochDay(customEnd))
        }
    }
    val x = r ?: return
    val fmt = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
    Text(if (x.start == x.end) x.start.format(fmt) else "${x.start.format(fmt)} – ${x.end.format(fmt)}", color = colors.secondaryText, modifier = Modifier.padding(horizontal = 16.dp))
    if (!x.hasListening) {
        Text("No listening in this range yet.", modifier = Modifier.padding(16.dp), color = colors.secondaryText)
        return
    }
    // headline numbers
    FlowRow(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Tile("%,d".format(x.minutes), "minutes", PALETTE[0])
        Tile("%,d".format(x.plays), "plays", PALETTE[1])
        Tile("%,d".format(x.uniqueTracks), "songs", PALETTE[2])
        Tile("%,d".format(x.uniqueArtists), "artists", PALETTE[3])
        Tile("%,d".format(x.uniqueAlbums), "albums", PALETTE[4])
        Tile("%,d".format(x.newArtists.size), "new artists", PALETTE[5])
    }
    Donut("Genres", "Share of listening time", x.topGenres, x.listenedMs, "Other or untagged")
    Donut("Artists", "Share of listening time", x.topArtists.take(6), x.listenedMs, "Other artists")
    HBars("Top artists", "minutes", x.topArtists.take(8))
    HBars("Top albums", "minutes", x.topAlbums.take(8))
    // listening over time: per day for short ranges, per month for long ones
    val days = x.dailyMs
    if (days.size > 1) {
        if (days.size <= 62) Line("Listening minutes per day", days.map { it.second / 60_000.0 }, days.map { it.first.format(DateTimeFormatter.ofPattern("d MMM")) }, "min")
        else {
            val months = days.groupBy { YearMonth.from(it.first) }.toSortedMap().map { (m, l) -> m to l.sumOf { it.second } / 60_000.0 }
            Line("Listening minutes per month", months.map { it.second }, months.map { it.first.format(DateTimeFormatter.ofPattern("MMM yy")) }, "min")
        }
    }
    Columns("Listening by hour of day", x.hourlyMs.map { it / 60_000.0 }, (0 until 24).map { "%02d:00".format(it) }, "min")
    if (days.size >= 7) Heatmap("Calendar", days)
}

@Composable
private fun Tile(value: String, label: String, color: Color) {
    val colors = LocalSeemlessColors.current
    Column(Modifier.clip(RoundedCornerShape(14.dp)).background(color.copy(alpha = 0.18f)).padding(horizontal = 14.dp, vertical = 10.dp)) {
        Text(value, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, color = color)
        Text(label, style = MaterialTheme.typography.labelMedium, color = colors.secondaryText)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Legend(items: List<Pair<Color, String>>) {
    FlowRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items.forEach { (col, s) ->
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 2.dp)) {
                Box(Modifier.size(10.dp).clip(CircleShape).background(col)); Spacer(Modifier.width(6.dp))
                Text(s, style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** Shown under a chart for the item the user tapped. */
@Composable
private fun Tip(text: String?) {
    val colors = LocalSeemlessColors.current
    Text(text ?: "Tap the chart for details", style = MaterialTheme.typography.bodySmall, color = if (text == null) colors.secondaryText else MaterialTheme.colorScheme.onBackground,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
}

private fun mins(ms: Long) = "%,d min".format(ms / 60_000)

/** Doughnut chart of shares of [total]; what the top items do not cover is "other". */
@Composable
private fun Donut(title: String, subtitle: String, top: List<Tally>, total: Long, otherLabel: String) {
    if (top.isEmpty() || total <= 0) return
    val shown = top.take(PALETTE.size - 1)
    val rest = (total - shown.sumOf { it.ms }).coerceAtLeast(0)
    val parts = shown.mapIndexed { i, t -> Triple(PALETTE[i], t.label, t.ms) } + if (rest > total / 200) listOf(Triple(OTHER, otherLabel, rest)) else emptyList()
    val sum = parts.sumOf { it.third }.toFloat()
    var sel by remember(title, top) { mutableStateOf<Int?>(null) }
    SectionHeader(title, subtitle = "$subtitle · minutes")
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Canvas(Modifier.size(150.dp).semantics { contentDescription = "$title chart: " + parts.joinToString { "${it.second} ${(it.third * 100 / sum).toInt()} percent" } }
            .pointerInput(parts) {
                detectTapGestures { p ->
                    val dx = p.x - size.width / 2f; val dy = p.y - size.height / 2f
                    if (hypot(dx, dy) > size.width / 2f) { sel = null; return@detectTapGestures }
                    var deg = Math.toDegrees(atan2(dy, dx).toDouble()).toFloat() + 90f
                    if (deg < 0) deg += 360f
                    var acc = 0f
                    sel = parts.indices.firstOrNull { i -> acc += parts[i].third / sum * 360f; deg <= acc }
                }
            }) {
            val stroke = size.minDimension * 0.18f
            var start = -90f
            parts.forEachIndexed { i, (col, _, v) ->
                val sweep = v / sum * 360f
                drawArc(if (sel == null || sel == i) col else col.copy(alpha = 0.35f), start, (sweep - 1.2f).coerceAtLeast(0.5f), false,
                    topLeft = Offset(stroke / 2, stroke / 2), size = Size(size.width - stroke, size.height - stroke), style = Stroke(if (sel == i) stroke * 1.15f else stroke))
                start += sweep
            }
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            parts.forEach { (col, label, v) ->
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 2.dp)) {
                    Box(Modifier.size(10.dp).clip(CircleShape).background(col)); Spacer(Modifier.width(6.dp))
                    Text("$label · ${(v * 100 / sum).toInt()}%", style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
    Tip(sel?.let { parts[it] }?.let { "${it.second}: ${mins(it.third)} (${"%.1f".format(it.third * 100 / sum)} %)" })
}

/** Horizontal bars, one colour per item, values in minutes. */
@Composable
private fun HBars(title: String, unit: String, items: List<Tally>) {
    if (items.isEmpty()) return
    val colors = LocalSeemlessColors.current
    val max = items.maxOf { it.ms }.coerceAtLeast(1)
    SectionHeader(title, subtitle = "Listening time, $unit")
    items.forEachIndexed { i, t ->
        val col = PALETTE[i % PALETTE.size]
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp).semantics(mergeDescendants = true) { contentDescription = "${t.label}: ${mins(t.ms)}, ${t.plays} plays" }) {
            Row {
                Text(t.label, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                Text("${mins(t.ms)} · ${t.plays} plays", style = MaterialTheme.typography.labelMedium, color = colors.secondaryText)
            }
            Canvas(Modifier.fillMaxWidth().height(10.dp)) {
                drawRoundRect(col.copy(alpha = 0.15f), size = size, cornerRadius = CornerRadius(size.height / 2))
                drawRoundRect(col, size = Size(size.width * t.ms / max, size.height), cornerRadius = CornerRadius(size.height / 2))
            }
        }
    }
}

/** A line with a filled area; tap a point for its value. */
@Composable
private fun Line(title: String, values: List<Double>, labels: List<String>, unit: String) {
    if (values.all { it <= 0 }) return
    val colors = LocalSeemlessColors.current
    val col = PALETTE[0]
    val max = values.max().coerceAtLeast(1.0)
    var sel by remember(title, values) { mutableStateOf<Int?>(null) }
    SectionHeader(title, subtitle = "Peak ${"%,.0f".format(max)} $unit")
    Canvas(Modifier.fillMaxWidth().height(140.dp).padding(horizontal = 16.dp).semantics { contentDescription = "$title chart" }
        .pointerInput(values) { detectTapGestures { p -> sel = ((p.x / size.width) * (values.size - 1)).let { Math.round(it) }.coerceIn(0, values.size - 1) } }) {
        val dx = size.width / (values.size - 1).coerceAtLeast(1)
        fun pt(i: Int) = Offset(i * dx, size.height - (values[i] / max * size.height * 0.92).toFloat())
        for (k in 1..3) drawLine(colors.secondaryText.copy(alpha = 0.15f), Offset(0f, size.height * k / 4), Offset(size.width, size.height * k / 4))
        val line = Path().apply { values.indices.forEach { if (it == 0) moveTo(pt(it).x, pt(it).y) else lineTo(pt(it).x, pt(it).y) } }
        val area = Path().apply { addPath(line); lineTo(size.width, size.height); lineTo(0f, size.height); close() }
        drawPath(area, col.copy(alpha = 0.18f))
        drawPath(line, col, style = Stroke(3.dp.toPx(), cap = StrokeCap.Round))
        sel?.let { drawCircle(PALETTE[3], 6.dp.toPx(), pt(it)) }
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        Text(labels.first(), style = MaterialTheme.typography.labelSmall, color = colors.secondaryText, modifier = Modifier.weight(1f))
        Text(labels.last(), style = MaterialTheme.typography.labelSmall, color = colors.secondaryText)
    }
    Legend(listOf(col to "Listening ($unit)"))
    Tip(sel?.let { "${labels[it]}: ${"%,.0f".format(values[it])} $unit" })
}

/** Columns coloured from cool (night) to warm (day); tap one for its value. */
@Composable
private fun Columns(title: String, values: List<Double>, labels: List<String>, unit: String) {
    if (values.all { it <= 0 }) return
    val colors = LocalSeemlessColors.current
    val max = values.max().coerceAtLeast(1.0)
    var sel by remember(title, values) { mutableStateOf<Int?>(null) }
    fun colOf(h: Int) = when (h) { in 5..10 -> PALETTE[2]; in 11..16 -> PALETTE[6]; in 17..21 -> PALETTE[4]; else -> PALETTE[0] }
    SectionHeader(title, subtitle = unit)
    Canvas(Modifier.fillMaxWidth().height(120.dp).padding(horizontal = 16.dp).semantics { contentDescription = "$title chart" }
        .pointerInput(values) { detectTapGestures { p -> sel = (p.x / size.width * values.size).toInt().coerceIn(0, values.size - 1) } }) {
        val w = size.width / values.size
        values.forEachIndexed { i, v ->
            val h = (v / max * size.height).toFloat()
            val col = colOf(i)
            drawRoundRect(if (sel == null || sel == i) col else col.copy(alpha = 0.4f), Offset(i * w + w * 0.12f, size.height - h), Size(w * 0.76f, h.coerceAtLeast(2f)), CornerRadius(3f, 3f))
        }
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        listOf("00", "06", "12", "18").forEach { Text(it, style = MaterialTheme.typography.labelSmall, color = colors.secondaryText, modifier = Modifier.weight(1f)) }
    }
    Legend(listOf(PALETTE[2] to "Morning", PALETTE[6] to "Afternoon", PALETTE[4] to "Evening", PALETTE[0] to "Night"))
    Tip(sel?.let { "${labels[it]}–${"%02d".format((it + 1) % 24)}:00: ${"%,.0f".format(values[it])} $unit" })
}

/** Weeks as columns, days as rows; deeper colour for more listening. */
@Composable
private fun Heatmap(title: String, days: List<Pair<LocalDate, Long>>) {
    val last = days.takeLast(26 * 7)
    val max = last.maxOf { it.second }.coerceAtLeast(1)
    val first = last.first().first
    val offset = first.dayOfWeek.value - 1
    val weeks = (last.size + offset + 6) / 7
    var sel by remember(title, days) { mutableStateOf<Int?>(null) }
    val col = PALETTE[1]
    SectionHeader(title, subtitle = "Each square is a day · Monday at the top")
    Canvas(Modifier.fillMaxWidth().height(120.dp).padding(horizontal = 16.dp).semantics { contentDescription = "Listening calendar" }
        .pointerInput(last) {
            detectTapGestures { p ->
                val cell = minOf(size.width.toFloat() / weeks, size.height / 7f)
                val i = (p.x / cell).toInt() * 7 + (p.y / cell).toInt() - offset
                sel = i.takeIf { it in last.indices }
            }
        }) {
        val cell = minOf(size.width / weeks, size.height / 7f)
        last.forEachIndexed { i, (_, ms) ->
            val k = i + offset
            val a = if (ms <= 0) 0.08f else 0.25f + 0.75f * (ms.toFloat() / max)
            drawRoundRect(if (sel == i) PALETTE[3] else col.copy(alpha = a), Offset((k / 7) * cell + 1, (k % 7) * cell + 1), Size(cell - 2, cell - 2), CornerRadius(2f, 2f))
        }
    }
    Legend(listOf(col.copy(alpha = 0.08f) to "None", col.copy(alpha = 0.5f) to "Some", col to "Most (${mins(max)})"))
    Tip(sel?.let { last[it] }?.let { "${it.first.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))}: ${mins(it.second)}" })
}

