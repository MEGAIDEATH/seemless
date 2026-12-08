package com.seemless.app.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.Player
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.lyrics.LyricsResult
import com.seemless.app.ui.components.ArtworkById
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun MiniPlayer(vm: PlayerViewModel, onExpand: () -> Unit, modifier: Modifier = Modifier) {
    val s by vm.state.collectAsStateWithLifecycle()
    val loop by vm.loop.collectAsStateWithLifecycle()
    if (!s.hasMedia) return
    val colors = LocalSeemlessColors.current
    var position by remember { mutableLongStateOf(vm.position()) }
    LaunchedEffect(s.isPlaying, s.trackId) {
        position = vm.position()
        while (s.isPlaying) { delay(1000); position = vm.position() }
    }
    Column(
        modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp)
            .shadow(8.dp, RoundedCornerShape(14.dp))
            .clip(RoundedCornerShape(14.dp))
            .background(if (colors.isDark) Color(0xFF2C2C2E) else Color(0xFFF9F9F9))
            .clickable(onClick = onExpand)
            .semantics { contentDescription = "Now playing ${s.title}. Open player." },
    ) {
        Row(Modifier.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
            s.trackId?.let { ArtworkById(it, Modifier.size(44.dp), 44.dp, 6.dp) }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(s.title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (loop.enabled && loop.transition != null) {
                        Text("∞ ", color = colors.accentText, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.Bold)
                    }
                    Text(s.artist, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            IconButton(onClick = vm::playPause) {
                Icon(if (s.playWhenReady) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (s.playWhenReady) "Pause" else "Play", modifier = Modifier.size(32.dp))
            }
            IconButton(onClick = vm::next) { Icon(Icons.Filled.FastForward, "Next", modifier = Modifier.size(28.dp)) }
        }
        if (s.durationMs > 0) {
            LinearProgressIndicator(
                progress = { (position.toFloat() / s.durationMs).coerceIn(0f, 1f) },
                modifier = Modifier.fillMaxWidth().height(2.dp),
                color = colors.accent, trackColor = Color.Transparent, drawStopIndicator = {},
            )
        }
    }
}

@Composable
fun QueueSheet(vm: PlayerViewModel) {
    val s by vm.state.collectAsStateWithLifecycle()
    val colors = LocalSeemlessColors.current
    Column(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Playing Next", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            FilterChip(selected = s.shuffle, onClick = vm::toggleShuffle, label = { Text("Shuffle") }, leadingIcon = { Icon(Icons.Filled.Shuffle, null, Modifier.size(18.dp)) })
            Spacer(Modifier.width(8.dp))
            FilterChip(
                selected = s.repeatMode != Player.REPEAT_MODE_OFF, onClick = vm::cycleRepeat,
                label = { Text(when (s.repeatMode) { Player.REPEAT_MODE_ALL -> "Repeat"; Player.REPEAT_MODE_ONE -> "Repeat 1"; else -> "Repeat" }) },
                leadingIcon = { Icon(if (s.repeatMode == Player.REPEAT_MODE_ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat, null, Modifier.size(18.dp)) },
            )
        }
        val upcoming = s.queue.drop(s.index + 1)
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("${upcoming.size} upcoming", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.weight(1f).padding(start = 8.dp))
            TextButton(onClick = vm::clearUpcoming, enabled = upcoming.isNotEmpty()) { Text("Clear upcoming") }
            TextButton(onClick = vm::clearQueue, enabled = s.queue.isNotEmpty()) { Text("Clear all") }
        }
        val state = rememberLazyListState(initialFirstVisibleItemIndex = s.index.coerceAtLeast(0))
        LazyColumn(state = state, modifier = Modifier.fillMaxWidth().height(480.dp)) {
            itemsIndexed(s.queue, key = { _, r -> r.uid }) { i, r ->
                val current = i == s.index
                Row(
                    Modifier.fillMaxWidth().clickable { vm.playQueueIndex(i) }
                        .background(if (current) colors.accent.copy(alpha = 0.12f) else Color.Transparent)
                        .padding(start = 20.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ArtworkById(r.trackId, Modifier.size(40.dp), 40.dp, 5.dp)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(r.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (i < s.index) colors.secondaryText else MaterialTheme.colorScheme.onSurface)
                        Text(if (current) "Now playing" else r.artist, style = MaterialTheme.typography.bodySmall, color = if (current) colors.accentText else colors.secondaryText, maxLines = 1)
                    }
                    if (i > s.index) {
                        IconButton(onClick = { vm.moveInQueue(i, i - 1) }, enabled = i - 1 > s.index) { Icon(Icons.Filled.KeyboardArrowUp, "Move up") }
                        IconButton(onClick = { vm.moveInQueue(i, i + 1) }, enabled = i + 1 < s.queue.size) { Icon(Icons.Filled.KeyboardArrowDown, "Move down") }
                        IconButton(onClick = { vm.removeFromQueue(i) }) { Icon(Icons.Filled.Close, "Remove from queue") }
                    }
                }
            }
        }
    }
}

/** Lyrics in place of the artwork: synced lines highlight and auto-scroll; tap a line to seek. */
@Composable
fun LyricsPanel(track: TrackEntity, positionMs: Long, fg: Color, fg2: Color, onSeek: (Long) -> Unit) {
    val c = LocalContainer.current
    val scope = rememberCoroutineScope()
    var reload by remember { mutableStateOf(0) }
    val result by produceState<LyricsResult?>(null, track.id, track.preferredLyricsSource, reload) { value = c.lyrics.load(track) }
    val r = result
    if (r == null) { Text("Loading lyrics…", color = fg2); return }
    val doc = r.document
    if (doc == null) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(24.dp)) {
            Text("No lyrics", style = MaterialTheme.typography.titleLarge, color = fg)
            Spacer(Modifier.height(8.dp))
            Text(
                if (r.folderAccessHint) "Seemless looks for lyrics inside the file and for .lrc or .txt files next to it. To read those files, add the music folder in Settings › Library › Music folders."
                else "This track has no embedded lyrics and no matching .lrc or .txt file.",
                color = fg2, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyMedium,
            )
        }
        return
    }
    val active = doc.indexAt(positionMs)
    val listState = rememberLazyListState()
    var lastManual by remember { mutableLongStateOf(0L) }
    LaunchedEffect(active) {
        if (doc.synced && active >= 0 && System.currentTimeMillis() - lastManual > 4000) {
            listState.animateScrollToItem((active - 2).coerceAtLeast(0))
        }
    }
    LaunchedEffect(listState.isScrollInProgress) { if (listState.isScrollInProgress) lastManual = System.currentTimeMillis() }
    var menu by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        if (r.available.size > 1) {
            Box(Modifier.fillMaxWidth()) {
                TextButton(onClick = { menu = true }) { Text("Source: ${doc.source.label}", color = fg2) }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    r.available.keys.forEach { src ->
                        DropdownMenuItem(text = { Text(src.label) }, onClick = {
                            menu = false
                            scope.launch { c.lyrics.setPreferred(track.id, src); reload++ }
                        })
                    }
                }
            }
        }
        CompositionLocalProvider(LocalLayoutDirection provides if (doc.isRtl) LayoutDirection.Rtl else LayoutDirection.Ltr) {
            LazyColumn(state = listState, modifier = Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                itemsIndexed(doc.lines) { i, line ->
                    val isActive = doc.synced && i == active
                    Text(
                        line.text.ifEmpty { " " },
                        style = if (doc.synced) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.titleMedium,
                        fontWeight = if (doc.synced) FontWeight.Bold else FontWeight.Medium,
                        color = when {
                            !doc.synced -> fg
                            isActive -> fg
                            else -> fg2.copy(alpha = 0.45f)
                        },
                        textAlign = TextAlign.Start,
                        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp))
                            .clickable(enabled = doc.synced && line.timeMs != null) { line.timeMs?.let(onSeek) }
                            .padding(vertical = 2.dp, horizontal = 4.dp),
                    )
                }
            }
        }
    }
}
