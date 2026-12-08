package com.seemless.app.ui.info

import androidx.activity.compose.BackHandler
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
        Header("Song")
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
                value = c.db.loudness().forTrack(t.id)?.let { l ->
                    "%.1f LUFS · peak %.1f dBTP · gain %+.1f dB".format(l.integratedLufs, l.truePeakDb,
                        com.seemless.loopengine.LoudnessNormalization.gainDb(com.seemless.loopengine.LoudnessResult(l.integratedLufs, l.truePeakDb, l.samplePeakDb, 0, 0, 0.0)))
                } ?: "Not measured yet"
            }
            InfoRow("Loudness", loud ?: "…")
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
        Header("Seamless repeat")
        GroupCard {
            Row(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Mark as unloopable", style = MaterialTheme.typography.bodyLarge)
                    Text(if (t.unloopable) "Always plays to its end; the queue then continues" else "Can repeat seamlessly",
                        style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
                androidx.compose.material3.Switch(checked = t.unloopable, onCheckedChange = { v -> c.playback.loops.setUnloopable(t.id, v) })
            }
            Separator(startPadding = 16.dp)
            com.seemless.app.ui.portable.ExportTransitionsButton(com.seemless.app.portable.ExportScope.Tracks(listOf(t.id), t.title), "Export this song's transition",
                Modifier.padding(start = 8.dp))
            Separator(startPadding = 16.dp)
            val st = loop?.status ?: AnalysisStatus.NOT_ANALYZED
            InfoRow("Analysis", st.label); Separator(startPadding = 16.dp)
            loop?.analysis?.let { a ->
                a.analyzedAt?.let { InfoRow("Analysed", DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it))); Separator(startPadding = 16.dp) }
                a.introTempoBpm?.let { InfoRow("Tempo at the start", "%.1f BPM".format(it)); Separator(startPadding = 16.dp) }
                a.tempoBpm?.let { InfoRow("Tempo at the end", "%.1f BPM".format(it)); Separator(startPadding = 16.dp) }
                if (a.introKey != null || a.endingKey != null) { InfoRow("Key (start / end)", "${a.introKey ?: "unclear"} / ${a.endingKey ?: "unclear"}"); Separator(startPadding = 16.dp) }
                if (a.isFullSong && a.sampleRate != null) {
                    a.introStartFrame?.let { InfoRow("First sound", formatPrecise(it * 1000 / a.sampleRate)); Separator(startPadding = 16.dp) }
                    a.contentEndFrame?.let { InfoRow("Last sound", formatPrecise(it * 1000 / a.sampleRate)); Separator(startPadding = 16.dp) }
                    a.fadeOutStartFrame?.let { InfoRow("Fade-out from", formatPrecise(it * 1000 / a.sampleRate)); Separator(startPadding = 16.dp) }
                }
                a.analysisMillis?.let { InfoRow("Analysis time", "${it} ms"); Separator(startPadding = 16.dp) }
                a.message?.let { InfoRow("Note", it); Separator(startPadding = 16.dp) }
            }
            InfoRow("Transitions found", "${loop?.candidates?.size ?: 0}"); Separator(startPadding = 16.dp)
            val sel = loop?.selection
            InfoRow("Saved transition", sel?.let {
                if (it.selectionType == "PLAIN_REPEAT") "Plain repeat (your choice)"
                else "end ${formatPrecise(it.outStartMs)} → intro ${formatPrecise(it.inStartMs)}, ${it.crossfadeMs} ms (${if (it.selectionType == "MANUAL") "made by hand" else "chosen"}${if (!it.valid) ", invalid" else ""})"
            } ?: "None")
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
