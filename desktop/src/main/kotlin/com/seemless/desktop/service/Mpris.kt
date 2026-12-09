package com.seemless.desktop.service

import org.freedesktop.dbus.DBusPath
import org.freedesktop.dbus.annotations.DBusInterfaceName
import org.freedesktop.dbus.connections.impl.DBusConnection
import org.freedesktop.dbus.connections.impl.DBusConnectionBuilder
import org.freedesktop.dbus.interfaces.DBusInterface
import org.freedesktop.dbus.interfaces.Properties
import org.freedesktop.dbus.types.Variant

/** What MPRIS shows and controls; the desktop player implements it (tests use a fake). */
interface MprisTarget {
    data class Now(val trackId: Long?, val title: String?, val artists: List<String>, val album: String?, val lengthMs: Long, val artUrl: String?, val playing: Boolean, val hasTrack: Boolean)
    fun now(): Now
    fun positionMs(): Long
    fun playPause()
    fun play()
    fun pause()
    fun next()
    fun previous()
    fun seekTo(ms: Long)
    fun raise()
    fun quit()
}

@DBusInterfaceName("org.mpris.MediaPlayer2")
interface MprisRoot : DBusInterface {
    fun Raise()
    fun Quit()
}

@DBusInterfaceName("org.mpris.MediaPlayer2.Player")
interface MprisPlayer : DBusInterface {
    fun Next()
    fun Previous()
    fun Pause()
    fun PlayPause()
    fun Stop()
    fun Play()
    fun Seek(offset: Long)
    fun SetPosition(trackId: DBusPath, position: Long)
    fun OpenUri(uri: String)
}

/**
 * Linux desktop integration (MPRIS 2 on the session bus): the desktop's media controls, media keys
 * and lock screen show the song and control playback. Nothing leaves the computer.
 */
class Mpris private constructor(private val target: MprisTarget, private val conn: DBusConnection, private val busName: String) : MprisRoot, MprisPlayer, Properties {
    companion object {
        const val PATH = "/org/mpris/MediaPlayer2"
        private const val ROOT = "org.mpris.MediaPlayer2"
        private const val PLAYER = "org.mpris.MediaPlayer2.Player"

        /**
         * Starts on Linux with a session bus at a socket path (systemd desktops: /run/user/…/bus);
         * null elsewhere, or when the bus is not reachable or uses an abstract socket.
         */
        fun start(target: MprisTarget, busName: String = "org.mpris.MediaPlayer2.seemless", address: String? = System.getenv("DBUS_SESSION_BUS_ADDRESS")): Mpris? {
            if (!System.getProperty("os.name").lowercase().contains("linux")) return null
            if (address.isNullOrBlank()) return null
            // the transport is found through the service loader of Seemless's own class loader
            val cl = Mpris::class.java.classLoader
            return runCatching {
                val conn = DBusConnectionBuilder.forAddress(address).transportConfig().withServiceLoaderClassLoader(cl).back().build()
                val m = Mpris(target, conn, busName)
                conn.exportObject(PATH, m)
                conn.requestBusName(busName)
                m
            }.onFailure { e ->
                // add what the service loader sees, for diagnostics
                val seen = runCatching {
                    java.util.ServiceLoader.load(org.freedesktop.dbus.spi.transport.ITransportProvider::class.java, cl).stream().map { it.type().name }.toList().toString()
                }.getOrElse { "service loader: ${generateSequence(it) { x -> x.cause }.joinToString(" <- ") { x -> "${x.javaClass.simpleName}: ${x.message}" }}" }
                lastError = IllegalStateException("$seen", e)
            }.getOrNull()
        }

        /** Why the last [start] returned null (for diagnostics). */
        @Volatile var lastError: Throwable? = null

        private fun trackPath(id: Long?) = DBusPath(if (id == null) "/org/mpris/MediaPlayer2/TrackList/NoTrack" else "/com/seemless/track/$id")
    }

    override fun getObjectPath() = PATH

    // ---- org.mpris.MediaPlayer2
    override fun Raise() = target.raise()
    override fun Quit() = target.quit()

    // ---- org.mpris.MediaPlayer2.Player
    override fun Next() = target.next()
    override fun Previous() = target.previous()
    override fun Pause() = target.pause()
    override fun PlayPause() = target.playPause()
    override fun Stop() = target.pause()
    override fun Play() = target.play()
    override fun Seek(offset: Long) = target.seekTo((target.positionMs() + offset / 1000).coerceAtLeast(0))
    override fun SetPosition(trackId: DBusPath, position: Long) {
        val n = target.now()
        if (trackId.path == trackPath(n.trackId).path && position >= 0 && position / 1000 <= n.lengthMs) target.seekTo(position / 1000)
    }
    override fun OpenUri(uri: String) {}

    // ---- properties
    private fun rootProps(): Map<String, Variant<*>> = mapOf(
        "CanQuit" to Variant(true), "CanRaise" to Variant(true), "HasTrackList" to Variant(false),
        "Identity" to Variant("Seemless"), "DesktopEntry" to Variant("seemless"),
        "SupportedUriSchemes" to Variant(listOf("file"), "as"),
        "SupportedMimeTypes" to Variant(listOf("audio/flac", "audio/mpeg", "audio/mp4", "audio/ogg", "audio/x-wav", "audio/aiff"), "as"),
    )

    private fun metadata(n: MprisTarget.Now): Variant<*> {
        val m = LinkedHashMap<String, Variant<*>>()
        m["mpris:trackid"] = Variant(trackPath(n.trackId))
        if (n.hasTrack) {
            m["mpris:length"] = Variant(n.lengthMs * 1000)
            n.title?.let { m["xesam:title"] = Variant(it) }
            if (n.artists.isNotEmpty()) m["xesam:artist"] = Variant(n.artists, "as")
            n.album?.let { m["xesam:album"] = Variant(it) }
            n.artUrl?.let { m["mpris:artUrl"] = Variant(it) }
        }
        return Variant(m, "a{sv}")
    }

    private fun playerProps(): Map<String, Variant<*>> {
        val n = target.now()
        return mapOf(
            "PlaybackStatus" to Variant(if (!n.hasTrack) "Stopped" else if (n.playing) "Playing" else "Paused"),
            "LoopStatus" to Variant("None"), "Rate" to Variant(1.0), "Shuffle" to Variant(false),
            "Metadata" to metadata(n), "Volume" to Variant(1.0), "Position" to Variant(target.positionMs() * 1000),
            "MinimumRate" to Variant(1.0), "MaximumRate" to Variant(1.0),
            "CanGoNext" to Variant(n.hasTrack), "CanGoPrevious" to Variant(n.hasTrack), "CanPlay" to Variant(true),
            "CanPause" to Variant(n.hasTrack), "CanSeek" to Variant(n.hasTrack), "CanControl" to Variant(true),
        )
    }

    @Suppress("UNCHECKED_CAST")
    override fun <A : Any?> Get(interfaceName: String, propertyName: String): A =
        (if (interfaceName == ROOT) rootProps() else playerProps())[propertyName] as A

    override fun <A : Any?> Set(interfaceName: String, propertyName: String, value: A) {}

    override fun GetAll(interfaceName: String): Map<String, Variant<*>> = when (interfaceName) {
        ROOT -> rootProps()
        PLAYER -> playerProps()
        else -> emptyMap()
    }

    private var last: MprisTarget.Now? = null

    /** Tells listeners what changed (call when the song or play state changes). */
    fun update() {
        val n = target.now()
        if (n == last) return
        last = n
        val changed = playerProps().filterKeys { it in setOf("PlaybackStatus", "Metadata", "CanGoNext", "CanGoPrevious", "CanPause", "CanSeek") }
        runCatching { conn.sendMessage(Properties.PropertiesChanged(PATH, PLAYER, changed, emptyList())) }
    }

    fun close() {
        runCatching { conn.releaseBusName(busName) }
        runCatching { conn.close() }
    }
}
