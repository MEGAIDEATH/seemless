package com.seemless.app.ui.home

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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.components.Artwork
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.SectionHeader
import com.seemless.app.ui.theme.Contrast
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.stats.DayPart
import com.seemless.core.stats.PatternResult

/** "Listen Now": loop-scan entry point, learned time-of-day sections and recent music. */
@Composable
fun HomeScreen(onOpenScan: () -> Unit, onSettings: () -> Unit, empty: @Composable () -> Unit) {
    val c = LocalContainer.current
    val count by remember { c.db.tracks().observeCount() }.collectAsState(initial = -1)
    val recentAdded by remember { c.db.tracks().observeRecentlyAdded(20) }.collectAsState(initial = emptyList())
    val recentPlayed by remember { c.db.tracks().observeRecentlyPlayed(20) }.collectAsState(initial = emptyList())
    val historyCount by remember { c.db.listens().observeCount() }.collectAsState(initial = 0)
    val patterns by produceState<Pair<PatternResult, Map<Long, TrackEntity>>?>(null, historyCount / 5) {
        val p = c.listening.patterns()
        val ids = (p as? PatternResult.Ready)?.sections?.flatMap { it.trackIds }?.distinct().orEmpty()
        value = p to ids.chunked(500).flatMap { c.db.tracks().byIds(it) }.associateBy { it.id }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item { LargeTitle("Listen Now") { IconButton(onClick = onSettings) { Icon(Icons.Filled.Settings, "Settings") } } }
        if (count == 0) { item { empty() }; return@LazyColumn }
        item { ScanCard(onOpenScan) }
        val p = patterns
        when (val r = p?.first) {
            is PatternResult.Ready -> {
                val now = DayPart.of(java.time.LocalTime.now().hour)
                val ordered = r.sections.sortedBy { if (it.key == "part:${now.name}") 0 else if (it.key.startsWith("part:")) 1 else 2 }
                ordered.forEach { sec ->
                    val tracks = sec.trackIds.mapNotNull { p.second[it] }.filter { it.available }
                    if (tracks.isNotEmpty()) item(key = sec.key) { TrackShelf(sec.title, sec.subtitle, tracks) }
                }
                if (r.sections.isEmpty()) item { LearningCard("Seemless hasn't spotted a regular listening pattern yet. Sections like “Your Morning Music” appear once a habit repeats on several days.", null) }
            }
            is PatternResult.InsufficientData -> item {
                LearningCard("Seemless learns when you listen to what — on this device only. Time-based picks appear after a few days of listening.", r.progress)
            }
            null -> Unit
        }
        if (recentPlayed.isNotEmpty()) item { TrackShelf("Recently Played", null, recentPlayed) }
        if (recentAdded.isNotEmpty()) item { TrackShelf("Recently Added", null, recentAdded) }
        item { ShuffleAll() }
    }
}

@Composable
private fun ShuffleAll() {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val all by remember { c.db.tracks().observeAll() }.collectAsState(initial = emptyList())
    if (all.isEmpty()) return
    Row(
        Modifier.fillMaxWidth().padding(16.dp).clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .clickable { c.playback.play(all, -1, shuffle = true) }.padding(16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Filled.Shuffle, null, tint = colors.accentText)
        Spacer(Modifier.width(12.dp))
        Text("Shuffle all ${all.size} songs", style = MaterialTheme.typography.titleMedium, color = colors.accentText)
    }
}

@Composable
private fun ScanCard(onOpenScan: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val counts by remember { c.db.loops().observeLibraryStatusCounts() }.collectAsState(initial = emptyList())
    val map = counts.associate { it.status to it.count }
    val total = map.values.sum()
    val done = (map[AnalysisStatus.COMPLETED.name] ?: 0) + (map[AnalysisStatus.NO_LOOP.name] ?: 0)
    val onAccent = Contrast.onColor(colors.accent)
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).clip(RoundedCornerShape(16.dp))
            .background(Brush.linearGradient(listOf(colors.accent, Contrast.lerp(colors.accent, androidx.compose.ui.graphics.Color.Black, 0.35f))))
            .clickable(onClick = onOpenScan).padding(18.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.AllInclusive, null, tint = onAccent, modifier = Modifier.size(28.dp))
            Spacer(Modifier.width(10.dp))
            Text("Scan Library for Transitions", style = MaterialTheme.typography.titleLarge, color = onAccent)
        }
        Spacer(Modifier.height(6.dp))
        Text(
            if (total > 0 && done == total) "Your whole library is analysed. New music is picked up by the next scan."
            else "$done of $total songs analysed. Find seamless transitions for the rest in advance.",
            style = MaterialTheme.typography.bodyMedium, color = onAccent.copy(alpha = 0.9f),
        )
        if (total > 0) {
            Spacer(Modifier.height(10.dp))
            LinearProgressIndicator(progress = { done.toFloat() / total }, modifier = Modifier.fillMaxWidth(), color = onAccent, trackColor = onAccent.copy(alpha = 0.25f), drawStopIndicator = {})
        }
    }
}

@Composable
private fun LearningCard(text: String, progress: Float?) {
    val colors = LocalSeemlessColors.current
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).clip(RoundedCornerShape(14.dp)).background(MaterialTheme.colorScheme.surfaceContainer).padding(16.dp)) {
        Text("Made for your day", style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(4.dp))
        Text(text, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        if (progress != null) {
            Spacer(Modifier.height(8.dp))
            LinearProgressIndicator(progress = { progress.coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
        }
    }
}

@Composable
fun TrackShelf(title: String, subtitle: String?, tracks: List<TrackEntity>) {
    val actions = LocalTrackActions.current
    val colors = LocalSeemlessColors.current
    Column(Modifier.padding(top = 12.dp)) {
        SectionHeader(title, subtitle = subtitle)
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            itemsIndexed(tracks, key = { _, t -> t.id }) { i, t ->
                Column(Modifier.width(150.dp).clickable { actions.play(tracks, i) }) {
                    Artwork(t, Modifier.size(150.dp), 150.dp, 8.dp)
                    Spacer(Modifier.height(6.dp))
                    Text(t.title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(t.displayArtist, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}
