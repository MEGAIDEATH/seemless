package com.seemless.desktop

import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Tray
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import com.seemless.desktop.ui.Refresh
import com.seemless.desktop.ui.SeemlessApp
import com.seemless.desktop.ui.Section
import kotlinx.coroutines.delay
import java.io.File
import kotlin.system.exitProcess

fun main(args: Array<String>) {
    when (args.firstOrNull()) {
        "--self-test" -> exitProcess(SelfTest(File(args[1]), File(args[2]), args.getOrNull(4)?.toIntOrNull() ?: 1).run())
        "--version" -> { println("Seemless 1.1.0"); return }
    }
    val smokeSeconds = args.indexOf("--smoke-window").takeIf { it >= 0 }?.let { args.getOrNull(it + 1)?.toLongOrNull() }
    val smokeDir = args.indexOf("--smoke-folder").takeIf { it >= 0 }?.let { args.getOrNull(it + 1) }
    val services = AppServices()
    smokeDir?.let { services.db.addFolder(File(it).absolutePath); services.library.scan(); Refresh.bump() }
    application {
        var visible by remember { mutableStateOf(true) }
        var section by remember { mutableStateOf(Section.HOME) }
        val st by services.player.state.collectAsState()
        val dark = remember { services.db.setting("theme") != "light" }
        val state = rememberWindowState(size = DpSize(1280.dp, 820.dp))
        fun quit() { services.close(); exitApplication() }
        if (smokeSeconds != null) LaunchedEffect(Unit) {
            services.db.tracks().firstOrNull()?.let { services.player.play(services.db.tracks(), 0) }
            File(services.dataDir, "smoke-window.txt").writeText("window shown; tracks=${services.db.tracks().size}; output=${services.engine.outputDescription}\n")
            delay(smokeSeconds * 1000)
            File(services.dataDir, "smoke-window.txt").appendText("playing=${services.engine.isPlaying} position=${services.player.positionMs()}ms\n")
            quit()
        }
        Tray(
            icon = painterResource("seemless.png"), tooltip = "Seemless" + (st.current?.let { " — ${it.title}" } ?: ""),
            onAction = { visible = true },
            menu = {
                Item(if (st.playing) "Pause" else "Play", onClick = { services.player.toggle() })
                Item("Next", onClick = { services.player.userNext() })
                Item("Show Seemless", onClick = { visible = true })
                Item("Quit", onClick = { quit() })
            },
        )
        // closing the window while music plays keeps it playing in the background (tray); otherwise quits
        Window(
            onCloseRequest = { if (services.engine.isPlaying) visible = false else quit() }, visible = visible, state = state, title = "Seemless",
            icon = painterResource("seemless.png"),
            onKeyEvent = { e ->
                if (e.type != KeyEventType.KeyDown) false else when {
                    e.key == Key.Spacebar && !e.isCtrlPressed -> { services.player.toggle(); true }
                    e.isCtrlPressed && e.key == Key.DirectionRight -> { services.player.userNext(); true }
                    e.isCtrlPressed && e.key == Key.DirectionLeft -> { services.player.previous(); true }
                    e.isCtrlPressed && e.key == Key.L -> { section = Section.NOW_PLAYING; true }
                    e.isCtrlPressed && e.key == Key.F -> { section = Section.SONGS; true }
                    else -> false
                }
            },
        ) {
            SeemlessApp(services, dark, section) { section = it }
        }
    }
}
