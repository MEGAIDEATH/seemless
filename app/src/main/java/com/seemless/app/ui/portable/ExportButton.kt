package com.seemless.app.ui.portable

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import com.seemless.app.portable.ExportScope
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.theme.LocalSeemlessColors
import kotlinx.coroutines.launch

/** Exports the transitions of an album, a playlist or chosen songs to a file the user picks. */
@Composable
fun ExportTransitionsButton(scope: ExportScope, label: String, modifier: Modifier = Modifier) {
    val c = LocalContainer.current
    val colors = LocalSeemlessColors.current
    val co = rememberCoroutineScope()
    var message by remember { mutableStateOf<String?>(null) }
    val name = when (scope) {
        ExportScope.All -> "Seemless transitions"
        is ExportScope.Album -> "Seemless transitions - ${scope.title}"
        is ExportScope.Playlist -> "Seemless transitions - ${scope.name}"
        is ExportScope.Tracks -> "Seemless transitions - ${scope.label}"
    }.replace(Regex("[^\\p{L}\\p{N} ._-]"), "")
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri: Uri? ->
        if (uri != null) co.launch {
            message = runCatching { c.portability.export(scope, uri) }.fold({ "Exported $it songs." }, { "Export failed: ${it.message}" })
        }
    }
    Column(modifier) {
        TextButton(onClick = { launcher.launch("$name.zip") }) { Text(label) }
        message?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText) }
    }
}
