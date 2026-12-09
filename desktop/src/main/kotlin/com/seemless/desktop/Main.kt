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
        var mini by remember { mutableStateOf(false) }
        var section by remember { mutableStateOf(Section.HOME) }
        val st by services.player.state.collectAsState()
        val dark = remember { services.db.setting("theme") != "light" }
        val state = rememberWindowState(size = DpSize(1280.dp, 820.dp))
        fun quit() { services.close(); exitApplication() }
        // Linux: MPRIS (desktop media controls, media keys, lock screen); raising shows the window
        val mpris = remember {
            val artDir = File(services.dataDir, "mpris-art").apply { mkdirs() }
            com.seemless.desktop.service.Mpris.start(services.player.mprisTarget(
                onRaise = { java.awt.EventQueue.invokeLater { visible = true; mini = false } },
                onQuit = { java.awt.EventQueue.invokeLater { quit() } },
                // the cover as a small file the desktop can show (embedded art is written once per song)
                artUrl = { t ->
                    val f = File(artDir, "${t.id}-${t.modified}.img")
                    if (!f.isFile) services.library.artwork(t)?.let { runCatching { f.writeBytes(it.data) } }
                    f.takeIf { it.isFile }?.toURI()?.toString()
                },
            ))
        }
        LaunchedEffect(st.current?.id, st.playing) { mpris?.update() }
        // Windows: media keys also work in the background
        remember { com.seemless.desktop.service.WindowsMediaKeys.start({ services.player.toggle() }, { services.player.userNext() }, { services.player.previous() }, { services.player.pause() }) }
        androidx.compose.runtime.DisposableEffect(Unit) { onDispose { mpris?.close() } }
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
                Item("Show Seemless", onClick = { visible = true; mini = false })
                Item(if (mini) "Close mini player" else "Mini player", onClick = { mini = !mini; if (mini) visible = false else visible = true })
                Item("Quit", onClick = { quit() })
            },
        )
        if (mini) Window(
            onCloseRequest = { mini = false; visible = true }, title = "Seemless", undecorated = false, resizable = false, alwaysOnTop = true,
            state = rememberWindowState(size = DpSize(460.dp, 110.dp)), icon = painterResource("seemless.png"),
        ) { com.seemless.desktop.ui.MiniPlayer(services, dark) { mini = false; visible = true } }
        // what closing the main window does is a setting: keep playing in the tray (always or only while music
        // plays) or quit
        Window(
            onCloseRequest = {
                when (services.db.setting("closeAction") ?: "tray-when-playing") {
                    "tray" -> visible = false
                    "quit" -> quit()
                    else -> if (services.engine.isPlaying) visible = false else quit()
                }
            }, visible = visible, state = state, title = "Seemless",
            icon = painterResource("seemless.png"),
            onKeyEvent = { e ->
                if (e.type != KeyEventType.KeyDown) false else when {
                    e.key == Key.Spacebar && !e.isCtrlPressed -> { services.player.toggle(); true }
                    e.isCtrlPressed && e.key == Key.DirectionRight -> { services.player.userNext(); true }
                    e.isCtrlPressed && e.key == Key.DirectionLeft -> { services.player.previous(); true }
                    e.isCtrlPressed && e.key == Key.L -> { section = Section.NOW_PLAYING; true }
                    e.isCtrlPressed && e.key == Key.F -> { section = Section.SONGS; true }
                    e.isCtrlPressed && e.key == Key.M -> { mini = true; visible = false; true }
                    e.key == Key.MediaPlayPause -> { services.player.toggle(); true }
                    e.key == Key.MediaNext -> { services.player.userNext(); true }
                    e.key == Key.MediaPrevious -> { services.player.previous(); true }
                    else -> false
                }
            },
        ) {
            SeemlessApp(services, dark, section) { section = it }
        }
    }
}
