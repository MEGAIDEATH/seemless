package com.seemless.app.ui.info

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.seemless.app.playback.engine.OutputInfo
import com.seemless.app.ui.components.GroupCard
import com.seemless.app.ui.components.InfoRow
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.components.formatDuration
import com.seemless.app.ui.components.formatPrecise
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.app.scan.ScanScope
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.scan.ScanMode
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Track details. Source-file properties come from the file's headers; output properties describe
 * what Seemless hands to Android's audio system. The two are shown separately and Seemless makes no
 * bit-perfect claim, because Android may resample or mix before audio reaches the device.
 */
@Composable
fun TrackInfoScreen(trackId: Long, onBack: () -> Unit) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val scope = rememberCoroutineScope()
    val track by remember(trackId) { c.db.tracks().observe(trackId) }.collectAsState(initial = null)
    val loop by remember(trackId) { c.loops.observe(trackId) }.collectAsState(initial = null)
    val isCurrent = c.playback.player.currentTrackId == trackId
    val output by produceState<OutputInfo?>(null, isCurrent) { value = if (isCurrent) c.playback.engine.refreshOutputInfo() else null }
    BackHandler(onBack = onBack)
    val t = track ?: return
    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState())) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            Text("Track Info", style = MaterialTheme.typography.titleLarge)
        }
        var editing by remember { mutableStateOf(false) }
        val lastEdit by remember(trackId) { c.db.tagBackups().observeLatest(trackId) }.collectAsState(initial = null)
        var undoMsg by remember { mutableStateOf<String?>(null) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { Header("Song") }
            androidx.compose.material3.TextButton(onClick = { editing = true }) { Text("Edit details") }
        }
        if (editing) MetadataEditor(t) { editing = false }
        lastEdit?.let { b ->
            Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (b.backupPath.isNotEmpty()) "Edited in the file · original kept" else "Edited in Seemless", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.weight(1f))
                androidx.compose.material3.TextButton(onClick = {
                    scope.launch {
                        undoMsg = when (val r = c.metadata.undo(b)) {
                            com.seemless.app.metadata.MetadataRepository.FileResult.Done -> null
                            is com.seemless.app.metadata.MetadataRepository.FileResult.Failed -> r.message
                            is com.seemless.app.metadata.MetadataRepository.FileResult.NeedsPermission -> "Android must allow Seemless to change the file; use Edit details › Save into the file first."
                        }
                    }
                }) { Text("Undo edit") }
            }
            undoMsg?.let { Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp)) }
        }
        GroupCard {
            InfoRow("Title", t.title); Separator(startPadding = 16.dp)
            InfoRow("Artist", t.displayArtist); Separator(startPadding = 16.dp)
            InfoRow("Album", t.displayAlbum); Separator(startPadding = 16.dp)
            InfoRow("Album artist", t.albumArtist ?: "—"); Separator(startPadding = 16.dp)
            InfoRow("Track", listOfNotNull(t.trackNumber?.toString(), t.discNumber?.let { "disc $it" }).joinToString(", ").ifEmpty { "—" }); Separator(startPadding = 16.dp)
            InfoRow("Year", t.year?.toString() ?: "—"); Separator(startPadding = 16.dp)
            InfoRow("Genre", t.genre ?: "—"); Separator(startPadding = 16.dp)
            InfoRow("Composer", t.composer ?: "—")
        }
        Header("Source file")
        GroupCard {
            InfoRow("Format", t.codec ?: t.mimeType ?: "Unknown"); Separator(startPadding = 16.dp)
            InfoRow("Sample rate", t.sampleRate?.let { "$it Hz" } ?: "Not reported"); Separator(startPadding = 16.dp)
            InfoRow("Bit depth", t.bitDepth?.let { "$it-bit" } ?: "Not applicable / not reported"); Separator(startPadding = 16.dp)
            InfoRow("Channels", t.channels?.let { when (it) { 1 -> "Mono"; 2 -> "Stereo"; else -> "$it channels" } } ?: "—"); Separator(startPadding = 16.dp)
            InfoRow("Bitrate", t.bitrate?.takeIf { it > 0 }?.let { "${it / 1000} kbps" } ?: "—"); Separator(startPadding = 16.dp)
            InfoRow("Duration", formatDuration(t.durationMs)); Separator(startPadding = 16.dp)
            InfoRow("File size", "%.1f MB".format(t.sizeBytes / 1_048_576.0)); Separator(startPadding = 16.dp)
            InfoRow("File", t.displayName); Separator(startPadding = 16.dp)
            InfoRow("Folder", t.folder.ifEmpty { "—" }); Separator(startPadding = 16.dp)
            InfoRow("Playable here", if (t.playable) "Yes" else (t.unsupportedReason ?: "No")); Separator(startPadding = 16.dp)
            val loud by produceState<String?>(null, t.id) {
                value = c.db.loudness().forTrack(t.id)?.let { l -> "%.1f LUFS · true peak %.1f dBTP".format(l.integratedLufs, l.truePeakDb) } ?: "Not measured yet"
            }
            InfoRow("Loudness", loud ?: "…")
        }
        Header("Your marks")
        GroupCard {
            val scope = rememberCoroutineScope()
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { scope.launch { c.db.tracks().setFavorite(t.id, !t.favorite) } }) {
                    Icon(if (t.favorite) androidx.compose.material.icons.Icons.Filled.Favorite else androidx.compose.material.icons.Icons.Filled.FavoriteBorder,
                        if (t.favorite) "Remove from favourites" else "Add to favourites", tint = colors.accentText)
                }
                for (n in 1..5) IconButton(onClick = { scope.launch { c.db.tracks().setRating(t.id, if (t.rating == n) 0 else n) } }, modifier = Modifier.padding(0.dp)) {
                    Icon(if (t.rating >= n) androidx.compose.material.icons.Icons.Filled.Star else androidx.compose.material.icons.Icons.Filled.StarBorder, "$n stars", tint = colors.accentText)
                }
            }
            Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Disliked", Modifier.weight(1f))
                androidx.compose.material3.Switch(t.disliked, { v -> scope.launch { c.db.tracks().setDisliked(t.id, v) } })
            }
            Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Plays ${t.playCount} · skips ${t.skipCount}", Modifier.weight(1f))
                if (t.skipCount > 0) TextButton(onClick = { scope.launch { c.db.tracks().resetSkips(t.id) } }) { Text("Reset skips") }
            }
        }
        Header("Artwork")
        GroupCard {
            val scope = rememberCoroutineScope()
            val version by c.artwork.version.collectAsState()
            val art by produceState<com.seemless.app.artwork.ArtworkRepository.Resolved?>(null, t.id, version) { value = c.artwork.resolve(t) }
            val pick = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.GetContent()) { uri ->
                if (uri != null) scope.launch { c.artwork.setManualForTrack(t, uri) }
            }
            InfoRow("Source", art?.source?.label ?: "…"); Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp)) {
                TextButton(onClick = { pick.launch("image/*") }) { Text("Replace for this song") }
                if (art?.source != com.seemless.app.artwork.ArtworkRepository.Source.REMOVED) TextButton(onClick = { scope.launch { c.artwork.removeForTrack(t) } }) { Text("Remove") }
                TextButton(onClick = { scope.launch { c.artwork.resetTrack(t) } }) { Text(if (art?.source == com.seemless.app.artwork.ArtworkRepository.Source.TRACK_MANUAL || art?.source == com.seemless.app.artwork.ArtworkRepository.Source.REMOVED) "Reset" else "Refresh") }
            }
        }
        Header("Volume normalisation")
        GroupCard {
            val scope = rememberCoroutineScope()
            var tick by remember { mutableStateOf(0) }
            val enabled by c.loudness.enabledFlow.collectAsState()
            val d = remember(t.id, tick, enabled) { c.loudness.decision(t.id) }
            val manual = remember(t.id, tick) { c.loudness.manualDb(t.id) }
            InfoRow("Automatic gain", if (c.loudness.isMeasured(t.id)) "%+.1f dB".format(d.automaticDb) else "Not measured yet"); Separator(startPadding = 16.dp)
            InfoRow("Your correction", manual?.let { "%+.1f dB".format(it) } ?: "None"); Separator(startPadding = 16.dp)
            InfoRow("Applied", if (!enabled) "Off (normalisation is switched off)" else "%+.1f dB%s".format(d.appliedDb, if (d.peakLimited) ", limited to keep the true peak under -1 dBTP" else "")); Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Correction", Modifier.weight(1f))
                TextButton(onClick = { scope.launch { c.loudness.setManual(t.id, (manual ?: 0.0) - 0.5); tick++ } }) { Text("−0.5 dB") }
                TextButton(onClick = { scope.launch { c.loudness.setManual(t.id, (manual ?: 0.0) + 0.5); tick++ } }) { Text("+0.5 dB") }
            }
            if (manual != null) TextButton(onClick = { scope.launch { c.loudness.resetManual(t.id); tick++ } }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Reset to automatic") }
        }
        Header("Output on this device")
        GroupCard {
            val o = output
            if (o == null) {
                Text("Play this track to see what Seemless sends to Android's audio system.", Modifier.padding(16.dp), color = colors.secondaryText)
            } else {
                InfoRow("Decoded as", o.decoded.ifEmpty { "—" }); Separator(startPadding = 16.dp)
                InfoRow("Sent to Android", "${o.sampleRate} Hz · ${o.encoding} · ${if (o.channels == 1) "mono" else "stereo"}"); Separator(startPadding = 16.dp)
                if (o.sourceChannels > 2) { InfoRow("Downmix", "${o.sourceChannels} → 2 channels"); Separator(startPadding = 16.dp) }
                InfoRow("System mixer rate", o.mixerSampleRate?.let { "$it Hz" } ?: "Not reported"); Separator(startPadding = 16.dp)
                InfoRow("Output device", listOfNotNull(o.deviceType, o.deviceName).joinToString(" · ").ifEmpty { "Not reported" }); Separator(startPadding = 16.dp)
                InfoRow("Device rates", o.deviceSampleRates.takeIf { it.isNotEmpty() }?.joinToString(", ") { "${it / 1000.0} k" } ?: "Any / not reported"); Separator(startPadding = 16.dp)
                InfoRow("Buffer", "${o.bufferMs} ms · underruns ${o.underruns}")
                Text(
                    "Android can resample and mix audio before it reaches the speaker or headphones, so Seemless cannot verify bit-perfect output. Seemless outputs at the file's own sample rate in 32-bit float; “Decoded as” shows the precision the decoder on this device delivers.",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(16.dp),
                )
            }
        }
        Header("Listening")
        GroupCard {
            InfoRow("Plays", t.playCount.toString()); Separator(startPadding = 16.dp)
            InfoRow("Skips", t.skipCount.toString()); Separator(startPadding = 16.dp)
            InfoRow("Last played", t.lastPlayedAt?.let { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it)) } ?: "—")
            TextButton(onClick = { scope.launch { c.listening.resetSkips(t.id) } }, enabled = t.skipCount > 0, modifier = Modifier.padding(start = 8.dp)) { Text("Reset skip count") }
        }
        Header("Smart Loop")
        GroupCard {
            Row(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Mark as unloopable", style = MaterialTheme.typography.bodyLarge)
                    Text(if (t.unloopable) "Always plays to its end; the queue then continues" else "Can loop seamlessly",
                        style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
                androidx.compose.material3.Switch(checked = t.unloopable, onCheckedChange = { v -> c.playback.loops.setUnloopable(t.id, v) })
            }
            Separator(startPadding = 16.dp)
            com.seemless.app.ui.portable.ExportLoopsButton(com.seemless.app.portable.ExportScope.Tracks(listOf(t.id), t.title), "Export this song's loop",
                Modifier.padding(start = 8.dp))
            Separator(startPadding = 16.dp)
            val st = loop?.status ?: AnalysisStatus.NOT_ANALYZED
            InfoRow("Analysis", st.label); Separator(startPadding = 16.dp)
            loop?.analysis?.let { a ->
                a.analyzedAt?.let { InfoRow("Analysed", DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it))); Separator(startPadding = 16.dp) }
                a.tempoBpm?.let { InfoRow("Tempo", "%.1f BPM".format(it)); Separator(startPadding = 16.dp) }
                a.analysisMillis?.let { InfoRow("Analysis time", "${it} ms"); Separator(startPadding = 16.dp) }
                a.message?.let { InfoRow("Note", it); Separator(startPadding = 16.dp) }
            }
            InfoRow("Recommendations", "${loop?.candidates?.size ?: 0}"); Separator(startPadding = 16.dp)
            val sel = loop?.selection
            InfoRow("Saved loop", sel?.let { "${formatPrecise(it.startMs)} → ${formatPrecise(it.endMs)} (${if (it.selectionType == "MANUAL") "manual" else "chosen"}${if (!it.valid) ", invalid" else ""})" } ?: "None")
            Row {
                TextButton(onClick = { scope.launch { c.scanManager.start(ScanScope.Tracks(listOf(t.id)), ScanMode.REANALYZE_ALL) } }, modifier = Modifier.padding(start = 8.dp)) {
                    Text(if (st == AnalysisStatus.NOT_ANALYZED) "Analyse" else "Reanalyse")
                }
            }
        }
        Spacer(Modifier.height(120.dp))
    }
}

@Composable
private fun Header(text: String) {
    Text(text.uppercase(), style = MaterialTheme.typography.labelMedium, color = LocalSeemlessColors.current.secondaryText, modifier = Modifier.padding(start = 32.dp, top = 20.dp, bottom = 4.dp))
}
