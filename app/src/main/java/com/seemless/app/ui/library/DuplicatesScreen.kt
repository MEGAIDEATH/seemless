package com.seemless.app.ui.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.components.GroupCard
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.library.DupCandidate
import com.seemless.core.library.DuplicateGroup
import com.seemless.core.library.Duplicates
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

fun TrackEntity.dupCandidate() = DupCandidate(id, title, artist, durationMs, sizeBytes, quickHash, codec, sampleRate, bitDepth, bitrate)

/** Possible duplicates in the library. Seemless only points them out: files are never deleted. */
@Composable
fun DuplicatesScreen(onBack: () -> Unit) {
    BackHandler(onBack = onBack)
    val c = LocalContainer.current
    val actions = LocalTrackActions.current
    val colors = LocalSeemlessColors.current
    val data by produceState<Pair<List<DuplicateGroup>, Map<Long, TrackEntity>>?>(null) {
        value = withContext(Dispatchers.Default) {
            val tracks = c.db.tracks().allAvailable()
            Duplicates.find(tracks.map { it.dupCandidate() }) to tracks.associateBy { it.id }
        }
    }
    LazyColumn(Modifier.fillMaxSize().statusBarsPadding(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                Text("Duplicates", style = MaterialTheme.typography.headlineSmall)
            }
            Text(
                when (val d = data) {
                    null -> "Looking for duplicates…"
                    else -> if (d.first.isEmpty()) "No duplicates found." else "${d.first.size} sets. Files are never deleted by Seemless; open a song to see where it is stored."
                },
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
            )
        }
        val d = data ?: return@LazyColumn
        items(d.first) { g ->
            Text(g.kind.label, style = MaterialTheme.typography.labelLarge, color = colors.secondaryText, modifier = Modifier.padding(start = 20.dp, top = 12.dp))
            GroupCard {
                g.tracks.forEachIndexed { i, t ->
                    val e = d.second[t.id] ?: return@forEachIndexed
                    if (i > 0) Separator(startPadding = 16.dp)
                    Column(Modifier.fillMaxWidth().clickable { actions.showInfo(e) }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                        Text(e.title + if (t.id == g.keep) "  · best quality" else "", style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(listOfNotNull(e.artist, formatDuration(e.durationMs), quality(e)).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                        Text(e.folder + e.displayName, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

private fun quality(e: TrackEntity): String = listOfNotNull(
    e.codec?.uppercase(),
    e.bitDepth?.let { "$it-bit" },
    e.sampleRate?.let { "%.1f kHz".format(it / 1000.0) },
    e.bitrate?.takeIf { it > 0 }?.let { "${it / 1000} kbps" },
).joinToString(" ")
