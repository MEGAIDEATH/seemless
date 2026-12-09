package com.seemless.app.ui.settings

import androidx.core.net.toUri
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import com.seemless.app.data.prefs.CrossfadeMode
import com.seemless.app.data.prefs.MixMode
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.seemless.app.BuildConfig
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.data.prefs.ThemeMode
import com.seemless.app.library.LibraryScanState
import com.seemless.app.ui.components.GroupCard
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.theme.AccentPresets
import com.seemless.app.ui.theme.Contrast
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.core.scan.ScanPerformanceMode
import com.seemless.core.shuffle.ShuffleMode
import kotlinx.coroutines.launch

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(onBack: () -> Unit, onEqualizer: () -> Unit = {}, onDuplicates: () -> Unit = {}) {
    val c = LocalContainer.current
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val s by c.settings.settings.collectAsState(initial = AppSettings())
    val libState by c.library.state.collectAsState()
    val colors = LocalSeemlessColors.current
    var customColor by remember { mutableStateOf(false) }
    var onlineConsent by remember { mutableStateOf(false) }
    var confirmClear by remember { mutableStateOf(false) }
    var clearArchives by remember { mutableStateOf(false) }
    var portMessage by remember { mutableStateOf<String?>(null) }
    var importArchive by remember { mutableStateOf<com.seemless.core.portable.LoopArchive.Archive?>(null) }
    val exportAll = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri: Uri? ->
        if (uri != null) scope.launch {
            portMessage = runCatching { c.portability.export(com.seemless.app.portable.ExportScope.All, uri) }
                .fold({ "Exported $it songs." }, { "Export failed: ${it.message}" })
        }
    }
    val importPick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) scope.launch {
            runCatching { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { c.portability.read(uri) } }
                .onSuccess { importArchive = it }.onFailure { portMessage = it.message ?: "This file could not be read." }
        }
    }
    fun update(f: (AppSettings) -> AppSettings) { scope.launch { c.settings.update(f) } }
    val pickFolder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri: Uri? ->
        if (uri != null) {
            ctx.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            scope.launch { c.settings.update { it.copy(libraryFolders = it.libraryFolders + uri.toString()) }; c.library.scan() }
        }
    }
    BackHandler(onBack = onBack)

    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState())) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            Text("Settings", style = MaterialTheme.typography.headlineSmall)
        }

        Section("General")
        GroupCard {
            ChoiceRow("Open Seemless on", com.seemless.app.data.prefs.LaunchPage.entries, s.launchPage, { it.label }) { v -> update { it.copy(launchPage = v) } }
        }

        Section("Appearance")
        GroupCard {
            Column(Modifier.padding(16.dp)) {
                Text("Theme", style = MaterialTheme.typography.bodyLarge)
                Spacer(Modifier.height(8.dp))
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    ThemeMode.entries.forEachIndexed { i, m ->
                        SegmentedButton(selected = s.themeMode == m, onClick = { update { it.copy(themeMode = m) } }, shape = SegmentedButtonDefaults.itemShape(i, ThemeMode.entries.size)) {
                            Text(m.name.lowercase().replaceFirstChar { it.uppercase() })
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                Text("Colour theme", style = MaterialTheme.typography.bodyLarge)
                Text(if (s.appTheme == com.seemless.app.data.prefs.AppTheme.CLASSIC) "Classic follows the light/dark choice above" else "${s.appTheme.label} has its own colours", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Spacer(Modifier.height(8.dp))
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    com.seemless.app.data.prefs.AppTheme.entries.forEach { t ->
                        androidx.compose.material3.FilterChip(selected = s.appTheme == t, onClick = { update { it.copy(appTheme = t) } }, label = { Text(t.label, maxLines = 1) })
                    }
                }
                if (s.appTheme == com.seemless.app.data.prefs.AppTheme.CUSTOM) {
                    Spacer(Modifier.height(8.dp))
                    Text("Custom background", style = MaterialTheme.typography.bodyMedium)
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        listOf(0xFF141A22, 0xFF1E1A16, 0xFF0F1A14, 0xFF1A1020, 0xFF22161A, 0xFFF4F1EA, 0xFFEAF1F4, 0xFFF1EAF4).map { it.toInt() }.forEach { argb ->
                            Swatch(Color(argb), s.customBackground == argb) { update { it.copy(customBackground = argb) } }
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                Text("Accent colour", style = MaterialTheme.typography.bodyLarge)
                Spacer(Modifier.height(8.dp))
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    AccentPresets.forEach { argb -> Swatch(Color(argb), s.accentColor == argb) { update { it.copy(accentColor = argb) } } }
                    Box(
                        Modifier.size(36.dp).clip(CircleShape).border(1.dp, colors.separator, CircleShape).clickable { customColor = true }
                            .semantics { contentDescription = "Custom colour" },
                        contentAlignment = Alignment.Center,
                    ) { Icon(Icons.Filled.Add, null) }
                }
            }
            Separator(startPadding = 16.dp)
            ToggleRow("Colours from album art", "Tint the Now Playing screen with the artwork's colours", s.artworkColors) { v -> update { it.copy(artworkColors = v) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Accent from the playing song", "The accent follows the artwork's main colour (analysed on the phone); otherwise the colour chosen above", s.accentFromArtwork) { v -> update { it.copy(accentFromArtwork = v) } }
        }

        Section("Library")
        GroupCard {
            ToggleRow("All music on this device", "Uses Android's media index (needs the music permission)", s.useMediaStore) { v -> update { it.copy(useMediaStore = v) } }
            Separator(startPadding = 16.dp)
            Column(Modifier.padding(16.dp)) {
                Text("Music folders", style = MaterialTheme.typography.bodyLarge)
                Text("Add folders to include music outside Android's media index and to read .lrc/.txt lyrics files.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                s.libraryFolders.forEach { f ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(f.toUri().lastPathSegment?.substringAfter(':')?.ifEmpty { "Storage root" } ?: f, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        IconButton(onClick = {
                            runCatching { ctx.contentResolver.releasePersistableUriPermission(f.toUri(), Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                            update { it.copy(libraryFolders = it.libraryFolders - f) }
                        }) { Icon(Icons.Filled.Close, "Remove folder") }
                    }
                }
                TextButton(onClick = { pickFolder.launch(null) }) { Text("Add folder…") }
            }
            Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().clickable(onClick = onDuplicates).padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Find duplicates", style = MaterialTheme.typography.bodyLarge)
                    Text("Identical files and the same song in different formats (nothing is deleted)", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
            }
            Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().clickable { scope.launch { c.library.scan() } }.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Rescan library", style = MaterialTheme.typography.bodyLarge)
                    Text(
                        when (val st = libState) {
                            is LibraryScanState.Scanning -> "Scanning… ${st.processed} of ${st.found}"
                            is LibraryScanState.Done -> "${st.total} songs · ${st.added} new · ${st.updated} updated · ${st.removed} missing · ${st.reconnected} moved" + if (st.unplayable > 0) " · ${st.unplayable} not playable" else ""
                            LibraryScanState.NoPermission -> "No access to music yet"
                            is LibraryScanState.Error -> "Last scan failed: ${st.message}"
                            LibraryScanState.Idle -> "Finds new, changed, moved and deleted files"
                        },
                        style = MaterialTheme.typography.bodySmall, color = colors.secondaryText,
                    )
                }
            }
        }

        Section("Smart Loop")
        GroupCard {
            ToggleRow("Play the intro first", "Let the song develop once before it starts looping", s.playIntroOnce) { v -> update { it.copy(playIntroOnce = v) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Use the best detected loop", "When you haven't chosen a loop, use the top recommendation", s.useDetectedLoopByDefault) { v -> update { it.copy(useDetectedLoopByDefault = v) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Automatic loop detection", if (s.analyzeOnDemand) "Finds a loop the first time a song plays with Smart Loop on" else "Off: only loops already found or saved are used; nothing is deleted", s.analyzeOnDemand) { v -> update { it.copy(analyzeOnDemand = v) } }
            Separator(startPadding = 16.dp)
            ChoiceRow("Transition crossfade", CrossfadeMode.entries, s.crossfadeMode, { it.label }) { v -> update { it.copy(crossfadeMode = v) } }
            Text("Smart Loop only uses loops that repeat at least 70 % of a song, so the song keeps its shape: the intro plays once, the long loop repeats, and when looping stops the outro plays.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(16.dp))
        }

        Section("AutoMix")
        GroupCard {
            ToggleRow("AutoMix", if (s.autoMixEnabled) "Blends one song into the next on the beat" else "Off: songs follow each other as they are (gapless)", s.autoMixEnabled) { v -> update { it.copy(autoMixEnabled = v) } }
            if (s.autoMixEnabled) {
                Separator(startPadding = 16.dp)
                ChoiceRow("Transition", MixMode.entries, s.autoMixMode, { it.label }) { v -> update { it.copy(autoMixMode = v) } }
                if (s.autoMixMode != MixMode.NONE) {
                    Separator(startPadding = 16.dp)
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                        Text("Crossfade length: ${s.autoMixCrossfadeSec} s", style = MaterialTheme.typography.bodyLarge)
                        Text("Used when the songs can't be beat-matched", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                        androidx.compose.material3.Slider(
                            value = s.autoMixCrossfadeSec.toFloat(), valueRange = 1f..12f, steps = 10,
                            onValueChange = { v -> update { it.copy(autoMixCrossfadeSec = v.toInt()) } },
                            modifier = Modifier.semantics { contentDescription = "Crossfade length" },
                        )
                    }
                }
            }
            Text("AutoMix measures tempo, beats, key and song sections on the phone. Mixes start on a phrase in the outgoing song's outro; its tempo is adjusted by up to 6 % (pitch unchanged) so the beats line up. Songs of one album played in order stay gapless, and songs without a steady beat or too far apart in tempo get a crossfade. Smart Loop is separate: AutoMix only acts between songs.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(16.dp))
        }

        Section("Loop library scanning")
        GroupCard {
            ChoiceRow("Scanning speed", ScanPerformanceMode.entries, s.scan.mode, {
                when (it) { ScanPerformanceMode.BALANCED -> "Balanced"; ScanPerformanceMode.BATTERY_SAVER -> "Battery-conscious"; ScanPerformanceMode.FAST_WHEN_CHARGING -> "Faster while charging" }
            }) { v -> update { it.copy(scan = it.scan.copy(mode = v)) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Only while charging", "Large scans wait until the phone is plugged in", s.scan.onlyWhileCharging) { v -> update { it.copy(scan = it.scan.copy(onlyWhileCharging = v)) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Pause analysis during playback", "Otherwise analysis continues slowly in the background while music plays", s.scan.pauseDuringPlayback) { v -> update { it.copy(scan = it.scan.copy(pauseDuringPlayback = v)) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Allow background analysis", "Continue scanning when Seemless is not on screen", s.scan.allowBackground) { v -> update { it.copy(scan = it.scan.copy(allowBackground = v)) } }
            Text("Scanning always stops when Battery Saver is on or the battery is below 15% and not charging.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(16.dp))
        }

        Section("Shuffle")
        GroupCard {
            ChoiceRow("Shuffle type", ShuffleMode.entries, s.shuffle.mode, { if (it == ShuffleMode.STANDARD) "Standard random" else "Smart" }) { v -> update { it.copy(shuffle = it.shuffle.copy(mode = v)) } }
            if (s.shuffle.mode == ShuffleMode.SMART) {
                Separator(startPadding = 16.dp)
                ToggleRow("Move most skipped tracks toward the end", "Often-skipped songs tend to play later — never excluded", s.shuffle.skipAware) { v -> update { it.copy(shuffle = it.shuffle.copy(skipAware = v)) } }
                if (s.shuffle.skipAware) SliderRow("Skip bias strength", s.shuffle.skipBiasStrength) { v -> update { it.copy(shuffle = it.shuffle.copy(skipBiasStrength = v)) } }
                Separator(startPadding = 16.dp)
                SliderRow("Artist and album variety", s.shuffle.diversityStrength) { v -> update { it.copy(shuffle = it.shuffle.copy(diversityStrength = v)) } }
                Separator(startPadding = 16.dp)
                ToggleRow("Play recently heard songs later", "Songs played in the last 24 hours get lower priority", s.shuffle.deprioritizeRecent) { v -> update { it.copy(shuffle = it.shuffle.copy(deprioritizeRecent = v)) } }
            }
        }

        Section("Listening history")
        GroupCard {
            ToggleRow("Learn my listening habits", "Stored only on this device; used for time-of-day picks", s.historyEnabled) { v -> update { it.copy(historyEnabled = v) } }
            Separator(startPadding = 16.dp)
            TextButton(onClick = { confirmClear = true }, modifier = Modifier.padding(start = 8.dp)) { Text("Clear listening history") }
            TextButton(onClick = { scope.launch { c.listening.resetSkips(null) } }, modifier = Modifier.padding(start = 8.dp)) { Text("Reset all skip counts") }
        }

        Section("Artwork")
        GroupCard {
            ToggleRow("Find missing artwork online", "Searches MusicBrainz / Cover Art Archive by album and artist name", s.onlineArtwork) { v ->
                if (v) onlineConsent = true else update { it.copy(onlineArtwork = false) }
            }
            Separator(startPadding = 16.dp)
            TextButton(onClick = { scope.launch { c.artwork.clearOnlineCache() } }, modifier = Modifier.padding(start = 8.dp)) { Text("Remove downloaded artwork") }
        }

        Section("Playback")
        GroupCard {
            ToggleRow("Restore queue on launch", "Continue where you left off", s.restoreQueue) { v -> update { it.copy(restoreQueue = v) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Visualizer", "Draws the playing audio on Now Playing (no microphone; only while it is on screen)", s.visualizer) { v -> update { it.copy(visualizer = v) } }
            if (s.visualizer) {
                Separator(startPadding = 16.dp)
                ChoiceRow("Visualizer style", com.seemless.app.data.prefs.VisualizerStyle.entries, s.visualizerStyle, { it.label }) { v -> update { it.copy(visualizerStyle = v) } }
            }
            Separator(startPadding = 16.dp)
            ToggleRow("Gapless playback", "The next song starts with no silence in between (live and continuous albums)", s.gapless) { v -> update { it.copy(gapless = v) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Show audio quality", "Format, bit depth and sample rate under the song title", s.showQualityBadge) { v -> update { it.copy(showQualityBadge = v) } }
            Separator(startPadding = 16.dp)
            ToggleRow("Volume normalization", "Plays every song at a similar loudness (EBU R128, no compression; files are never changed)", s.normalizationEnabled) { v ->
                update { it.copy(normalizationEnabled = v) }
            }
            Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().clickable(onClick = onEqualizer).padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Equalizer", style = MaterialTheme.typography.bodyLarge)
                    Text(if (s.eqEnabled) "On" else "Off", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
            }
            if (s.normalizationEnabled) {
                Separator(startPadding = 16.dp)
                ChoiceRow("Target loudness", com.seemless.loopengine.LoudnessNormalization.TARGETS, s.normalizationTargetLufs, { "%.0f LUFS".format(it) + if (it == -18.0) " (recommended)" else "" }) { v ->
                    update { it.copy(normalizationTargetLufs = v) }
                }
                Separator(startPadding = 16.dp)
                ChoiceRow("Level by", com.seemless.loopengine.GainMode.entries, s.normalizationMode, { it.label + if (it == com.seemless.loopengine.GainMode.ALBUM) " (keeps an album's song-to-song levels)" else "" }) { v ->
                    update { it.copy(normalizationMode = v) }
                }
                Separator(startPadding = 16.dp)
                ToggleRow("Use ReplayGain tags", "When a file has them; otherwise Seemless measures the song once", s.useReplayGain) { v -> update { it.copy(useReplayGain = v) } }
            }
        }

        Section("Loops")
        GroupCard {
            TextButton(onClick = { exportAll.launch("Seemless loops ${java.time.LocalDate.now()}.zip") }, modifier = Modifier.padding(start = 8.dp)) { Text("Export all loops") }
            TextButton(onClick = { importPick.launch(arrayOf("application/zip", "application/octet-stream", "*/*")) }, modifier = Modifier.padding(start = 8.dp)) { Text("Import loops") }
            portMessage?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
        }

        Section("Scrobbling")
        ScrobbleSettings(s, update = { f -> update(f) })

        Section("About")
        GroupCard {
            Column(Modifier.padding(16.dp)) {
                Text("Seemless ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.bodyLarge)
                Text("Your music, loops and listening history stay on this device. Nothing is uploaded. Network access happens only for the optional artwork lookup and for the scrobbling services you connect above.",
                    style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
            }
        }
        Spacer(Modifier.height(140.dp))
    }

    if (customColor) ColorPickerDialog(Color(s.accentColor), onDismiss = { customColor = false }) { col ->
        customColor = false
        update { it.copy(accentColor = col.toArgb()) }
    }
    if (onlineConsent) AlertDialog(
        onDismissRequest = { onlineConsent = false },
        title = { Text("Find artwork online?") },
        text = {
            Text("When a song has no embedded artwork and you open it, Seemless sends its album and artist names to MusicBrainz and downloads the matching cover from the Cover Art Archive. Audio files and listening history are never sent. Each album is looked up once; results are cached on this device.")
        },
        confirmButton = { TextButton(onClick = { onlineConsent = false; update { it.copy(onlineArtwork = true) } }) { Text("Allow") } },
        dismissButton = { TextButton(onClick = { onlineConsent = false }) { Text("Not now") } },
    )
    if (confirmClear) AlertDialog(
        onDismissRequest = { confirmClear = false },
        title = { Text("Clear listening history?") },
        text = {
            Column {
                Text("Every recorded listen is deleted. Daily, weekly and monthly recaps are calculated from them and disappear too; time-of-day picks start learning again. Skip counts are kept unless you reset them separately.")
                Text("Archived yearly recaps and unlocked achievements are kept unless you also delete them:", modifier = Modifier.padding(top = 8.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    androidx.compose.material3.Checkbox(checked = clearArchives, onCheckedChange = { clearArchives = it })
                    Text("Also delete yearly recaps and achievements")
                }
            }
        },
        confirmButton = { TextButton(onClick = { confirmClear = false; val all = clearArchives; scope.launch { c.listening.clearHistory(alsoArchives = all) } }) { Text("Clear") } },
        dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Cancel") } },
    )
    importArchive?.let { a -> ImportDialog(a, onDone = { msg -> importArchive = null; portMessage = msg }) }
}

@Composable
private fun Section(title: String) {
    Text(title.uppercase(), style = MaterialTheme.typography.labelMedium, color = LocalSeemlessColors.current.secondaryText, modifier = Modifier.padding(start = 32.dp, top = 20.dp, bottom = 4.dp))
}

@Composable
private fun ToggleRow(title: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { onChange(!checked) }.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText)
        }
        Spacer(Modifier.width(12.dp))
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

@Composable
private fun <T> ChoiceRow(title: String, options: List<T>, selected: T, label: (T) -> String, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().clickable { open = true }.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        Text(label(selected), style = MaterialTheme.typography.bodyLarge, color = LocalSeemlessColors.current.secondaryText)
    }
    if (open) AlertDialog(
        onDismissRequest = { open = false }, title = { Text(title) },
        text = {
            Column {
                options.forEach { o ->
                    Row(Modifier.fillMaxWidth().clickable { onSelect(o); open = false }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(label(o), Modifier.weight(1f))
                        if (o == selected) Icon(Icons.Filled.Check, "Selected", tint = LocalSeemlessColors.current.accentText)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { open = false }) { Text("Close") } },
    )
}

@Composable
private fun SliderRow(title: String, value: Float, onChange: (Float) -> Unit) {
    var v by remember(value) { mutableFloatStateOf(value) }
    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row { Text(title, Modifier.weight(1f)); Text("${(v * 100).toInt()}%", color = LocalSeemlessColors.current.secondaryText) }
        Slider(value = v, onValueChange = { v = it }, onValueChangeFinished = { onChange(v) })
    }
}

@Composable
private fun Swatch(color: Color, selected: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(36.dp).clip(CircleShape).background(color).clickable(onClick = onClick)
            .border(if (selected) 3.dp else 0.dp, if (selected) MaterialTheme.colorScheme.onBackground else Color.Transparent, CircleShape)
            .semantics { contentDescription = if (selected) "Selected accent colour" else "Accent colour" },
        contentAlignment = Alignment.Center,
    ) { if (selected) Icon(Icons.Filled.Check, null, tint = Contrast.onColor(color), modifier = Modifier.size(18.dp)) }
}

@Composable
private fun ColorPickerDialog(initial: Color, onDismiss: () -> Unit, onPick: (Color) -> Unit) {
    val hsv = remember { FloatArray(3).also { android.graphics.Color.colorToHSV(initial.toArgb(), it) } }
    var h by remember { mutableFloatStateOf(hsv[0]) }
    var sat by remember { mutableFloatStateOf(hsv[1]) }
    var v by remember { mutableFloatStateOf(hsv[2]) }
    val color = Color(android.graphics.Color.HSVToColor(floatArrayOf(h, sat, v)))
    val bgLight = Contrast.ratio(color, Color.White)
    val bgDark = Contrast.ratio(color, Color.Black)
    AlertDialog(
        onDismissRequest = onDismiss, title = { Text("Custom colour") },
        text = {
            Column {
                Box(Modifier.fillMaxWidth().height(56.dp).clip(RoundedCornerShape(12.dp)).background(color), contentAlignment = Alignment.Center) {
                    Text("Aa  Seemless", color = Contrast.onColor(color))
                }
                Text("Hue"); Slider(h, { h = it }, valueRange = 0f..360f)
                Text("Saturation"); Slider(sat, { sat = it })
                Text("Brightness"); Slider(v, { v = it })
                Text(
                    "Contrast: ${"%.1f".format(bgLight)}:1 on light, ${"%.1f".format(bgDark)}:1 on dark. Seemless adjusts text that uses the accent automatically so it stays readable.",
                    style = MaterialTheme.typography.bodySmall, color = LocalSeemlessColors.current.secondaryText,
                )
            }
        },
        confirmButton = { TextButton(onClick = { onPick(color) }) { Text("Use colour") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}


@Composable
private fun ScrobbleSettings(s: AppSettings, update: ((AppSettings) -> AppSettings) -> Unit) {
    val c = LocalContainer.current
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val colors = LocalSeemlessColors.current
    val acc by c.scrobbles.accounts.collectAsState()
    var lbToken by remember { mutableStateOf("") }
    var apiKey by remember { mutableStateOf("") }
    var apiSecret by remember { mutableStateOf("") }
    val lfPending by remember { c.db.scrobbles().observePending("LASTFM") }.collectAsState(initial = 0)
    val lbPending by remember { c.db.scrobbles().observePending("LISTENBRAINZ") }.collectAsState(initial = 0)
    GroupCard {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Last.fm", style = MaterialTheme.typography.titleSmall)
            when {
                acc.lastFmUser != null -> {
                    ToggleRow("Scrobble to Last.fm as ${acc.lastFmUser}", if (lfPending > 0) "$lfPending waiting to be sent" else null, s.lastFmEnabled) { v -> update { it.copy(lastFmEnabled = v) } }
                    TextButton(onClick = { scope.launch { c.scrobbles.disconnect(com.seemless.core.scrobble.ScrobbleService.LASTFM) } }) { Text("Disconnect and remove the session") }
                }
                !acc.lastFmAvailable -> {
                    Text("This build has no Last.fm API key. Create one at last.fm/api/account/create and enter it here (stored encrypted on this device).", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                    androidx.compose.material3.OutlinedTextField(apiKey, { apiKey = it }, label = { Text("API key") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    androidx.compose.material3.OutlinedTextField(apiSecret, { apiSecret = it }, label = { Text("Shared secret") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    TextButton(onClick = { c.scrobbles.setLastFmApiKey(apiKey, apiSecret) }, enabled = apiKey.isNotBlank() && apiSecret.isNotBlank()) { Text("Save key") }
                }
                acc.lastFmPendingAuth -> {
                    Text("Approve Seemless on the Last.fm page, then come back.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                    TextButton(onClick = { scope.launch { c.scrobbles.completeLastFmAuth() } }) { Text("I have approved it — finish connecting") }
                }
                else -> TextButton(onClick = {
                    scope.launch {
                        c.scrobbles.startLastFmAuth().onSuccess { url -> ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                    }
                }) { Text("Connect Last.fm") }
            }
            Separator(startPadding = 0.dp)
            Text("ListenBrainz", style = MaterialTheme.typography.titleSmall)
            if (acc.listenBrainzUser != null) {
                ToggleRow("Submit listens as ${acc.listenBrainzUser}", if (lbPending > 0) "$lbPending waiting to be sent" else null, s.listenBrainzEnabled) { v -> update { it.copy(listenBrainzEnabled = v) } }
                TextButton(onClick = { scope.launch { c.scrobbles.disconnect(com.seemless.core.scrobble.ScrobbleService.LISTENBRAINZ) } }) { Text("Disconnect and remove the token") }
            } else {
                androidx.compose.material3.OutlinedTextField(lbToken, { lbToken = it }, label = { Text("User token (listenbrainz.org/settings)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                TextButton(onClick = { scope.launch { c.scrobbles.connectListenBrainz(lbToken).onSuccess { lbToken = "" } } }, enabled = lbToken.isNotBlank()) { Text("Connect ListenBrainz") }
            }
            acc.lastError?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error) }
            Text("Off until you connect a service. Only songs longer than 30 s that you heard for half their length (or 4 minutes) are sent: title, artist, album and the time. Listens made offline are sent later. Music files and lyrics are never sent.",
                style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
        }
    }
}

/** Shows what an import will do before anything is changed. */
@Composable
private fun ImportDialog(archive: com.seemless.core.portable.LoopArchive.Archive, onDone: (String) -> Unit) {
    val c = LocalContainer.current
    val scope = rememberCoroutineScope()
    val colors = LocalSeemlessColors.current
    var replaceManual by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    val plan by androidx.compose.runtime.produceState<com.seemless.core.portable.ImportPlan?>(null, replaceManual) { value = c.portability.plan(archive, replaceManual) }
    AlertDialog(
        onDismissRequest = { if (!busy) onDone("Import cancelled.") },
        title = { Text("Import loops") },
        text = {
            val p = plan
            if (p == null) Text("Matching ${archive.entries.size} songs with your library…")
            else Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                Text("From Seemless ${archive.appVersion} on ${archive.platform}, ${archive.entries.size} songs.", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Text("Will import: ${p.count(com.seemless.core.portable.ImportAction.APPLY)}")
                Text("Already saved: ${p.count(com.seemless.core.portable.ImportAction.ALREADY_PRESENT)}")
                Text("Kept (your manual loop): ${p.count(com.seemless.core.portable.ImportAction.CONFLICT_MANUAL)}")
                Text("Not in this library: ${p.count(com.seemless.core.portable.ImportAction.UNMATCHED)}")
                Text("Not valid for the file here: ${p.count(com.seemless.core.portable.ImportAction.INVALID)}")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    androidx.compose.material3.Checkbox(checked = replaceManual, onCheckedChange = { replaceManual = it })
                    Text("Replace my manual loops", style = MaterialTheme.typography.bodySmall)
                }
                p.items.forEach { i ->
                    Text("${i.entry.metadata.title} — ${i.entry.metadata.artist ?: "?"}: ${i.action.name.lowercase().replace('_', ' ')} (${i.note})",
                        style = MaterialTheme.typography.bodySmall, color = if (i.action == com.seemless.core.portable.ImportAction.APPLY) MaterialTheme.colorScheme.onSurface else colors.secondaryText)
                }
            }
        },
        confirmButton = {
            TextButton(enabled = plan != null && !busy, onClick = {
                busy = true
                scope.launch {
                    val r = c.portability.apply(plan!!)
                    onDone("Imported ${r.applied} loops" + (if (r.unloopableChanged > 0) ", ${r.unloopableChanged} unloopable flags" else "") +
                        (if (r.failedAudioCheck > 0) "; ${r.failedAudioCheck} skipped because the audio did not match" else "") + ".")
                }
            }) { Text("Import") }
        },
        dismissButton = { TextButton(enabled = !busy, onClick = { onDone("Import cancelled.") }) { Text("Cancel") } },
    )
}
