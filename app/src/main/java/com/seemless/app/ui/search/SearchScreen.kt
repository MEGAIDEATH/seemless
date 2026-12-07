package com.seemless.app.ui.search

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.ui.components.Artwork
import com.seemless.app.ui.components.EmptyState
import com.seemless.app.ui.components.LargeTitle
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.SectionHeader
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.components.TrackRow
import com.seemless.app.ui.library.LibraryDest
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.delay

@Composable
fun SearchScreen(onOpen: (LibraryDest) -> Unit) {
    val c = LocalContainer.current
    val actions = LocalTrackActions.current
    val colors = LocalSeemlessColors.current
    var query by rememberSaveable { mutableStateOf("") }
    val results by produceState<List<TrackEntity>>(emptyList(), query) {
        if (query.isBlank()) { value = emptyList(); return@produceState }
        delay(200) // debounce typing
        value = c.db.tracks().search(query.trim())
    }
    val albums = results.filter { !it.album.isNullOrBlank() && it.album!!.contains(query.trim(), ignoreCase = true) }
        .distinctBy { it.albumKey }.take(10)
    val artists = results.mapNotNull { it.artist }.filter { it.contains(query.trim(), ignoreCase = true) }.distinct().take(10)
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 140.dp)) {
        item { LargeTitle("Search") }
        item {
            OutlinedTextField(
                query, { query = it }, singleLine = true, shape = RoundedCornerShape(12.dp),
                placeholder = { Text("Songs, artists, albums") },
                leadingIcon = { Icon(Icons.Filled.Search, null) },
                trailingIcon = { if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Filled.Clear, "Clear search") } },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            )
        }
        if (query.isNotBlank() && results.isEmpty()) item { EmptyState("No results", "Nothing in your library matches “$query”.") }
        if (artists.isNotEmpty()) {
            item { SectionHeader("Artists") }
            items(artists) { a ->
                Text(a, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.fillMaxWidth().clickable { onOpen(LibraryDest.Artist(a)) }.padding(horizontal = 20.dp, vertical = 12.dp))
                Separator(startPadding = 20.dp)
            }
        }
        if (albums.isNotEmpty()) {
            item { SectionHeader("Albums") }
            items(albums, key = { "al" + it.albumKey }) { t ->
                Row(Modifier.fillMaxWidth().clickable { onOpen(LibraryDest.Album(t.album!!, t.albumArtist ?: t.artist ?: "")) }.padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Artwork(t, Modifier.size(48.dp), 48.dp)
                    Spacer(Modifier.width(12.dp))
                    Column {
                        Text(t.album!!, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(t.albumArtist ?: t.displayArtist, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                    }
                }
            }
        }
        if (results.isNotEmpty()) {
            item { SectionHeader("Songs") }
            itemsIndexed(results, key = { _, t -> t.id }) { i, t -> TrackRow(t, onClick = { actions.play(results, i) }); Separator() }
        }
    }
}
