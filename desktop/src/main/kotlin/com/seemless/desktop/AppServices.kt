package com.seemless.desktop

import com.seemless.desktop.audio.AudioSink
import com.seemless.desktop.audio.DesktopEngine
import com.seemless.desktop.audio.JavaSoundSink
import com.seemless.desktop.data.Database
import com.seemless.desktop.service.CredentialStore
import com.seemless.desktop.service.History
import com.seemless.desktop.service.Library
import com.seemless.desktop.service.Player
import com.seemless.desktop.service.Portability
import com.seemless.desktop.service.Scrobbles
import com.seemless.desktop.service.Loops
import java.io.File

/** Where Seemless keeps its data: %APPDATA%\Seemless on Windows, $XDG_DATA_HOME/seemless on Linux (Flatpak: inside the sandbox's data dir). */
object Paths {
    fun dataDir(): File {
        System.getenv("SEEMLESS_DATA_DIR")?.let { return File(it) }
        val os = System.getProperty("os.name").lowercase()
        return if (os.contains("win")) File(System.getenv("APPDATA") ?: System.getProperty("user.home"), "Seemless")
        else File(System.getenv("XDG_DATA_HOME") ?: (System.getProperty("user.home") + "/.local/share"), "seemless")
    }
}

/** All desktop services (one per process). */
class AppServices(dataDir: File = Paths.dataDir(), sink: AudioSink = JavaSoundSink(), lastFmBase: String = "https://ws.audioscrobbler.com/2.0/", lbBase: String = "https://api.listenbrainz.org") : AutoCloseable {
    val dataDir = dataDir.apply { mkdirs() }
    val db = Database(File(dataDir, "seemless.db"))
    val library = Library(db)
    val loops = Loops(db).also { l -> library.onScanned = { l.refreshGainInfo() } }
    val scrobbles = Scrobbles(db, CredentialStore(File(dataDir, "credentials")), lastFmBase, lbBase)
    val metadata = com.seemless.desktop.service.Metadata(db, this.dataDir, scrobbles.credentials)
    val history = History(db, scrobbles)
    val engine = DesktopEngine(sink)
    val autoMix = com.seemless.desktop.service.AutoMix(db)
    val player = Player(db, engine, loops, history, autoMix)
    val equalizer = com.seemless.desktop.service.Equalizer(db, engine)
    val portability = Portability(db, loops)

    override fun close() {
        runCatching { player.stop() }
        engine.release()
        loops.shutdown()
        autoMix.shutdown()
        scrobbles.shutdown()
        db.close()
    }
}
