package com.seemless.app.ui.info

import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.material3.Surface
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.metadata.MetadataRepository
import com.seemless.app.metadata.TagValues
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.metadata.Recognition
import com.seemless.core.metadata.RecognitionMatch
import com.seemless.core.metadata.TagField
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private fun TagField.label() = when (this) {
    TagField.TITLE -> "Title"; TagField.ARTIST -> "Artist"; TagField.ALBUM -> "Album"; TagField.ALBUM_ARTIST -> "Album artist"
    TagField.GENRE -> "Genre"; TagField.YEAR -> "Year"; TagField.TRACK -> "Track number"; TagField.DISC -> "Disc number"; TagField.COMPOSER -> "Composer"
}

/**
 * Edit a song's details. "Save" changes Seemless's library only; "Save into the file" also writes
 * the tags into the music file (FLAC, MP3) after keeping a copy of the original, and only after
 * Android has asked the user where it must. "Identify" suggests details from MusicBrainz.
 */
@Composable
fun MetadataEditor(track: TrackEntity, onClose: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val scope = rememberCoroutineScope()
    val repo = c.metadata
    var v by remember(track.id) { mutableStateOf(TagValues.of(track)) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var confirmFile by remember { mutableStateOf(false) }
    var askIdentify by remember { mutableStateOf(false) }
    var matches by remember { mutableStateOf<List<RecognitionMatch>?>(null) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        if (r.resultCode == Activity.RESULT_OK) scope.launch { busy = true; handle(repo.saveToFile(track, v), onClose) { message = it }; busy = false }
        else message = "Not saved into the file (Android asked and it was declined). Your changes are still here."
    }
    fun handleResult(r: MetadataRepository.FileResult) {
        when (r) {
            MetadataRepository.FileResult.Done -> onClose()
            is MetadataRepository.FileResult.NeedsPermission -> permission.launch(IntentSenderRequest.Builder(r.request).build())
            is MetadataRepository.FileResult.Failed -> message = r.message
        }
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxWidth().padding(12.dp), shape = MaterialTheme.shapes.extraLarge) {
            Column(Modifier.padding(20.dp).verticalScroll(rememberScrollState())) {
                Text("Edit details", style = MaterialTheme.typography.headlineSmall)
                Text(track.displayName, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Spacer(Modifier.height(8.dp))
                for (f in TagField.entries) {
                    OutlinedTextField(v.get(f), { v = v.with(f, it) }, label = { Text(f.label()) }, singleLine = true, modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp))
                }
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = { askIdentify = true }, enabled = !busy) { Text("Identify song…") }
                message?.let { Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 6.dp)) }
                if (busy) CircularProgressIndicator(Modifier.padding(8.dp))
                Spacer(Modifier.height(12.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = onClose) { Text("Cancel") }
                    Spacer(Modifier.weight(1f))
                    if (repo.canWriteFile(track)) OutlinedButton(onClick = { confirmFile = true }, enabled = !busy) { Text("Save into the file") }
                    Button(onClick = { scope.launch { busy = true; repo.saveToLibrary(track, v); busy = false; onClose() } }, enabled = !busy) { Text("Save") }
                }
                Text("Save keeps the change in Seemless only; the music file stays as it is.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(top = 6.dp))
            }
        }
    }
    if (confirmFile) AlertDialog(
        onDismissRequest = { confirmFile = false },
        title = { Text("Change the music file?") },
        text = { Text("Seemless will write these details into \"${track.displayName}\". A copy of the original file is kept on this device, so you can undo it from Track Info. Other tags, lyrics and artwork in the file stay as they are.") },
        confirmButton = { TextButton(onClick = { confirmFile = false; scope.launch { busy = true; message = null; handleResult(repo.saveToFile(track, v)); busy = false } }) { Text("Write to file") } },
        dismissButton = { TextButton(onClick = { confirmFile = false }) { Text("Cancel") } },
    )
    if (askIdentify) {
        val req = Recognition.musicBrainzRequest(v.title, v.artist)
        AlertDialog(
            onDismissRequest = { askIdentify = false },
            title = { Text("Identify this song?") },
            text = { Text("Seemless will send ${req.sends} to ${req.provider}. No audio is uploaded. You choose which result to use; nothing changes until you save.\n\nOn Android, songs are matched by their details; fingerprint matching (AcoustID) is available in Seemless for Windows and Linux.") },
            confirmButton = {
                TextButton(onClick = {
                    askIdentify = false
                    scope.launch {
                        busy = true; message = null
                        val title = v.title.ifBlank { track.displayName.substringBeforeLast('.') }
                        matches = runCatching {
                            withContext(Dispatchers.IO) { Recognition.parseMusicBrainz(Recognition.fetch(Recognition.musicBrainzUrl(title, v.artist.ifBlank { null }, track.durationMs)), track.durationMs) }
                        }.onFailure { message = "MusicBrainz could not be reached (${it.message})" }.getOrNull()
                        busy = false
                    }
                }) { Text("Search") }
            },
            dismissButton = { TextButton(onClick = { askIdentify = false }) { Text("Cancel") } },
        )
    }
    matches?.let { list ->
        AlertDialog(
            onDismissRequest = { matches = null },
            title = { Text(if (list.isEmpty()) "No matches" else "Choose a match") },
            text = {
                Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                    if (list.isEmpty()) Text("Try correcting the title or artist and search again.")
                    list.forEach { m ->
                        Column(Modifier.fillMaxWidth().clickable {
                            v = v.copy(
                                title = m.title, artist = m.artist ?: v.artist, album = m.album ?: v.album,
                                year = m.year?.toString() ?: v.year, track = m.trackNumber?.toString() ?: v.track,
                            )
                            matches = null
                            message = "Filled in from ${m.provider} (recording ${m.recordingId.take(8)}…). Check the details, then save."
                        }.padding(vertical = 8.dp)) {
                            Text(m.title, fontWeight = FontWeight.SemiBold)
                            Text(listOfNotNull(m.artist, m.releaseInfo).joinToString(" · "), style = MaterialTheme.typography.bodySmall)
                            Text("${m.provider} · ${(m.confidence * 100).toInt()} % match · ${m.recordingId}", style = MaterialTheme.typography.labelSmall, color = colors.secondaryText)
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { matches = null }) { Text("Close") } },
        )
    }
}

private fun handle(r: MetadataRepository.FileResult, onClose: () -> Unit, onMessage: (String) -> Unit) {
    when (r) {
        MetadataRepository.FileResult.Done -> onClose()
        is MetadataRepository.FileResult.NeedsPermission -> onMessage("Android did not allow the change.")
        is MetadataRepository.FileResult.Failed -> onMessage(r.message)
    }
}
