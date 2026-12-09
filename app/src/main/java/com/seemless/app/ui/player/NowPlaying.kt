package com.seemless.app.ui.player

import androidx.compose.runtime.collectAsState
import kotlinx.coroutines.launch
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Favorite
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.FastRewind
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Lyrics
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.Player
import androidx.palette.graphics.Palette
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.components.Artwork
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.loop.LoopSheet
import com.seemless.app.ui.theme.Contrast
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/** Background colours derived from the album art, darkened until white text is clearly readable. */
@Composable
fun rememberArtworkPalette(track: TrackEntity?, enabled: Boolean): Pair<Color, Color>? {
    val c = LocalContainer.current
    val pair by produceState<Pair<Color, Color>?>(null, track?.id, enabled) {
        if (!enabled || track == null) { value = null; return@produceState }
        value = withContext(Dispatchers.IO) {
            val file = c.artwork.fileFor(track) ?: return@withContext null
            val bmp = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = 8 }) ?: return@withContext null
            val p = Palette.from(bmp).maximumColorCount(12).generate()
            bmp.recycle()
            val sw = p.darkVibrantSwatch ?: p.dominantSwatch ?: p.darkMutedSwatch ?: return@withContext null
            val base = Color(sw.rgb)
            var top = base
            while (Contrast.ratio(Color.White, top) < 4.5) top = Contrast.lerp(top, Color.Black, 0.12f)
            top to Contrast.lerp(top, Color.Black, 0.55f)
        }
    }
    return pair
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NowPlayingScreen(vm: PlayerViewModel, onCollapse: () -> Unit, onEditLoop: () -> Unit, onOpenScan: () -> Unit) {
    val c = LocalContainer.current
    val s by vm.state.collectAsStateWithLifecycle()
    val loop by vm.loop.collectAsStateWithLifecycle()
    val track by vm.currentTrack.collectAsStateWithLifecycle()
    val settings by c.settings.settings.collectAsStateWithLifecycle(initialValue = null)
    val colors = LocalSeemlessColors.current
    val palette = rememberArtworkPalette(track, settings?.artworkColors == true)
    var showLyrics by remember { mutableStateOf(false) }
    var showQueue by remember { mutableStateOf(false) }
    var showLoop by remember { mutableStateOf(false) }
    val actions = LocalTrackActions.current

    BackHandler { if (showLyrics) showLyrics = false else onCollapse() }

    val onDark = palette != null || colors.isDark
    val fg = if (onDark) Color.White else Color.Black
    val fg2 = fg.copy(alpha = 0.62f)
    val bg = palette?.let { Brush.verticalGradient(listOf(it.first, it.second)) }
        ?: Brush.verticalGradient(listOf(MaterialTheme.colorScheme.background, MaterialTheme.colorScheme.background))

    // position sampling only while this screen is shown and audio plays
    var position by remember { mutableLongStateOf(vm.position()) }
    LaunchedEffect(s.isPlaying, s.trackId) {
        position = vm.position()
        while (s.isPlaying) { delay(250); position = vm.position() }
    }

    var dragY by remember { mutableFloatStateOf(0f) }
    Box(
        Modifier.fillMaxSize().background(bg)
            .pointerInput(Unit) {
                detectVerticalDragGestures(onDragEnd = { if (dragY > 220f) onCollapse(); dragY = 0f }) { _, d -> dragY = (dragY + d).coerceAtLeast(0f) }
            },
    ) {
        Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().padding(horizontal = 24.dp)) {
            Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onCollapse) { Icon(Icons.Filled.KeyboardArrowDown, "Close Now Playing", tint = fg) }
                Spacer(Modifier.weight(1f))
                Box(Modifier.size(width = 36.dp, height = 5.dp).clip(CircleShape).background(fg.copy(alpha = 0.3f)))
                Spacer(Modifier.weight(1f))
                IconButton(onClick = { track?.let(actions.showInfo) }) { Icon(Icons.Filled.MoreHoriz, "Track info", tint = fg) }
            }
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                if (showLyrics && track != null) {
                    LyricsPanel(track!!, position, fg, fg2, onSeek = { vm.seekTo(it); position = it })
                } else {
                    val scale by animateFloatAsState(if (s.isPlaying) 1f else 0.86f, spring(dampingRatio = 0.7f, stiffness = 300f), label = "art")
                    val side = minOf(maxWidth, maxHeight)
                    Artwork(
                        track, Modifier.size(side).aspectRatio(1f).scale(scale).shadow(if (s.isPlaying) 24.dp else 10.dp, RoundedCornerShape(12.dp)),
                        size = side, corner = 12.dp, allowOnline = true,
                    )
                }
            }
            Spacer(Modifier.height(20.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(s.title, style = MaterialTheme.typography.titleLarge, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(listOfNotNull(s.artist.ifBlank { null }, s.album).joinToString(" — "), style = MaterialTheme.typography.bodyLarge, color = fg2, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                val live by remember(track?.id) { track?.let { c.db.tracks().observeById(it.id) } ?: kotlinx.coroutines.flow.flowOf(null) }.collectAsState(initial = track)
                live?.let { t ->
                    val heartScope = rememberCoroutineScope()
                    IconButton(onClick = { heartScope.launch { c.db.tracks().setFavorite(t.id, !t.favorite) } }) {
                        Icon(if (t.favorite) Icons.Filled.Favorite else Icons.Filled.FavoriteBorder, if (t.favorite) "Remove from favourites" else "Add to favourites", tint = fg)
                    }
                }
            }
            if (settings?.showQualityBadge == true) track?.let { t ->
                Text(qualityLabel(t), style = MaterialTheme.typography.labelSmall, color = fg2, modifier = Modifier.padding(top = 4.dp).clickable { actions.showInfo(t) })
            }
            if (settings?.visualizer == true) Visualizer(s.isPlaying, fg, settings?.visualizerStyle ?: com.seemless.app.data.prefs.VisualizerStyle.BARS)
            Spacer(Modifier.height(12.dp))
            val activeLoop = loop.loop?.takeIf { loop.behavior == com.seemless.core.playback.EndBehavior.SEAMLESS_LOOP && loop.previewing == null }
            if (activeLoop != null) InfinityProgress(s.isPlaying, vm::position, activeLoop.startMs, activeLoop.endMs, loop.transitions, fg, fg2) { vm.seekTo(it); position = it }
            else ProgressBar(position, s.durationMs, loop.loop?.takeIf { loop.enabled }?.let { it.startMs to it.endMs }, fg, fg2) { vm.seekTo(it); position = it }
            Spacer(Modifier.height(8.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = vm::previous, modifier = Modifier.size(64.dp)) { Icon(Icons.Filled.FastRewind, "Previous", tint = fg, modifier = Modifier.size(40.dp)) }
                IconButton(onClick = vm::playPause, modifier = Modifier.size(80.dp)) {
                    Icon(if (s.playWhenReady) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (s.playWhenReady) "Pause" else "Play", tint = fg, modifier = Modifier.size(64.dp))
                }
                IconButton(onClick = vm::next, modifier = Modifier.size(64.dp)) { Icon(Icons.Filled.FastForward, "Next", tint = fg, modifier = Modifier.size(40.dp)) }
            }
            Spacer(Modifier.height(8.dp))
            if (loop.finishing) Text(
                "Looping paused: this song plays to its end, then the next one starts and looping resumes",
                style = MaterialTheme.typography.labelMedium, color = fg2, textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp),
            )
            val upcoming by vm.upcomingMix.collectAsState()
            upcoming?.takeIf { activeLoop == null && !loop.finishing }?.let { u -> UpcomingMixRow(u, fg, fg2, vm::previewMix, vm::skipMix) }
            Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                ToggleIcon(Icons.Filled.Shuffle, if (s.shuffle) "Shuffle on" else "Shuffle off", s.shuffle, fg, fg2, vm::toggleShuffle)
                ToggleIcon(if (s.repeatMode == Player.REPEAT_MODE_ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat,
                    when (s.repeatMode) { Player.REPEAT_MODE_ALL -> "Repeat all"; Player.REPEAT_MODE_ONE -> "Repeat one"; else -> "Repeat off" },
                    s.repeatMode != Player.REPEAT_MODE_OFF, fg, fg2, vm::cycleRepeat)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    LoopChip(loop, fg, fg2, onToggle = { vm.setSeamless(!loop.enabled) })
                    // loop settings sit right beside the loop button: candidates, saved loop, editor, preview, reanalysis
                    IconButton(onClick = { showLoop = true }, modifier = Modifier.size(40.dp)) {
                        Icon(Icons.Filled.Settings, "Loop settings", tint = fg, modifier = Modifier.size(22.dp))
                    }
                }
                ToggleIcon(Icons.Filled.Lyrics, if (showLyrics) "Hide lyrics" else "Show lyrics", showLyrics, fg, fg2) { showLyrics = !showLyrics }
                ToggleIcon(Icons.AutoMirrored.Filled.QueueMusic, "Queue", false, fg, fg2) { showQueue = true }
            }
        }
    }

    if (showQueue) {
        ModalBottomSheet(onDismissRequest = { showQueue = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            QueueSheet(vm)
        }
    }
    if (showLoop) {
        ModalBottomSheet(onDismissRequest = { vm.stopPreview(); showLoop = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            LoopSheet(vm, track, onEdit = { showLoop = false; vm.stopPreview(); onEditLoop() }, onOpenScan = { showLoop = false; onOpenScan() })
        }
    }
}

fun qualityLabel(t: TrackEntity): String = buildList {
    t.codec?.let { add(it) }
    t.bitDepth?.let { add("$it-bit") }
    t.sampleRate?.let { add(if (it % 1000 == 0) "${it / 1000} kHz" else "%.1f kHz".format(it / 1000.0)) }
    if (t.bitDepth == null) t.bitrate?.let { if (it > 0) add("${it / 1000} kbps") }
}.joinToString(" · ")

@Composable
private fun ToggleIcon(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, active: Boolean, fg: Color, fg2: Color, onClick: () -> Unit) {
    Box(
        Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(if (active) fg.copy(alpha = 0.16f) else Color.Transparent)
            .clickable(onClick = onClick).semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) { Icon(icon, null, tint = if (active) fg else fg2, modifier = Modifier.size(24.dp)) }
}

/** What AutoMix will do at the end of this song, with preview and a per-transition opt-out. */
@Composable
private fun UpcomingMixRow(u: com.seemless.app.playback.PlaybackCore.UpcomingMix, fg: Color, fg2: Color, onPreview: () -> Unit, onSkip: () -> Unit) {
    val p = u.plan
    val text = when {
        u.skipped -> "Next: “${u.nextTitle}” starts without a mix"
        p.style == com.seemless.loopengine.MixStyle.NONE -> "Next: “${u.nextTitle}” follows gaplessly · ${p.bypass?.label ?: "no transition"}"
        p.style == com.seemless.loopengine.MixStyle.CROSSFADE -> "AutoMix: crossfade into “${u.nextTitle}” at ${formatDuration((p.outStartSec * 1000).toLong())}" + (p.bypass?.let { " · ${it.label}" } ?: "")
        else -> "AutoMix: beat-matched into “${u.nextTitle}” at ${formatDuration((p.outStartSec * 1000).toLong())} · fit ${(p.compatibility * 100).toInt()} %"
    }
    Column(Modifier.fillMaxWidth().padding(bottom = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(text, style = MaterialTheme.typography.labelMedium, color = fg2, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (!u.skipped && p.style != com.seemless.loopengine.MixStyle.NONE) Row {
            androidx.compose.material3.TextButton(onClick = onPreview) { Text("Preview mix", color = fg) }
            androidx.compose.material3.TextButton(onClick = onSkip) { Text("Don't mix", color = fg) }
        }
    }
}

/** Audio-reactive drawing of what is playing (the engine analyses its own output only while this is shown). */
@Composable
private fun Visualizer(playing: Boolean, color: Color, style: com.seemless.app.data.prefs.VisualizerStyle) {
    val engine = LocalContainer.current.playback.engine
    val accent = LocalSeemlessColors.current.accent
    DisposableEffect(engine) { engine.visualize = true; onDispose { engine.visualize = false } }
    var levels by remember { mutableStateOf(FloatArray(0)) }
    var wave by remember { mutableStateOf(FloatArray(0)) }
    var phase by remember { mutableStateOf(0f) }
    LaunchedEffect(playing, style) {
        if (!playing) { levels = FloatArray(levels.size); wave = FloatArray(wave.size); return@LaunchedEffect }
        // about 30 updates a second: smooth enough, and it leaves the UI idle in between
        while (true) {
            kotlinx.coroutines.delay(33)
            engine.spectrumLevels()?.let { levels = it }
            if (style == com.seemless.app.data.prefs.VisualizerStyle.WAVEFORM) engine.waveform(96)?.let { wave = it }
            phase += 0.033f
        }
    }
    val tall = style == com.seemless.app.data.prefs.VisualizerStyle.CIRCULAR || style == com.seemless.app.data.prefs.VisualizerStyle.AMBIENT
    androidx.compose.foundation.Canvas(Modifier.fillMaxWidth().height(if (tall) 96.dp else 40.dp).padding(top = 10.dp).semantics { contentDescription = "Visualizer: ${style.label}" }) {
        val n = levels.size
        when (style) {
            com.seemless.app.data.prefs.VisualizerStyle.BARS -> {
                if (n == 0) return@Canvas
                val w = size.width / n
                for (i in 0 until n) {
                    val h = (size.height * levels[i]).coerceAtLeast(2f)
                    drawRoundRect(color.copy(alpha = 0.55f), topLeft = androidx.compose.ui.geometry.Offset(i * w + w * 0.15f, size.height - h),
                        size = androidx.compose.ui.geometry.Size(w * 0.7f, h), cornerRadius = androidx.compose.ui.geometry.CornerRadius(w * 0.2f))
                }
            }
            com.seemless.app.data.prefs.VisualizerStyle.SPECTRUM -> {
                if (n < 2) return@Canvas
                val path = androidx.compose.ui.graphics.Path()
                val dx = size.width / (n - 1)
                path.moveTo(0f, size.height)
                for (i in 0 until n) path.lineTo(i * dx, size.height - levels[i] * size.height)
                path.lineTo(size.width, size.height); path.close()
                drawPath(path, Brush.verticalGradient(listOf(accent.copy(alpha = 0.8f), accent.copy(alpha = 0.05f))))
            }
            com.seemless.app.data.prefs.VisualizerStyle.WAVEFORM -> {
                val m = wave.size
                if (m < 2) return@Canvas
                val path = androidx.compose.ui.graphics.Path()
                val dx = size.width / (m - 1); val mid = size.height / 2
                for (i in 0 until m) { val y = mid - wave[i] * mid; if (i == 0) path.moveTo(0f, y) else path.lineTo(i * dx, y) }
                drawPath(path, color.copy(alpha = 0.7f), style = androidx.compose.ui.graphics.drawscope.Stroke(2.dp.toPx()))
            }
            com.seemless.app.data.prefs.VisualizerStyle.CIRCULAR -> {
                if (n == 0) return@Canvas
                val c0 = center; val r0 = size.minDimension * 0.22f; val span = size.minDimension * 0.26f
                for (i in 0 until n * 2) {
                    val v = levels[if (i < n) i else 2 * n - 1 - i]
                    val a = (i.toFloat() / (n * 2)) * 2 * Math.PI.toFloat() - Math.PI.toFloat() / 2
                    val dir = androidx.compose.ui.geometry.Offset(kotlin.math.cos(a), kotlin.math.sin(a))
                    drawLine(Contrast.lerp(accent, color, i.toFloat() / (n * 2)).copy(alpha = 0.8f), c0 + dir * r0, c0 + dir * (r0 + 2f + v * span),
                        strokeWidth = 3.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round)
                }
            }
            com.seemless.app.data.prefs.VisualizerStyle.AMBIENT -> {
                if (n == 0) return@Canvas
                fun band(from: Int, to: Int) = (from until to.coerceAtMost(n)).map { levels[it] }.average().toFloat()
                val bass = band(0, n / 4); val mids = band(n / 4, n * 3 / 4); val highs = band(n * 3 / 4, n)
                val blobs = listOf(Triple(bass, accent, 0f), Triple(mids, Contrast.lerp(accent, Color(0xFF64D2FF), 0.6f), 2.1f), Triple(highs, Contrast.lerp(accent, Color(0xFFFFD60A), 0.6f), 4.2f))
                for ((v, col, off) in blobs) {
                    val pos = androidx.compose.ui.geometry.Offset(center.x + kotlin.math.cos(phase * 0.4f + off) * size.width * 0.28f, center.y + kotlin.math.sin(phase * 0.3f + off) * size.height * 0.2f)
                    val r = size.minDimension * (0.25f + 0.45f * v)
                    drawCircle(Brush.radialGradient(listOf(col.copy(alpha = 0.55f), col.copy(alpha = 0f)), pos, r), r, pos)
                }
            }
        }
    }
}

@Composable
private fun LoopChip(loop: com.seemless.app.loop.LoopPlaybackState, fg: Color, fg2: Color, onToggle: () -> Unit) {
    val accent = LocalSeemlessColors.current.accent
    val active = loop.enabled && loop.loop != null && !loop.finishing && !loop.unloopable
    val label = when {
        loop.finishing -> "Ends after this"
        loop.unloopable && loop.enabled -> "Unloopable"
        loop.analyzing -> "Finding loop…"
        active -> formatDuration(loop.loop!!.durationMs) + if (loop.loop.saved) " ✓" else ""
        loop.enabled -> "Smart Loop"
        else -> "Smart Loop off"
    }
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = if (active) accent else fg.copy(alpha = if (loop.enabled) 0.22f else 0.10f),
        modifier = Modifier.height(36.dp).semantics { contentDescription = "Smart Loop button: $label. Tap to turn Smart Loop ${if (loop.enabled) "off" else "on"}." }
            .clickable(onClick = onToggle),
    ) {
        Row(Modifier.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.AllInclusive, null, tint = if (active) Contrast.onColor(accent) else fg, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(label, style = MaterialTheme.typography.labelLarge, color = if (active) Contrast.onColor(accent) else fg, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
        }
    }
}

/** Thin Apple-style scrubber: tap or drag anywhere; thickens while dragging; shows loop A/B. */
/**
 * Shown instead of the progress bar while Smart Loop repeats a loop: the music has no end, so the
 * position travels around an infinity sign (the intro is the lead-in on the left). Dragging moves
 * within the loop.
 */
@Composable
private fun InfinityProgress(playing: Boolean, position: () -> Long, aMs: Long, bMs: Long, passes: Int, fg: Color, fg2: Color, onSeek: (Long) -> Unit) {
    val accent = LocalSeemlessColors.current.accent
    var pos by remember { mutableLongStateOf(position()) }
    LaunchedEffect(playing) {
        pos = position()
        // 25 updates a second: smooth for a loop of 40 s or more, and leaves Compose idle in between
        while (playing) { delay(40); pos = position() }
    }
    val len = (bMs - aMs).coerceAtLeast(1)
    val inIntro = pos < aMs
    val frac = if (inIntro) (pos.toFloat() / aMs.coerceAtLeast(1)) else ((pos - aMs).toFloat() / len).coerceIn(0f, 1f)
    Column {
        Canvas(
            Modifier.fillMaxWidth().height(52.dp)
                .semantics { contentDescription = if (inIntro) "Smart Loop progress: intro, the loop starts at ${formatDuration(aMs)}" else "Smart Loop progress: loop ${passes + 1}, ${(frac * 100).toInt()} % through the loop" }
                .pointerInput(aMs, bMs) {
                    detectTapGestures { o -> onSeek(aMs + ((o.x / size.width).coerceIn(0f, 1f) * len).toLong()) }
                },
        ) {
            val cx = size.width / 2; val cy = size.height / 2
            val ax = size.width * 0.34f
            fun pt(t: Double): Offset {
                val d = 1 + kotlin.math.sin(t) * kotlin.math.sin(t)
                return Offset(cx + (ax * kotlin.math.cos(t) / d).toFloat(), cy + (ax * kotlin.math.sin(t) * kotlin.math.cos(t) / d).toFloat() * 1.25f)
            }
            // full sign, faint
            val path = androidx.compose.ui.graphics.Path()
            for (i in 0..200) { val p = pt(2 * Math.PI * i / 200); if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y) }
            drawPath(path, fg.copy(alpha = 0.22f), style = androidx.compose.ui.graphics.drawscope.Stroke(width = 5f, cap = StrokeCap.Round))
            // the intro is a lead-in line ending at the sign's right tip (where the loop starts)
            val start = pt(0.0)
            val lead = Offset(size.width - 4f, cy)
            if (inIntro) {
                drawLine(fg.copy(alpha = 0.22f), lead, start, strokeWidth = 5f, cap = StrokeCap.Round)
                val p = Offset(lead.x + (start.x - lead.x) * frac, cy)
                drawLine(fg, lead, p, strokeWidth = 5f, cap = StrokeCap.Round)
                drawCircle(accent, 8f, p)
            } else {
                val done = androidx.compose.ui.graphics.Path()
                val steps = (200 * frac).toInt().coerceAtLeast(1)
                for (i in 0..steps) { val p = pt(2 * Math.PI * frac * i / steps); if (i == 0) done.moveTo(p.x, p.y) else done.lineTo(p.x, p.y) }
                drawPath(done, accent, style = androidx.compose.ui.graphics.drawscope.Stroke(width = 5f, cap = StrokeCap.Round))
                drawCircle(accent, 9f, pt(2 * Math.PI * frac))
            }
        }
        Row(Modifier.fillMaxWidth()) {
            Text(if (inIntro) "Intro · ${formatDuration(pos)}" else "Loop ${passes + 1}", style = MaterialTheme.typography.labelMedium, color = fg2)
            Spacer(Modifier.weight(1f))
            Text("Smart Loop · ${formatDuration(aMs)} – ${formatDuration(bMs)}", style = MaterialTheme.typography.labelMedium, color = fg2)
        }
    }
}

@Composable
private fun ProgressBar(position: Long, duration: Long, loop: Pair<Long, Long>?, fg: Color, fg2: Color, onSeek: (Long) -> Unit) {
    var dragging by remember { mutableStateOf<Float?>(null) }
    val frac = if (duration > 0) (position.toFloat() / duration).coerceIn(0f, 1f) else 0f
    val accent = LocalSeemlessColors.current.accent
    val thickness by animateFloatAsState(if (dragging != null) 10f else 5f, label = "scrub")
    Column {
        Canvas(
            Modifier.fillMaxWidth().height(36.dp)
                .semantics { contentDescription = "Playback position ${formatDuration(position)} of ${formatDuration(duration)}" }
                .pointerInput(duration) {
                    detectTapGestures { o -> if (duration > 0) onSeek(((o.x / size.width).coerceIn(0f, 1f) * duration).toLong()) }
                }
                .pointerInput(duration) {
                    detectHorizontalDragGestures(
                        onDragStart = { o -> dragging = (o.x / size.width).coerceIn(0f, 1f) },
                        onDragEnd = { dragging?.let { if (duration > 0) onSeek((it * duration).toLong()) }; dragging = null },
                        onDragCancel = { dragging = null },
                    ) { change, _ -> dragging = (change.position.x / size.width).coerceIn(0f, 1f) }
                },
        ) {
            val y = size.height / 2
            val p = (dragging ?: frac) * size.width
            drawLine(fg.copy(alpha = 0.22f), Offset(0f, y), Offset(size.width, y), strokeWidth = thickness, cap = StrokeCap.Round)
            if (loop != null && duration > 0) {
                val a = size.width * (loop.first.toFloat() / duration)
                val b = size.width * (loop.second.toFloat() / duration)
                drawLine(accent.copy(alpha = 0.45f), Offset(a, y), Offset(b, y), strokeWidth = thickness, cap = StrokeCap.Butt)
                drawLine(accent, Offset(a, y - 11), Offset(a, y + 11), strokeWidth = 4f, cap = StrokeCap.Round)
                drawLine(accent, Offset(b, y - 11), Offset(b, y + 11), strokeWidth = 4f, cap = StrokeCap.Round)
            }
            drawLine(fg, Offset(0f, y), Offset(p, y), strokeWidth = thickness, cap = StrokeCap.Round)
        }
        Row(Modifier.fillMaxWidth()) {
            val shown = dragging?.let { (it * duration).toLong() } ?: position
            Text(formatDuration(shown), style = MaterialTheme.typography.labelMedium, color = fg2)
            Spacer(Modifier.weight(1f))
            Text("-" + formatDuration((duration - shown).coerceAtLeast(0)), style = MaterialTheme.typography.labelMedium, color = fg2)
        }
    }
}
