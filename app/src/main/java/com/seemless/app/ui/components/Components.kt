package com.seemless.app.ui.components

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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.PlaylistAdd
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.automirrored.filled.PlaylistPlay
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.seemless.app.AppContainer
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.theme.LocalSeemlessColors
import java.io.File
import java.util.Locale

val LocalContainer = staticCompositionLocalOf<AppContainer> { error("No container") }

/** Actions every track list offers (wired once in the root). */
class TrackActions(
    val play: (List<TrackEntity>, Int) -> Unit,
    val playNext: (TrackEntity) -> Unit,
    val addToQueue: (TrackEntity) -> Unit,
    val addToPlaylist: (TrackEntity) -> Unit,
    val showInfo: (TrackEntity) -> Unit,
)

val LocalTrackActions = staticCompositionLocalOf<TrackActions> { error("No actions") }

fun formatDuration(ms: Long): String {
    if (ms <= 0) return "0:00"
    val total = ms / 1000
    val h = total / 3600
    val m = (total % 3600) / 60
    val s = total % 60
    return if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, s) else String.format(Locale.US, "%d:%02d", m, s)
}

fun formatPrecise(ms: Long): String {
    val m = ms / 60000
    val s = (ms % 60000) / 1000
    val milli = ms % 1000
    return String.format(Locale.US, "%d:%02d.%03d", m, s, milli)
}

fun formatEta(ms: Long): String {
    val min = ms / 60000
    return when {
        min < 1 -> "less than a minute"
        min < 60 -> "about $min min"
        else -> "about ${min / 60} h ${min % 60} min"
    }
}

/** Album art for a track, loaded asynchronously from the local cache (or embedded art). */
@Composable
fun Artwork(
    track: TrackEntity?,
    modifier: Modifier = Modifier,
    size: Dp = 48.dp,
    corner: Dp = 6.dp,
    allowOnline: Boolean = false,
) {
    val c = LocalContainer.current
    val version by c.artwork.version.collectAsState()
    // keyed by the track (never the album): songs of one album can have different covers
    val file by produceState<File?>(null, track?.id, track?.dateModified, allowOnline, version) {
        value = track?.let { c.artwork.fileFor(it) ?: if (allowOnline) c.artwork.fetchOnlineIfAllowed(it) else null }
    }
    ArtworkBox(file, modifier, size, corner)
}

@Composable
fun ArtworkById(trackId: Long, modifier: Modifier = Modifier, size: Dp = 48.dp, corner: Dp = 6.dp) {
    val c = LocalContainer.current
    val version by c.artwork.version.collectAsState()
    val file by produceState<File?>(null, trackId, version) {
        value = c.db.tracks().byId(trackId)?.let { c.artwork.fileFor(it) }
    }
    ArtworkBox(file, modifier, size, corner)
}

@Composable
fun ArtworkBox(file: File?, modifier: Modifier, size: Dp, corner: Dp) {
    val colors = LocalSeemlessColors.current
    val px = with(LocalDensity.current) { size.roundToPx() }.coerceAtLeast(64)
    val ctx = LocalContext.current
    Box(
        modifier
            .clip(RoundedCornerShape(corner))
            .background(
                Brush.linearGradient(
                    if (colors.isDark) listOf(Color(0xFF3A3A3C), Color(0xFF242426)) else listOf(Color(0xFFE5E5EA), Color(0xFFD1D1D6)),
                ),
            ),
        contentAlignment = Alignment.Center,
    ) {
        if (file != null) {
            AsyncImage(
                model = remember(file, px) { ImageRequest.Builder(ctx).data(file).size(px).crossfade(150).build() },
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Icon(Icons.Filled.MusicNote, null, tint = colors.tertiaryText, modifier = Modifier.size(size * 0.4f))
        }
    }
}

@Composable
fun LargeTitle(text: String, modifier: Modifier = Modifier, actions: @Composable () -> Unit = {}) {
    Row(
        modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 12.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, style = MaterialTheme.typography.displaySmall, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

@Composable
fun SectionHeader(text: String, modifier: Modifier = Modifier, subtitle: String? = null, action: (@Composable () -> Unit)? = null) {
    Row(modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(text, style = MaterialTheme.typography.headlineSmall)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText)
        }
        action?.invoke()
    }
}

@Composable
fun TrackRow(
    track: TrackEntity,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    showArtwork: Boolean = true,
    leadingNumber: Int? = null,
    hasLoop: Boolean = false,
    trailing: (@Composable () -> Unit)? = null,
) {
    val colors = LocalSeemlessColors.current
    val actions = LocalTrackActions.current
    var menu by remember { mutableStateOf(false) }
    Row(
        modifier
            .fillMaxWidth()
            .clickable(enabled = track.playable, onClick = onClick)
            .padding(start = 20.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        when {
            leadingNumber != null -> Text(
                "$leadingNumber", style = MaterialTheme.typography.bodyMedium, color = colors.secondaryText,
                modifier = Modifier.width(28.dp),
            )
            showArtwork -> { Artwork(track, Modifier.size(48.dp), 48.dp); Spacer(Modifier.width(12.dp)) }
        }
        Column(Modifier.weight(1f)) {
            Text(
                track.title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis,
                color = if (track.playable) MaterialTheme.colorScheme.onBackground else colors.tertiaryText,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (hasLoop) {
                    Icon(Icons.Filled.AllInclusive, "Saved loop", tint = colors.accentText, modifier = Modifier.size(14.dp))
                    Spacer(Modifier.width(4.dp))
                }
                Text(
                    if (!track.playable) (track.unsupportedReason ?: "Not playable on this device") else track.displayArtist,
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
        }
        trailing?.invoke()
        Box {
            IconButton(onClick = { menu = true }, modifier = Modifier.semantics { contentDescription = "More options for ${track.title}" }) {
                Icon(Icons.Filled.MoreVert, null, tint = colors.secondaryText)
            }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text("Play next") }, leadingIcon = { Icon(Icons.AutoMirrored.Filled.PlaylistPlay, null) }, enabled = track.playable,
                    onClick = { menu = false; actions.playNext(track) })
                DropdownMenuItem(text = { Text("Add to queue") }, leadingIcon = { Icon(Icons.AutoMirrored.Filled.QueueMusic, null) }, enabled = track.playable,
                    onClick = { menu = false; actions.addToQueue(track) })
                DropdownMenuItem(text = { Text("Add to playlist…") }, leadingIcon = { Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null) },
                    onClick = { menu = false; actions.addToPlaylist(track) })
                DropdownMenuItem(text = { Text("Track info") }, leadingIcon = { Icon(Icons.Filled.Info, null) },
                    onClick = { menu = false; actions.showInfo(track) })
            }
        }
    }
}

@Composable
fun Separator(modifier: Modifier = Modifier, startPadding: Dp = 80.dp) {
    HorizontalDivider(modifier.padding(start = startPadding), thickness = 0.5.dp, color = LocalSeemlessColors.current.separator)
}

@Composable
fun EmptyState(title: String, message: String, modifier: Modifier = Modifier, action: (@Composable () -> Unit)? = null) {
    Column(
        modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 48.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        Text(message, style = MaterialTheme.typography.bodyMedium, color = LocalSeemlessColors.current.secondaryText, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (action != null) { Spacer(Modifier.height(8.dp)); action() }
    }
}

/** Grouped "inset" card used by settings and info screens. */
@Composable
fun GroupCard(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Column(
        modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).clip(RoundedCornerShape(12.dp))
            .background(LocalSeemlessColors.current.card),
    ) { content() }
}

@Composable
fun InfoRow(label: String, value: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.Top) {
        Text(label, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(0.45f))
        Text(value, style = MaterialTheme.typography.bodyLarge, color = LocalSeemlessColors.current.secondaryText, modifier = Modifier.weight(0.55f), textAlign = androidx.compose.ui.text.style.TextAlign.End)
    }
}
