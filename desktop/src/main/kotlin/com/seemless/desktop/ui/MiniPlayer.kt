package com.seemless.desktop.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.desktop.AppServices

/** Compact always-on-top controls for the current song. */
@Composable
fun MiniPlayer(s: AppServices, dark: Boolean, onExpand: () -> Unit) {
    val st by s.player.state.collectAsState()
    MaterialTheme(colorScheme = SeemlessColors.scheme(dark)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.surface) {
            Row(Modifier.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(st.current?.title ?: "Nothing playing", maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
                    st.current?.let { Text(it.displayArtist + if (st.finishing) " · ends after this" else "", maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall) }
                }
                IconButton(onClick = { s.player.previous() }) { Icon(Icons.Filled.SkipPrevious, "Previous") }
                IconButton(onClick = { s.player.toggle() }) { Icon(if (st.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (st.playing) "Pause" else "Play", Modifier.size(30.dp)) }
                IconButton(onClick = { s.player.userNext() }) { Icon(Icons.Filled.SkipNext, "Next") }
                IconButton(onClick = onExpand) { Icon(Icons.Filled.OpenInFull, "Open full window") }
            }
        }
    }
}
