package com.seemless.desktop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.EmojiEvents
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Insights
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PlaylistPlay
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.seemless.core.playback.EndBehavior
import com.seemless.desktop.AppServices
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.service.RepeatMode
import com.seemless.desktop.service.SongMode
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.util.Collections

val LocalServices = staticCompositionLocalOf<AppServices> { error("no services") }

/** The Seemless accent and surfaces, as on Android. */
object SeemlessColors {
    val accent = Color(0xFFFA2D48)
    fun scheme(dark: Boolean): ColorScheme = if (dark) darkColorScheme(
        primary = accent, onPrimary = Color.White, background = Color(0xFF000000), surface = Color(0xFF111113),
        surfaceVariant = Color(0xFF1C1C1E), onSurfaceVariant = Color(0xFF9A9AA0), secondaryContainer = Color(0xFF2C2C2E),
    ) else lightColorScheme(
        primary = accent, onPrimary = Color.White, background = Color.White, surface = Color(0xFFF7F7F9),
        surfaceVariant = Color(0xFFF2F2F7), onSurfaceVariant = Color(0xFF6E6E73), secondaryContainer = Color(0xFFE9E9EE),
    )
}

enum class Section(val title: String, val icon: ImageVector) {
    HOME("Listen Now", Icons.Filled.Home), SONGS("Songs", Icons.Filled.MusicNote), ALBUMS("Albums", Icons.Filled.Album),
    ARTISTS("Artists", Icons.Filled.Person), PLAYLISTS("Playlists", Icons.Filled.PlaylistPlay), NOW_PLAYING("Now Playing", Icons.Filled.AllInclusive),
    QUEUE("Queue", Icons.AutoMirrored.Filled.QueueMusic), RECAP("Listening Recap", Icons.Filled.Insights), ACHIEVEMENTS("Achievements", Icons.Filled.EmojiEvents),
    SETTINGS("Settings", Icons.Filled.Settings),
}

/** Artwork cache (embedded or folder images), bounded so large libraries do not exhaust memory. */
object ArtCache {
    private val map = Collections.synchronizedMap(object : LinkedHashMap<Long, ImageBitmap?>(64, 0.75f, true) {
        override fun removeEldestEntry(e: MutableMap.MutableEntry<Long, ImageBitmap?>) = size > 300
    })
    fun get(s: AppServices, t: DTrack): ImageBitmap? = map.getOrPut(t.id) {
        runCatching { s.library.artwork(t)?.let { org.jetbrains.skia.Image.makeFromEncoded(it.data).toComposeImageBitmap() } }.getOrNull()
    }
}

@Composable
fun Artwork(t: DTrack?, size: Dp, corner: Dp = 6.dp) {
    val s = LocalServices.current
    var img by remember(t?.id) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(t?.id) { img = t?.let { withContext(Dispatchers.IO) { ArtCache.get(s, it) } } }
    Box(Modifier.size(size).clip(RoundedCornerShape(corner)).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
        val i = img
        if (i != null) Image(i, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Icon(Icons.Filled.MusicNote, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

fun fmt(ms: Long): String { val s = ms / 1000; return "%d:%02d".format(s / 60, s % 60) }

/** m:ss.mmm, for loop points. */
fun fmtPrecise(ms: Long): String = "%d:%02d.%03d".format(ms / 60_000, (ms / 1000) % 60, ms % 1000)

@Composable
fun SeemlessApp(services: AppServices, dark: Boolean, section: Section, onSection: (Section) -> Unit) {
    MaterialTheme(colorScheme = SeemlessColors.scheme(dark)) {
        androidx.compose.runtime.CompositionLocalProvider(LocalServices provides services) {
            Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                Column {
                    Row(Modifier.weight(1f)) {
                        Sidebar(section, onSection)
                        Box(Modifier.weight(1f).fillMaxHeight()) { Screen(section, onSection) }
                    }
                    PlayerBar(onOpen = { onSection(Section.NOW_PLAYING) })
                }
            }
        }
    }
}

@Composable
private fun Sidebar(section: Section, onSection: (Section) -> Unit) {
    Column(Modifier.width(220.dp).fillMaxHeight().background(MaterialTheme.colorScheme.surface).padding(vertical = 12.dp)) {
        Text("Seemless", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
        for ((i, s) in Section.entries.withIndex()) {
            if (i == 1) Label("Library")
            if (s == Section.NOW_PLAYING) Label("Playing")
            if (s == Section.RECAP) Label("You")
            val sel = s == section
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 1.dp).clip(RoundedCornerShape(8.dp))
                    .background(if (sel) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent).clickable { onSection(s) }.padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(s.icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(10.dp))
                Text(s.title, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}

@Composable
private fun Label(t: String) = Text(t.uppercase(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 20.dp, top = 14.dp, bottom = 4.dp))

@Composable
fun PlayerBar(onOpen: () -> Unit) {
    val s = LocalServices.current
    val st by s.player.state.collectAsState()
    var pos by remember { mutableLongStateOf(0L) }
    var dragging by remember { mutableStateOf<Float?>(null) }
    LaunchedEffect(Unit) { while (true) { pos = s.player.positionMs(); delay(250) } }
    val t = st.current
    Row(Modifier.fillMaxWidth().height(84.dp).background(MaterialTheme.colorScheme.surface).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.width(300.dp).clickable(enabled = t != null) { onOpen() }, verticalAlignment = Alignment.CenterVertically) {
            Artwork(t, 56.dp)
            Spacer(Modifier.width(12.dp))
            Column {
                Text(t?.title ?: "Not playing", maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
                Text(t?.displayArtist ?: "", maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (t != null) Text(when (st.behavior) {
                    EndBehavior.SEAMLESS_LOOP -> "∞ Smart Loop" + if (st.loopsHeard > 0) " · ${st.loopsHeard} passes" else ""
                    else -> when {
                        st.finishing -> "Plays once to its end, then ${SongMode.of(st.seamless, st.repeat).label} again"
                        t.unloopable -> "Unloopable: plays to its end"
                        else -> ""
                    }
                }, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
            }
        }
        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { s.player.setShuffle(!st.shuffle) }) { Icon(Icons.Filled.Shuffle, "Shuffle", tint = if (st.shuffle) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant) }
                IconButton(onClick = { s.player.previous() }) { Icon(Icons.Filled.SkipPrevious, "Previous") }
                IconButton(onClick = { s.player.toggle() }) { Icon(if (st.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (st.playing) "Pause" else "Play", Modifier.size(36.dp)) }
                IconButton(onClick = { s.player.userNext() }) { Icon(Icons.Filled.SkipNext, "Next") }
                IconButton(onClick = { s.player.setRepeat(when (st.repeat) { RepeatMode.OFF -> RepeatMode.ALL; RepeatMode.ALL -> RepeatMode.ONE; RepeatMode.ONE -> RepeatMode.OFF }) }) {
                    Icon(if (st.repeat == RepeatMode.ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat, "Repeat", tint = if (st.repeat != RepeatMode.OFF) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                }
                IconButton(onClick = { s.player.setSeamless(!st.seamless) }) { Icon(Icons.Filled.AllInclusive, "Smart Loop", tint = if (st.seamless) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant) }
                // loop settings, right beside the Smart Loop button
                IconButton(onClick = onOpen, enabled = t != null) { Icon(Icons.Filled.Settings, "Loop settings", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            val dur = s.player.durationMs().coerceAtLeast(1)
            val loopRegion = st.resolved?.takeIf { st.behavior == EndBehavior.SEAMLESS_LOOP }
            if (loopRegion != null) InfinityProgress(pos, loopRegion.startMs, loopRegion.endMs, st.loopsHeard, 480.dp) { s.player.seek(it) }
            else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(fmt(pos), style = MaterialTheme.typography.labelSmall)
                Slider(value = dragging ?: (pos.toFloat() / dur).coerceIn(0f, 1f), onValueChange = { dragging = it },
                    onValueChangeFinished = { dragging?.let { s.player.seek((it * dur).toLong()) }; dragging = null }, modifier = Modifier.width(420.dp))
                Text(fmt(dur), style = MaterialTheme.typography.labelSmall)
            }
        }
        // AutoMix: what happens at the end of this song, with preview and a per-transition opt-out
        val upcoming by s.player.upcomingMix.collectAsState()
        Column(Modifier.width(300.dp), horizontalAlignment = Alignment.End) {
            upcoming?.takeIf { it.next.id != t?.id && st.behavior != EndBehavior.SEAMLESS_LOOP && !st.finishing }?.let { u ->
                val p = u.plan
                val text = when {
                    u.skipped -> "Next: ${u.next.title} (no mix)"
                    p.style == com.seemless.loopengine.MixStyle.NONE -> "Next: ${u.next.title} · ${p.bypass?.label ?: "gapless"}"
                    p.style == com.seemless.loopengine.MixStyle.CROSSFADE -> "AutoMix: crossfade into ${u.next.title} at ${fmt((p.outStartSec * 1000).toLong())}"
                    else -> "AutoMix: beat-matched into ${u.next.title} at ${fmt((p.outStartSec * 1000).toLong())} · fit ${(p.compatibility * 100).toInt()} %"
                }
                Text(text, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (!u.skipped && p.style != com.seemless.loopengine.MixStyle.NONE) Row {
                    TextButton(onClick = { s.player.previewUpcomingMix() }) { Text("Preview mix") }
                    TextButton(onClick = { s.player.skipUpcomingMix() }) { Text("Don't mix") }
                }
            }
        }
    }
}

@Composable
private fun Screen(section: Section, onSection: (Section) -> Unit) = when (section) {
    Section.HOME -> HomeScreen(onSection)
    Section.SONGS -> SongsScreen()
    Section.ALBUMS -> AlbumsScreen()
    Section.ARTISTS -> ArtistsScreen()
    Section.PLAYLISTS -> PlaylistsScreen()
    Section.NOW_PLAYING -> NowPlayingScreen()
    Section.QUEUE -> QueueScreen()
    Section.RECAP -> RecapScreen()
    Section.ACHIEVEMENTS -> AchievementsScreen()
    Section.SETTINGS -> SettingsScreen()
}

@Suppress("unused") private val keep = listOf(Icons.Filled.LibraryMusic)
