package com.seemless.app.ui.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.eq.EqualizerController
import com.seemless.app.eq.OutputKind
import com.seemless.app.ui.components.GroupCard
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.Separator
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.loopengine.EqProfile
import com.seemless.loopengine.GraphicEqualizer
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** Graphic equalizer: presets, ten bands, preamp, clipping protection, per-output settings. */
@Composable
fun EqualizerScreen(onBack: () -> Unit) {
    BackHandler(onBack = onBack)
    val c = LocalContainer.current
    val scope = rememberCoroutineScope()
    val s by c.settings.settings.collectAsState(initial = AppSettings())
    val output by c.playback.equalizer.output.collectAsState()
    val colors = LocalSeemlessColors.current
    // the profile being edited: this output's when per-output is on, otherwise the global one
    val editing = EqualizerController.profileFor(s, output)
    var saving by remember { mutableStateOf(false) }
    fun store(p: EqProfile) = scope.launch {
        c.settings.update { st ->
            if (st.eqPerOutput) st.copy(eqOutputJson = EqualizerController.withOutput(st, output, p))
            else st.copy(eqProfileJson = EqualizerController.toJson(p))
        }
    }
    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState()).padding(bottom = 140.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            Text("Equalizer", style = MaterialTheme.typography.headlineSmall)
        }
        GroupCard {
            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Equalizer", style = MaterialTheme.typography.bodyLarge)
                    Text(if (s.eqEnabled) "Applied during playback; files are never changed" else "Off: music plays unmodified", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
                Switch(s.eqEnabled, { v -> scope.launch { c.settings.update { it.copy(eqEnabled = v) } } })
            }
            Separator(startPadding = 16.dp)
            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Different settings per output", style = MaterialTheme.typography.bodyLarge)
                    Text("Now: ${output.label}", style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                }
                Switch(s.eqPerOutput, { v -> scope.launch { c.settings.update { it.copy(eqPerOutput = v) } } })
            }
        }
        Text("Presets", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(start = 20.dp, top = 16.dp))
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (p in EqProfile.PRESETS + EqualizerController.customPresets(s)) {
                FilterChip(editing.name == p.name && editing.gainsDb == p.gainsDb, { store(p) }, { Text(p.name, maxLines = 1, softWrap = false) })
            }
        }
        GroupCard {
            Column(Modifier.padding(16.dp)) {
                GraphicEqualizer.BANDS_HZ.forEachIndexed { i, hz ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(if (hz >= 1000) "${(hz / 1000).toInt()} kHz" else "${hz.toInt()} Hz", Modifier.width(64.dp), style = MaterialTheme.typography.labelMedium)
                        Slider(editing.gainsDb[i].toFloat(), { v ->
                            val g = editing.gainsDb.toMutableList().also { it[i] = (v * 2).roundToInt() / 2.0 }
                            store(editing.copy(name = "Custom", gainsDb = g))
                        }, valueRange = -12f..12f, modifier = Modifier.weight(1f))
                        Text("%+.1f".format(editing.gainsDb[i]), Modifier.width(48.dp), style = MaterialTheme.typography.labelMedium)
                    }
                }
                Spacer(Modifier.height(8.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Preamp", Modifier.width(64.dp), style = MaterialTheme.typography.labelMedium)
                    Slider(editing.preampDb.toFloat(), { v -> store(editing.copy(preampDb = (v * 2).roundToInt() / 2.0)) }, valueRange = -12f..6f, modifier = Modifier.weight(1f))
                    Text("%+.1f".format(editing.preampDb), Modifier.width(48.dp), style = MaterialTheme.typography.labelMedium)
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Clipping protection", style = MaterialTheme.typography.bodyLarge)
                        Text("Lowers the level by the largest boost (now %.1f dB)".format(editing.effectivePreampDb), style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                    }
                    Switch(editing.clippingProtection, { v -> store(editing.copy(clippingProtection = v)) })
                }
                Row {
                    TextButton(onClick = { store(EqProfile.FLAT) }) { Text("Reset to flat") }
                    TextButton(onClick = { saving = true }) { Text("Save as preset") }
                    if (EqualizerController.customPresets(s).any { it.name == editing.name }) TextButton(onClick = {
                        scope.launch { c.settings.update { it.copy(eqCustomJson = EqualizerController.withoutCustom(it, editing.name)) } }
                    }) { Text("Delete preset") }
                }
            }
        }
        if (s.eqPerOutput) Text("Each output keeps its own setting: " + OutputKind.entries.joinToString { it.label }, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText, modifier = Modifier.padding(20.dp))
    }
    if (saving) {
        var name by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { saving = false },
            title = { Text("Save preset") },
            text = { OutlinedTextField(name, { name = it }, singleLine = true, label = { Text("Name") }) },
            confirmButton = {
                TextButton(enabled = name.isNotBlank() && EqProfile.PRESETS.none { it.name.equals(name.trim(), true) }, onClick = {
                    val p = editing.copy(name = name.trim())
                    scope.launch { c.settings.update { it.copy(eqCustomJson = EqualizerController.withCustom(it, p)) } }
                    store(p); saving = false
                }) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { saving = false }) { Text("Cancel") } },
        )
    }
}
