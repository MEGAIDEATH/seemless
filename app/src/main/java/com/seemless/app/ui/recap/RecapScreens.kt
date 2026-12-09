package com.seemless.app.ui.recap

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.material.icons.filled.Share
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.EmojiEvents
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Category
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.seemless.app.data.db.ListenEntity
import com.seemless.app.ui.components.ArtworkById
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.SectionHeader
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.recap.AchievementCategory
import com.seemless.core.recap.AchievementState
import com.seemless.core.recap.DaySummary
import com.seemless.core.recap.PeriodRecap
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.recap.Tally
import com.seemless.core.recap.YearComparison
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/**
 * Listening Recap: a personal music journal by day, week, month and year, built from what was
 * actually heard. Days without listening show nothing rather than invented numbers.
 */
@Composable
fun RecapScreen(onAchievements: () -> Unit) {
    val c = LocalContainer.current
    var period by rememberSaveable { mutableStateOf(RecapPeriod.DAY) }
    var anchor by rememberSaveable { mutableStateOf(LocalDate.now().toEpochDay()) }
    var compare by rememberSaveable { mutableStateOf(false) }
    var calendar by rememberSaveable { mutableStateOf(false) }
    var stats by rememberSaveable { mutableStateOf(false) }
    val date = LocalDate.ofEpochDay(anchor)
    val changes by remember { c.recaps.observeChanges() }.collectAsState(initial = null)
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        LargeTitle("Listening Recap") {
            IconButton(onClick = onAchievements) { Icon(Icons.Filled.EmojiEvents, "Achievements") }
        }
        // scrolls sideways on narrow screens instead of squeezing the last chips
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = stats, onClick = { stats = !stats; compare = false; calendar = false }, label = { Text("Statistics") })
            for (p in RecapPeriod.entries) FilterChip(selected = period == p && !compare && !calendar && !stats, onClick = { period = p; compare = false; calendar = false; stats = false }, label = { Text(p.title(), maxLines = 1, softWrap = false) })
            FilterChip(selected = calendar, onClick = { calendar = !calendar; compare = false; stats = false }, label = { Text("Calendar") })
            FilterChip(selected = compare, onClick = { compare = !compare; calendar = false; stats = false }, label = { Text("Compare") })
        }
        if (stats) { StatsDashboard(changes); Spacer(Modifier.height(140.dp)); return@Column }
        if (compare) { CompareYears(); return@Column }
        if (calendar) {
            CalendarView(date, changes, onMonth = { anchor = it.toEpochDay() }, onDay = { anchor = it.toEpochDay(); period = RecapPeriod.DAY; calendar = false })
            Spacer(Modifier.height(140.dp))
            return@Column
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { anchor = step(period, date, -1).toEpochDay() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Previous") }
            Text(label(period, date), style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            IconButton(onClick = { anchor = step(period, date, 1).toEpochDay() }, enabled = step(period, date, 1) <= LocalDate.now()) {
                Icon(Icons.AutoMirrored.Filled.ArrowForward, "Next")
            }
        }
        if (period == RecapPeriod.DAY) {
            val day by produceState<Pair<DaySummary?, List<ListenEntity>>?>(null, anchor, changes) { value = c.recaps.day(date) to c.recaps.listensOn(date) }
            val d = day
            when {
                d == null -> Unit
                d.first?.hasListening != true -> NoListening(period)
                else -> DayView(d.first!!, d.second)
            }
        } else {
            val r by produceState<PeriodRecap?>(null, period, anchor, changes) { value = c.recaps.period(period, date) }
            r?.let { if (it.hasListening) PeriodView(it) else NoListening(period) }
        }
        Spacer(Modifier.height(140.dp))
    }
}

@Composable
private fun CalendarView(date: LocalDate, changes: Long?, onMonth: (LocalDate) -> Unit, onDay: (LocalDate) -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val month = java.time.YearMonth.from(date)
    val cal by produceState<com.seemless.core.recap.CalendarMonth?>(null, month, changes) { value = c.recaps.calendar(month) }
    Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = { onMonth(month.minusMonths(1).atDay(1)) }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Previous month") }
        Text(month.month.getDisplayName(java.time.format.TextStyle.FULL, java.util.Locale.getDefault()) + " " + month.year, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
        IconButton(onClick = { onMonth(month.plusMonths(1).atDay(1)) }, enabled = month < java.time.YearMonth.now()) { Icon(Icons.AutoMirrored.Filled.ArrowForward, "Next month") }
    }
    val m = cal ?: return
    Column(Modifier.padding(horizontal = 16.dp)) {
        Row {
            for (d in java.time.DayOfWeek.entries) Text(d.getDisplayName(java.time.format.TextStyle.NARROW, java.util.Locale.getDefault()), Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center, style = MaterialTheme.typography.labelSmall, color = colors.secondaryText)
        }
        for (week in m.weeks) Row {
            for (cell in week) Box(Modifier.weight(1f).aspectRatio(1f).padding(3.dp)) {
                if (cell != null) {
                    val accent = MaterialTheme.colorScheme.primary
                    Box(
                        Modifier.fillMaxSize().clip(RoundedCornerShape(8.dp))
                            .background(if (cell.level == 0) colors.secondaryText.copy(alpha = 0.08f) else accent.copy(alpha = 0.2f + 0.2f * cell.level))
                            .semantics { contentDescription = "${cell.date}: ${cell.listenedMs / 60_000} minutes" }
                            .clickable(enabled = cell.listenedMs > 0) { onDay(cell.date) },
                        contentAlignment = Alignment.Center,
                    ) { Text("${cell.date.dayOfMonth}", style = MaterialTheme.typography.labelMedium, color = if (cell.level >= 3) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface) }
                }
            }
        }
        Text("${m.activeDays} days with music · ${m.totalMs / 3_600_000} h ${m.totalMs / 60_000 % 60} min", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(top = 8.dp))
    }
}

private fun RecapPeriod.title() = when (this) { RecapPeriod.DAY -> "Daily"; RecapPeriod.WEEK -> "Weekly"; RecapPeriod.MONTH -> "Monthly"; RecapPeriod.YEAR -> "Yearly" }

private fun step(p: RecapPeriod, d: LocalDate, n: Long): LocalDate = when (p) {
    RecapPeriod.DAY -> d.plusDays(n); RecapPeriod.WEEK -> d.plusWeeks(n); RecapPeriod.MONTH -> d.plusMonths(n); RecapPeriod.YEAR -> d.plusYears(n)
}

private fun label(p: RecapPeriod, d: LocalDate): String = when (p) {
    RecapPeriod.DAY -> if (d == LocalDate.now()) "Today" else d.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL))
    RecapPeriod.WEEK -> { val s = d.minusDays((d.dayOfWeek.value - 1).toLong()); "Week of ${s.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))}" }
    RecapPeriod.MONTH -> d.format(DateTimeFormatter.ofPattern("MMMM yyyy"))
    RecapPeriod.YEAR -> "${d.year} Recap"
}

private fun minutes(ms: Long) = "%,d".format(ms / 60_000)

@Composable
private fun NoListening(p: RecapPeriod) {
    val colors = LocalSeemlessColors.current
    Text(
        "No listening recorded ${when (p) { RecapPeriod.DAY -> "on this day"; RecapPeriod.WEEK -> "this week"; RecapPeriod.MONTH -> "this month"; RecapPeriod.YEAR -> "this year" }}.",
        style = MaterialTheme.typography.bodyLarge, color = colors.secondaryText, modifier = Modifier.padding(24.dp),
    )
}

@Composable
private fun Hero(title: String, value: String, unit: String, subtitle: String?) {
    val colors = LocalSeemlessColors.current
    Column(
        Modifier.fillMaxWidth().padding(16.dp).clip(RoundedCornerShape(22.dp))
            .background(Brush.linearGradient(listOf(colors.accent, colors.accent.copy(alpha = 0.55f), Color(0xFF1C1C1E))))
            .padding(22.dp),
    ) {
        Text(title.uppercase(), color = Color.White.copy(alpha = 0.8f), style = MaterialTheme.typography.labelMedium, letterSpacing = 1.5.sp)
        Row(verticalAlignment = Alignment.Bottom) {
            Text(value, color = Color.White, fontSize = 56.sp, fontWeight = FontWeight.Black)
            Spacer(Modifier.width(8.dp))
            Text(unit, color = Color.White.copy(alpha = 0.85f), style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(bottom = 12.dp))
        }
        subtitle?.let { Text(it, color = Color.White.copy(alpha = 0.85f), style = MaterialTheme.typography.bodyMedium) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Stats(vararg items: Triple<ImageVector, String, String>) {
    FlowRow(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        for ((icon, value, label) in items) StatCard(icon, value, label)
    }
}

@Composable
private fun StatCard(icon: ImageVector, value: String, label: String) {
    val colors = LocalSeemlessColors.current
    Column(Modifier.width(104.dp).clip(RoundedCornerShape(16.dp)).background(colors.card).padding(12.dp)) {
        Icon(icon, null, tint = colors.accentText, modifier = Modifier.size(20.dp))
        Text(value, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, maxLines = 1)
        Text(label, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 2)
    }
}

@Composable
private fun Feature(caption: String, t: Tally?, detail: String) {
    if (t == null) return
    val colors = LocalSeemlessColors.current
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).clip(RoundedCornerShape(16.dp)).background(colors.card).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
        t.artTrackId?.let { ArtworkById(it, size = 44.dp, corner = 8.dp) } ?: Box(Modifier.size(44.dp).clip(RoundedCornerShape(8.dp)).background(colors.accent.copy(alpha = 0.3f)))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(caption.uppercase(), style = MaterialTheme.typography.labelSmall, color = colors.accentText, letterSpacing = 1.sp)
            Text(t.label, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listOfNotNull(t.sub, detail).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1)
        }
    }
}

@Composable
private fun TopList(title: String, items: List<Tally>, byPlays: Boolean) {
    if (items.isEmpty()) return
    val colors = LocalSeemlessColors.current
    SectionHeader(title)
    items.forEachIndexed { i, t ->
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("${i + 1}", style = MaterialTheme.typography.titleMedium, color = colors.accentText, modifier = Modifier.width(28.dp))
            t.artTrackId?.let { ArtworkById(it, size = 30.dp) }
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(t.label, maxLines = 1, overflow = TextOverflow.Ellipsis)
                t.sub?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1) }
            }
            Text(if (byPlays) "${t.plays} plays" else "${minutes(t.ms)} min", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        }
    }
}

/** A bar chart; [labels] under some bars. */
@Composable
private fun Bars(title: String, values: List<Long>, labels: List<String>, highlight: Int? = null) {
    if (values.all { it == 0L }) return
    val colors = LocalSeemlessColors.current
    SectionHeader(title)
    val max = values.maxOrNull()?.coerceAtLeast(1) ?: 1
    Canvas(Modifier.fillMaxWidth().height(120.dp).padding(horizontal = 16.dp)) {
        val w = size.width / values.size
        values.forEachIndexed { i, v ->
            val h = (v.toFloat() / max) * size.height
            drawRoundRect(if (i == highlight) colors.accent else colors.accent.copy(alpha = 0.45f), Offset(i * w + w * 0.15f, size.height - h), Size(w * 0.7f, h.coerceAtLeast(2f)), CornerRadius(4f, 4f))
        }
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        labels.forEach { Text(it, style = MaterialTheme.typography.labelSmall, color = colors.secondaryText, modifier = Modifier.weight(1f), maxLines = 1) }
    }
}

@Composable
private fun DayView(d: DaySummary, listens: List<ListenEntity>) {
    val colors = LocalSeemlessColors.current
    val topTrack = d.tracks.values.maxWithOrNull(compareBy<Tally> { it.plays }.thenBy { it.ms })
    val replayed = d.tracks.values.filter { it.plays >= 2 }.maxByOrNull { it.plays }
    Hero("Your day in music", minutes(d.listenedMs), "minutes", "${d.plays} songs heard${if (d.newArtists.isNotEmpty()) " · ${d.newArtists.size} new artists" else ""}")
    Stats(
        Triple(Icons.Filled.MusicNote, "${d.tracks.size}", "different songs"),
        Triple(Icons.Filled.Person, "${d.artists.size}", "artists"),
        Triple(Icons.Filled.Album, "${d.albums.size}", "albums"),
    )
    Spacer(Modifier.height(8.dp))
    Feature("Most played song", topTrack, topTrack?.let { "${it.plays} plays" } ?: "")
    Feature("Most played artist", d.artists.values.maxByOrNull { it.ms }, d.artists.values.maxByOrNull { it.ms }?.let { "${minutes(it.ms)} min" } ?: "")
    Feature("Most played album", d.albums.values.maxByOrNull { it.ms }, d.albums.values.maxByOrNull { it.ms }?.let { "${minutes(it.ms)} min" } ?: "")
    if (replayed != null && replayed.key != topTrack?.key) Feature("On repeat", replayed, "${replayed.plays} times")
    d.genres.values.sortedByDescending { it.ms }.take(3).takeIf { it.isNotEmpty() }?.let { g ->
        SectionHeader("Favourite genres")
        Text(g.joinToString("  ·  ") { it.label }, modifier = Modifier.padding(horizontal = 16.dp))
    }
    if (d.newArtists.isNotEmpty()) {
        SectionHeader("New to you")
        Text(d.newArtists.take(8).joinToString(", "), modifier = Modifier.padding(horizontal = 16.dp), color = colors.secondaryText)
    }
    Bars("Through the day", d.hourlyMs.toList(), listOf("0h", "", "", "", "", "", "6h", "", "", "", "", "", "12h", "", "", "", "", "", "18h", "", "", "", "", ""))
    SectionHeader("What you heard")
    val fmt = DateTimeFormatter.ofPattern("HH:mm")
    listens.forEach { l ->
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            l.trackId?.let { ArtworkById(it, size = 30.dp) }
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(l.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(listOfNotNull(l.artist, if (l.loopPass > 0) "seamless pass ${l.loopPass + 1}" else null).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1)
            }
            Text(java.time.Instant.ofEpochMilli(l.startedAt).atOffset(java.time.ZoneOffset.ofTotalSeconds(l.utcOffsetSeconds)).format(fmt),
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        }
    }
}

@Composable
private fun PeriodView(r: PeriodRecap) {
    val colors = LocalSeemlessColors.current
    val heroTitle = when (r.period) { RecapPeriod.WEEK -> "Your week"; RecapPeriod.MONTH -> "Your month"; else -> "Your ${r.start.year} in music" }
    Hero(heroTitle, minutes(r.listenedMs), "minutes", "${r.plays} plays across ${r.activeDays} days" + if (r.complete) "" else " · so far")
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val accent = MaterialTheme.colorScheme.primary
    androidx.compose.material3.TextButton(onClick = { com.seemless.app.recap.RecapCard.share(ctx, r, accent.toArgb()) }, modifier = Modifier.padding(start = 12.dp)) {
        Icon(Icons.Filled.Share, null); Spacer(Modifier.width(8.dp)); Text("Share recap card")
    }
    Stats(
        Triple(Icons.Filled.MusicNote, "${r.uniqueTracks}", "different songs"),
        Triple(Icons.Filled.Person, "${r.uniqueArtists}", "artists"),
        Triple(Icons.Filled.Album, "${r.uniqueAlbums}", "albums"),
        Triple(Icons.Filled.Category, "${r.uniqueGenres}", "genres"),
        Triple(Icons.Filled.CalendarMonth, "${r.activeDays}", "listening days"),
        Triple(Icons.Filled.LibraryMusic, "${r.newArtists.size}", "new artists"),
    )
    r.change?.let { ch ->
        val pct = ch.minutesPercent
        Text(
            buildString {
                append(if (pct == null) "" else if (pct >= 0) "▲ $pct% more listening than the previous ${r.period.name.lowercase()}. " else "▼ ${-pct}% less listening than the previous ${r.period.name.lowercase()}. ")
                if (ch.topArtistBefore != null && ch.topArtistNow != null && ch.topArtistBefore != ch.topArtistNow) append("Your top artist changed from ${ch.topArtistBefore} to ${ch.topArtistNow}.")
            },
            modifier = Modifier.padding(16.dp), color = colors.secondaryText,
        )
    }
    Feature("Top song", r.topTracks.firstOrNull(), r.topTracks.firstOrNull()?.let { "${it.plays} plays" } ?: "")
    Feature("Top artist", r.topArtists.firstOrNull(), r.topArtists.firstOrNull()?.let { "${minutes(it.ms)} min" } ?: "")
    Feature("Top album", r.topAlbums.firstOrNull(), r.topAlbums.firstOrNull()?.let { "${minutes(it.ms)} min" } ?: "")
    when (r.period) {
        RecapPeriod.YEAR -> Bars("Month by month", r.monthlyMs, listOf("J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"), r.monthlyMs.indexOf(r.monthlyMs.maxOrNull()))
        RecapPeriod.WEEK -> Bars("Day by day", r.dailyMs.map { it.second }, r.dailyMs.map { it.first.dayOfWeek.name.take(1) }, r.dailyMs.indexOfFirst { it == r.mostActiveDays.firstOrNull() })
        else -> Bars("Day by day", r.dailyMs.map { it.second }, r.dailyMs.map { if (it.first.dayOfMonth % 5 == 1) "${it.first.dayOfMonth}" else "" })
    }
    if (r.mostActiveDays.isNotEmpty() && r.period != RecapPeriod.WEEK) {
        SectionHeader("Most active days")
        r.mostActiveDays.forEach { (d, ms) -> Text("${d.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))} · ${minutes(ms)} min", modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp)) }
    }
    TopList("Top songs", r.topTracks.take(if (r.period == RecapPeriod.YEAR) 10 else 5), byPlays = true)
    TopList("Top artists", r.topArtists.take(5), byPlays = false)
    TopList("Top albums", r.topAlbums.take(5), byPlays = false)
    if (r.topGenres.isNotEmpty()) {
        SectionHeader("Top genres")
        r.topGenres.forEach { g ->
            Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
                Text("${g.label} · ${minutes(g.ms)} min")
                LinearProgressIndicator(progress = { g.ms.toFloat() / r.listenedMs.coerceAtLeast(1) }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
            }
        }
    }
    if (r.newArtists.isNotEmpty()) {
        SectionHeader("Discoveries")
        Text(r.newArtists.take(12).joinToString(", ") + if (r.newArtists.size > 12) " and ${r.newArtists.size - 12} more" else "", modifier = Modifier.padding(horizontal = 16.dp), color = colors.secondaryText)
    }
    if (r.milestones.isNotEmpty()) {
        SectionHeader("Milestones")
        r.milestones.forEach { Text("• $it", modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp)) }
    }
}

@Composable
private fun CompareYears() {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val years by produceState(emptyList<Int>()) { c.recaps.finalizeCompletedYears(); value = c.recaps.years() }
    if (years.size < 2) {
        Text("Comparisons need two years of listening. Your ${years.firstOrNull() ?: LocalDate.now().year} recap is kept permanently, so next year you can compare them side by side.",
            modifier = Modifier.padding(24.dp), color = colors.secondaryText)
        return
    }
    var a by rememberSaveable { mutableStateOf(years[1]) }
    var b by rememberSaveable { mutableStateOf(years[0]) }
    Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        years.take(6).forEach { y -> FilterChip(selected = y == a || y == b, onClick = { if (y != b) { a = b; b = y } }, label = { Text("$y") }) }
    }
    val cmp by produceState<YearComparison?>(null, a, b) { value = c.recaps.compare(minOf(a, b), maxOf(a, b)) }
    val x = cmp ?: return
    @Composable fun Line(label: String, l: String, r: String) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
            Text(label, color = colors.secondaryText, modifier = Modifier.weight(1.2f))
            Text(l, modifier = Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
            Text(r, modifier = Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
        }
    }
    Line("", "${x.a.start.year}", "${x.b.start.year}")
    Line("Minutes", minutes(x.a.listenedMs), minutes(x.b.listenedMs))
    Line("Songs", "${x.a.uniqueTracks}", "${x.b.uniqueTracks}")
    Line("Artists", "${x.a.uniqueArtists}", "${x.b.uniqueArtists}")
    Line("New artists", "${x.a.newArtists.size}", "${x.b.newArtists.size}")
    Line("Albums", "${x.a.uniqueAlbums}", "${x.b.uniqueAlbums}")
    Line("Top artist", x.a.topArtists.firstOrNull()?.label ?: "—", x.b.topArtists.firstOrNull()?.label ?: "—")
    Line("Top genre", x.a.topGenres.firstOrNull()?.label ?: "—", x.b.topGenres.firstOrNull()?.label ?: "—")
    Text(
        buildString {
            append(if (x.listenedMore) "You listened to more music in ${x.b.start.year}" else "You listened to less music in ${x.b.start.year}")
            append(" (${if (x.minutesChange >= 0) "+" else ""}${"%,d".format(x.minutesChange)} minutes). ")
            append(if (x.discoveredMore) "You discovered more artists. " else "You discovered fewer artists. ")
            append(if (x.favoriteArtistChanged) "Your favourite artist changed." else "Your favourite artist stayed the same.")
        },
        modifier = Modifier.padding(16.dp),
    )
    SectionHeader("Genre share")
    x.genreShares.take(6).forEach { (g, sa, sb) -> Line(g, "${(sa * 100).toInt()}%", "${(sb * 100).toInt()}%") }
    SectionHeader("Songs that defined each year")
    val (da, db) = x.definingSongs
    for (i in 0 until maxOf(da.size, db.size)) Line("${i + 1}", da.getOrNull(i)?.label ?: "", db.getOrNull(i)?.label ?: "")
}

// ---------------------------------------------------------------------- achievements

@Composable
fun AchievementsScreen(onBack: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val list by produceState(emptyList<AchievementState>()) { c.recaps.checkAchievements(); value = c.recaps.achievements(); c.db.achievements().markAllSeen() }
    var open by remember { mutableStateOf<AchievementState?>(null) }
    val unlocked = list.count { it.unlocked }
    androidx.compose.foundation.lazy.grid.LazyVerticalGrid(
        androidx.compose.foundation.lazy.grid.GridCells.Adaptive(104.dp), Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 12.dp, end = 12.dp, bottom = 140.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        item(span = { androidx.compose.foundation.lazy.grid.GridItemSpan(maxLineSpan) }) {
            Column {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                    Text("Achievements", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                }
                Text("$unlocked of ${list.size} unlocked · in colour when unlocked, grey while locked", color = colors.secondaryText, modifier = Modifier.padding(horizontal = 4.dp))
            }
        }
        for ((cat, group) in list.groupBy { it.def.category }) {
            item(span = { androidx.compose.foundation.lazy.grid.GridItemSpan(maxLineSpan) }) { SectionHeader(cat.title) }
            items(group.size) { i -> AchievementTile(group[i]) { open = group[i] } }
        }
    }
    open?.let { a -> AchievementDialog(a) { open = null } }
}

/** One grid cell: medal, name and progress or unlock date. */
@Composable
private fun AchievementTile(a: AchievementState, onClick: () -> Unit) {
    val colors = LocalSeemlessColors.current
    Column(
        Modifier.clip(RoundedCornerShape(14.dp)).background(colors.card).clickable(onClick = onClick).padding(8.dp)
            .semantics(mergeDescendants = true) { contentDescription = "${a.def.title}, ${if (a.unlocked) "unlocked" else "locked, ${(a.fraction * 100).toInt()} percent"}" },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Badge(a, 64.dp)
        Spacer(Modifier.height(6.dp))
        Text(a.def.title, style = MaterialTheme.typography.labelLarge, maxLines = 2, textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            color = if (a.unlocked) MaterialTheme.colorScheme.onBackground else colors.secondaryText)
        if (a.unlocked) Text(a.unlockedAt!!.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.SHORT)), style = MaterialTheme.typography.labelSmall, color = colors.accentText)
        else LinearProgressIndicator(progress = { a.fraction }, modifier = Modifier.fillMaxWidth().padding(top = 4.dp), drawStopIndicator = {})
    }
}

/** Details of one achievement; unlocked ones can be shared or saved as an image (only when the user chooses). */
@Composable
private fun AchievementDialog(a: AchievementState, onDismiss: () -> Unit) {
    val ctx = androidx.compose.ui.platform.LocalContext.current
    var saved by remember { mutableStateOf<String?>(null) }
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Badge(a, 96.dp) },
        title = { Text(a.def.title, textAlign = androidx.compose.ui.text.style.TextAlign.Center) },
        text = {
            Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
                Text(a.def.description, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                Text(a.def.category.title, style = MaterialTheme.typography.labelMedium)
                if (a.unlocked) Text("Unlocked ${a.unlockedAt!!.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG))}", style = MaterialTheme.typography.labelMedium)
                else Text("${"%,d".format(a.progress.coerceAtMost(a.def.target))} of ${"%,d".format(a.def.target)}", style = MaterialTheme.typography.labelMedium)
                saved?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            }
        },
        confirmButton = {
            if (a.unlocked) androidx.compose.material3.TextButton(onClick = { com.seemless.app.recap.AchievementArt.share(ctx, a) }) { Text("Share image") }
        },
        dismissButton = {
            Row {
                if (a.unlocked) androidx.compose.material3.TextButton(onClick = {
                    saved = if (com.seemless.app.recap.AchievementArt.save(ctx, a) != null) "Saved to Pictures/Seemless" else "Couldn't save here; use Share image instead"
                }) { Text("Save image") }
                androidx.compose.material3.TextButton(onClick = onDismiss) { Text("Close") }
            }
        },
    )
}

/** Seemless's medal for the achievement (see AchievementArt); grey until unlocked. */
@Composable
private fun Badge(a: AchievementState, size: androidx.compose.ui.unit.Dp) {
    Canvas(Modifier.size(size)) {
        drawIntoCanvas { c -> com.seemless.app.recap.AchievementArt.drawMedal(c.nativeCanvas, a, this.size.minDimension) }
    }
}
