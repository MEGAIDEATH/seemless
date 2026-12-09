package com.seemless.desktop.data

import java.io.File
import java.sql.Connection
import java.sql.DriverManager
import java.sql.PreparedStatement
import java.sql.ResultSet

/** A library track on Windows/Linux (identified by content hash, never by path, when exported). */
data class DTrack(
    val id: Long,
    val path: String,
    val size: Long,
    val modified: Long,
    val hash: String?,
    val title: String,
    val artist: String?,
    val album: String?,
    val albumArtist: String?,
    val genre: String?,
    val trackNumber: Int?,
    val discNumber: Int?,
    val year: Int?,
    val durationMs: Long,
    val codec: String?,
    val sampleRate: Int?,
    val channels: Int?,
    val bitDepth: Int?,
    val hasArt: Boolean,
    val playable: Boolean,
    val unloopable: Boolean,
    val playCount: Int,
    val skipCount: Int,
) {
    val displayArtist get() = artist?.takeIf { it.isNotBlank() } ?: "Unknown Artist"
    val displayAlbum get() = album?.takeIf { it.isNotBlank() } ?: "Unknown Album"
    val file get() = File(path)
}

/**
 * SQLite storage for the desktop apps (same information as Android's Room database, in plain SQL so
 * the shared modules stay free of database libraries). The schema version lives in PRAGMA
 * user_version and every change is an explicit migration.
 */
class Database(val file: File) : AutoCloseable {
    val conn: Connection

    init {
        file.parentFile?.mkdirs()
        Class.forName("org.sqlite.JDBC")
        conn = DriverManager.getConnection("jdbc:sqlite:${file.absolutePath}")
        conn.createStatement().use { it.execute("PRAGMA journal_mode=WAL"); it.execute("PRAGMA foreign_keys=ON") }
        migrate()
    }

    val version: Int get() = conn.createStatement().use { s -> s.executeQuery("PRAGMA user_version").use { it.next(); it.getInt(1) } }

    private fun migrate() {
        val v = version
        if (v < 1) exec(
            """CREATE TABLE IF NOT EXISTS tracks (id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE, size INTEGER NOT NULL, modified INTEGER NOT NULL,
               hash TEXT, title TEXT NOT NULL, artist TEXT, album TEXT, albumArtist TEXT, genre TEXT, trackNumber INTEGER, discNumber INTEGER, year INTEGER,
               durationMs INTEGER NOT NULL, codec TEXT, sampleRate INTEGER, channels INTEGER, bitDepth INTEGER, hasArt INTEGER NOT NULL DEFAULT 0,
               playable INTEGER NOT NULL DEFAULT 1, available INTEGER NOT NULL DEFAULT 1, unloopable INTEGER NOT NULL DEFAULT 0,
               playCount INTEGER NOT NULL DEFAULT 0, skipCount INTEGER NOT NULL DEFAULT 0, lastPlayedAt INTEGER)""",
            "CREATE INDEX IF NOT EXISTS tracks_hash ON tracks(size, hash)",
            "CREATE TABLE IF NOT EXISTS gain_manual (trackId INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, manualDb REAL NOT NULL)",
            """CREATE TABLE IF NOT EXISTS loop_analysis (trackId INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, status TEXT NOT NULL,
               message TEXT, algorithmVersion INTEGER, sampleRate INTEGER, totalFrames INTEGER, fileSize INTEGER, fileModified INTEGER,
               tempo REAL, waveform BLOB, waveformHop REAL, analyzedAt INTEGER, millis INTEGER)""",
            """CREATE TABLE IF NOT EXISTS loop_candidates (trackId INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE, rank INTEGER NOT NULL,
               sampleRate INTEGER NOT NULL, startFrame INTEGER NOT NULL, endFrame INTEGER NOT NULL, crossfadeMs INTEGER NOT NULL, correlation REAL NOT NULL,
               score REAL NOT NULL, beats INTEGER, explanation TEXT NOT NULL, PRIMARY KEY(trackId, rank))""",
            """CREATE TABLE IF NOT EXISTS loop_selections (trackId INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, type TEXT NOT NULL,
               rank INTEGER, sampleRate INTEGER NOT NULL, startFrame INTEGER NOT NULL, endFrame INTEGER NOT NULL, crossfadeMs INTEGER NOT NULL,
               correlation REAL NOT NULL, algorithmVersion INTEGER, fileSize INTEGER NOT NULL, fileModified INTEGER NOT NULL, hash TEXT,
               signatureA BLOB, signatureB BLOB, durationMs INTEGER NOT NULL, createdAt INTEGER NOT NULL, valid INTEGER NOT NULL DEFAULT 1)""",
            """CREATE TABLE IF NOT EXISTS loudness (trackId INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, lufs REAL NOT NULL, truePeak REAL NOT NULL,
               samplePeak REAL NOT NULL, version INTEGER NOT NULL, fileSize INTEGER NOT NULL, fileModified INTEGER NOT NULL)""",
            "CREATE TABLE IF NOT EXISTS playlists (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, createdAt INTEGER NOT NULL)",
            """CREATE TABLE IF NOT EXISTS playlist_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, playlistId INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
               trackId INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE, position INTEGER NOT NULL)""",
            """CREATE TABLE IF NOT EXISTS listens (id TEXT PRIMARY KEY, trackId INTEGER, trackKey TEXT NOT NULL, title TEXT NOT NULL, artist TEXT, album TEXT,
               albumArtist TEXT, genre TEXT, trackNumber INTEGER, startedAt INTEGER NOT NULL, utcOffsetSeconds INTEGER NOT NULL, localDate TEXT NOT NULL,
               listenedMs INTEGER NOT NULL, durationMs INTEGER NOT NULL, completed INTEGER NOT NULL, skipped INTEGER NOT NULL, loopPass INTEGER NOT NULL, platform TEXT NOT NULL)""",
            "CREATE INDEX IF NOT EXISTS listens_date ON listens(localDate)",
            "CREATE TABLE IF NOT EXISTS open_listen (slot INTEGER PRIMARY KEY, json TEXT NOT NULL, savedAt INTEGER NOT NULL)",
            "CREATE TABLE IF NOT EXISTS daily_recaps (date TEXT PRIMARY KEY, json TEXT NOT NULL, updatedAt INTEGER NOT NULL)",
            "CREATE TABLE IF NOT EXISTS first_heard (kind TEXT NOT NULL, key TEXT NOT NULL, date TEXT NOT NULL, PRIMARY KEY(kind, key))",
            "CREATE TABLE IF NOT EXISTS yearly_recaps (year INTEGER PRIMARY KEY, json TEXT NOT NULL, finalizedAt INTEGER NOT NULL)",
            "CREATE TABLE IF NOT EXISTS achievements (id TEXT PRIMARY KEY, unlockedDate TEXT NOT NULL, unlockedAt INTEGER NOT NULL)",
            """CREATE TABLE IF NOT EXISTS scrobble_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, service TEXT NOT NULL, listenId TEXT NOT NULL, artist TEXT NOT NULL,
               track TEXT NOT NULL, album TEXT, albumArtist TEXT, durationMs INTEGER NOT NULL, trackNumber INTEGER, timestampSec INTEGER NOT NULL,
               state INTEGER NOT NULL DEFAULT 0, attempts INTEGER NOT NULL DEFAULT 0, nextAttemptAt INTEGER NOT NULL DEFAULT 0, lastError TEXT, UNIQUE(service, listenId))""",
            "CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS folders (path TEXT PRIMARY KEY)",
            "PRAGMA user_version = 1",
        )
        // 2 = Seemless 1.2: Smart Loop rebuilt (old analyses are redone, saved loops kept), favourites,
        // ratings, AutoMix cache, tag-edit backups
        if (version < 2) exec(
            "ALTER TABLE loop_analysis ADD COLUMN usableFrames INTEGER",
            "ALTER TABLE loop_analysis ADD COLUMN exhaustive INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE loop_candidates ADD COLUMN coverage REAL NOT NULL DEFAULT 0",
            "ALTER TABLE loop_candidates ADD COLUMN confidence REAL NOT NULL DEFAULT 0",
            "ALTER TABLE loop_selections ADD COLUMN coverage REAL",
            "DELETE FROM loop_candidates WHERE trackId IN (SELECT trackId FROM loop_analysis WHERE IFNULL(algorithmVersion, 0) < 2)",
            "UPDATE loop_analysis SET status = 'NEEDS_REANALYSIS', message = 'Smart Loop was improved; this song will be analysed again.' WHERE IFNULL(algorithmVersion, 0) < 2 AND status IN ('COMPLETED', 'NO_LOOP')",
            "ALTER TABLE tracks ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE tracks ADD COLUMN rating INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE tracks ADD COLUMN disliked INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE tracks ADD COLUMN composer TEXT",
            "CREATE TABLE IF NOT EXISTS favorite_groups (kind TEXT NOT NULL, key TEXT NOT NULL, createdAt INTEGER NOT NULL, PRIMARY KEY(kind, key))",
            "CREATE TABLE IF NOT EXISTS mix_analysis (trackId INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, algorithmVersion INTEGER NOT NULL, fileSize INTEGER NOT NULL, fileModified INTEGER NOT NULL, json TEXT NOT NULL, analyzedAt INTEGER NOT NULL)",
            "CREATE TABLE IF NOT EXISTS tag_backups (id INTEGER PRIMARY KEY AUTOINCREMENT, trackId INTEGER NOT NULL, path TEXT NOT NULL, backupPath TEXT NOT NULL, changes TEXT NOT NULL, createdAt INTEGER NOT NULL, restoredAt INTEGER)",
            "PRAGMA user_version = 2",
        )
        // 3: ReplayGain tags (read at scan time) for album gain / ReplayGain normalisation
        if (version < 3) exec(
            "ALTER TABLE tracks ADD COLUMN rgTrackGain REAL",
            "ALTER TABLE tracks ADD COLUMN rgAlbumGain REAL",
            "ALTER TABLE tracks ADD COLUMN rgTrackPeak REAL",
            "ALTER TABLE tracks ADD COLUMN rgAlbumPeak REAL",
            "PRAGMA user_version = 3",
        )
        // 4: when a song joined the library (for Home's "Recently Added"; older songs use their file date)
        if (version < 4) exec(
            "ALTER TABLE tracks ADD COLUMN addedAt INTEGER",
            "UPDATE tracks SET addedAt = modified",
            "PRAGMA user_version = 4",
        )
        // results of an older detection algorithm are redone when the song plays or in a scan
        update("UPDATE loop_analysis SET status = 'NEEDS_REANALYSIS', message = 'Smart Loop was improved; this song will be analysed again.' " +
            "WHERE status IN ('COMPLETED', 'NO_LOOP') AND IFNULL(algorithmVersion, 0) < ?", com.seemless.loopengine.LOOP_ALGORITHM_VERSION)
    }

    fun exec(vararg sql: String) = conn.createStatement().use { s -> sql.forEach { s.execute(it.trimIndent()) } }

    fun update(sql: String, vararg args: Any?): Int = prepare(sql, args).use { it.executeUpdate() }

    fun insert(sql: String, vararg args: Any?): Long = prepare(sql, args).use { ps ->
        ps.executeUpdate()
        conn.createStatement().use { s -> s.executeQuery("SELECT last_insert_rowid()").use { it.next(); it.getLong(1) } }
    }

    fun <T> query(sql: String, vararg args: Any?, map: (ResultSet) -> T): List<T> = prepare(sql, args).use { ps ->
        ps.executeQuery().use { rs -> buildList { while (rs.next()) add(map(rs)) } }
    }

    fun <T> one(sql: String, vararg args: Any?, map: (ResultSet) -> T): T? = query(sql, *args, map = map).firstOrNull()

    fun <T> transaction(block: () -> T): T {
        conn.autoCommit = false
        try { val r = block(); conn.commit(); return r } catch (e: Throwable) { conn.rollback(); throw e } finally { conn.autoCommit = true }
    }

    private fun prepare(sql: String, args: Array<out Any?>): PreparedStatement {
        val ps = conn.prepareStatement(sql)
        args.forEachIndexed { i, a ->
            when (a) {
                null -> ps.setObject(i + 1, null)
                is Boolean -> ps.setInt(i + 1, if (a) 1 else 0)
                is Int -> ps.setInt(i + 1, a)
                is Long -> ps.setLong(i + 1, a)
                is Double -> ps.setDouble(i + 1, a)
                is Float -> ps.setDouble(i + 1, a.toDouble())
                is ByteArray -> ps.setBytes(i + 1, a)
                else -> ps.setString(i + 1, a.toString())
            }
        }
        return ps
    }

    // ------------------------------------------------------------------ settings

    fun setting(key: String): String? = one("SELECT value FROM settings WHERE key = ?", key) { it.getString(1) }
    fun setSetting(key: String, value: String?) {
        if (value == null) update("DELETE FROM settings WHERE key = ?", key) else update("INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)", key, value)
    }
    fun flag(key: String, default: Boolean) = setting(key)?.toBoolean() ?: default

    // ------------------------------------------------------------------ tracks

    private val trackCols = "id, path, size, modified, hash, title, artist, album, albumArtist, genre, trackNumber, discNumber, year, durationMs, codec, sampleRate, channels, bitDepth, hasArt, playable, unloopable, playCount, skipCount"

    private fun ResultSet.intOrNull(c: String) = getInt(c).let { if (wasNull()) null else it }

    private fun track(rs: ResultSet) = DTrack(
        rs.getLong("id"), rs.getString("path"), rs.getLong("size"), rs.getLong("modified"), rs.getString("hash"), rs.getString("title"),
        rs.getString("artist"), rs.getString("album"), rs.getString("albumArtist"), rs.getString("genre"), rs.intOrNull("trackNumber"),
        rs.intOrNull("discNumber"), rs.intOrNull("year"), rs.getLong("durationMs"), rs.getString("codec"), rs.intOrNull("sampleRate"),
        rs.intOrNull("channels"), rs.intOrNull("bitDepth"), rs.getInt("hasArt") == 1, rs.getInt("playable") == 1, rs.getInt("unloopable") == 1,
        rs.getInt("playCount"), rs.getInt("skipCount"),
    )

    fun tracks(): List<DTrack> = query("SELECT $trackCols FROM tracks WHERE available = 1 ORDER BY title COLLATE NOCASE") { track(it) }
    fun track(id: Long): DTrack? = one("SELECT $trackCols FROM tracks WHERE id = ?", id) { track(it) }
    fun trackByPath(path: String): DTrack? = one("SELECT $trackCols FROM tracks WHERE path = ?", path) { track(it) }

    fun upsertTrack(t: DTrack): Long {
        val existing = trackByPath(t.path)
        return if (existing == null) insert(
            "INSERT INTO tracks (path, size, modified, hash, title, artist, album, albumArtist, genre, trackNumber, discNumber, year, durationMs, codec, sampleRate, channels, bitDepth, hasArt, playable, available, addedAt) " +
                "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?)",
            t.path, t.size, t.modified, t.hash, t.title, t.artist, t.album, t.albumArtist, t.genre, t.trackNumber, t.discNumber, t.year, t.durationMs,
            t.codec, t.sampleRate, t.channels, t.bitDepth, t.hasArt, t.playable, System.currentTimeMillis(),
        ) else {
            update(
                "UPDATE tracks SET size=?, modified=?, hash=?, title=?, artist=?, album=?, albumArtist=?, genre=?, trackNumber=?, discNumber=?, year=?, durationMs=?, codec=?, sampleRate=?, channels=?, bitDepth=?, hasArt=?, playable=?, available=1 WHERE id=?",
                t.size, t.modified, t.hash, t.title, t.artist, t.album, t.albumArtist, t.genre, t.trackNumber, t.discNumber, t.year, t.durationMs, t.codec,
                t.sampleRate, t.channels, t.bitDepth, t.hasArt, t.playable, existing.id,
            )
            existing.id
        }
    }

    fun markMissing(keepPaths: Set<String>, under: List<String>) {
        for (t in query("SELECT id, path FROM tracks WHERE available = 1") { it.getLong(1) to it.getString(2) }) {
            if (t.second !in keepPaths && under.any { t.second.startsWith(it) }) update("UPDATE tracks SET available = 0 WHERE id = ?", t.first)
        }
    }

    fun setUnloopable(id: Long, v: Boolean) = update("UPDATE tracks SET unloopable = ? WHERE id = ?", v, id)
    fun setReplayGain(id: Long, rg: com.seemless.core.metadata.ReplayGainTags?) =
        update("UPDATE tracks SET rgTrackGain = ?, rgAlbumGain = ?, rgTrackPeak = ?, rgAlbumPeak = ? WHERE id = ?", rg?.trackGainDb, rg?.albumGainDb, rg?.trackPeak, rg?.albumPeak, id)

    /** Per track: album key, length (s) and ReplayGain tags, for loudness normalisation. */
    data class GainInfo(val id: Long, val albumKey: String?, val durationSec: Double, val rg: com.seemless.core.metadata.ReplayGainTags?)
    fun gainInfo(): List<GainInfo> = query("SELECT id, album, albumArtist, artist, durationMs, rgTrackGain, rgAlbumGain, rgTrackPeak, rgAlbumPeak FROM tracks") { r ->
        fun dbl(i: Int) = r.getDouble(i).takeUnless { r.wasNull() }
        val album = r.getString(2)?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        val key = album?.let { it + "\u001f" + (r.getString(3) ?: r.getString(4) ?: "").trim().lowercase() }
        val rg = com.seemless.core.metadata.ReplayGainTags(dbl(6), dbl(7), dbl(8), dbl(9)).takeUnless { it.isEmpty }
        GainInfo(r.getLong(1), key, r.getLong(5) / 1000.0, rg)
    }
    /** Favourite artists ("ARTIST", lower-case name) and albums ("ALBUM", lower-case album + U+001F + album artist). */
    fun favoriteKeys(kind: String): Set<String> = query("SELECT key FROM favorite_groups WHERE kind = ?", kind) { it.getString(1) }.toSet()
    fun setFavoriteGroup(kind: String, key: String, on: Boolean) {
        if (on) update("INSERT OR REPLACE INTO favorite_groups (kind, key, createdAt) VALUES (?, ?, ?)", kind, key, System.currentTimeMillis())
        else update("DELETE FROM favorite_groups WHERE kind = ? AND key = ?", kind, key)
    }
    fun setHash(id: Long, hash: String) = update("UPDATE tracks SET hash = ? WHERE id = ?", hash, id)
    fun countPlay(id: Long, at: Long) = update("UPDATE tracks SET playCount = playCount + 1, lastPlayedAt = ? WHERE id = ?", at, id)
    fun countSkip(id: Long) = update("UPDATE tracks SET skipCount = skipCount + 1 WHERE id = ?", id)

    fun folders(): List<String> = query("SELECT path FROM folders ORDER BY path") { it.getString(1) }
    fun addFolder(p: String) = update("INSERT OR IGNORE INTO folders(path) VALUES (?)", p)
    fun removeFolder(p: String) = update("DELETE FROM folders WHERE path = ?", p)

    // ------------------------------------------------------------------ playlists

    data class Playlist(val id: Long, val name: String, val size: Int)

    /** Home's "Recently Added": an album (key = its artist) or a playlist (key = its id). */
    data class RecentItem(val kind: String, val title: String, val subtitle: String?, val key: String, val artTrackId: Long?, val addedAt: Long)

    /** Newest albums and playlists together, newest first (an album is as new as its newest song). */
    fun recentAlbumsAndPlaylists(limit: Int): List<RecentItem> = query(
        "SELECT kind, title, subtitle, k, art, added FROM (" +
            "SELECT 'album' AS kind, album AS title, COALESCE(albumArtist, artist) AS subtitle, IFNULL(COALESCE(albumArtist, artist), '') AS k, MIN(id) AS art, MAX(IFNULL(addedAt, modified)) AS added " +
            "FROM tracks WHERE available = 1 AND album IS NOT NULL AND album != '' GROUP BY album, COALESCE(albumArtist, artist) " +
            "UNION ALL SELECT 'playlist', p.name, 'Playlist', CAST(p.id AS TEXT), " +
            "(SELECT e.trackId FROM playlist_entries e WHERE e.playlistId = p.id ORDER BY e.position LIMIT 1), p.createdAt FROM playlists p" +
            ") ORDER BY added DESC LIMIT ?", limit,
    ) { RecentItem(it.getString(1), it.getString(2), it.getString(3), it.getString(4), it.getLong(5).takeIf { _ -> !it.wasNull() }, it.getLong(6)) }

    fun playlists(): List<Playlist> = query("SELECT p.id, p.name, COUNT(e.id) FROM playlists p LEFT JOIN playlist_entries e ON e.playlistId = p.id GROUP BY p.id ORDER BY p.name COLLATE NOCASE") {
        Playlist(it.getLong(1), it.getString(2), it.getInt(3))
    }
    fun createPlaylist(name: String): Long = insert("INSERT INTO playlists(name, createdAt) VALUES (?, ?)", name, System.currentTimeMillis())
    fun deletePlaylist(id: Long) = update("DELETE FROM playlists WHERE id = ?", id)
    fun renamePlaylist(id: Long, name: String) = update("UPDATE playlists SET name = ? WHERE id = ?", name, id)
    fun playlistTracks(id: Long): List<DTrack> = query("SELECT ${trackCols.split(", ").joinToString(", ") { "t.$it" }} FROM playlist_entries e JOIN tracks t ON t.id = e.trackId WHERE e.playlistId = ? ORDER BY e.position", id) { track(it) }
    fun addToPlaylist(id: Long, trackIds: List<Long>) {
        var pos = one("SELECT COALESCE(MAX(position), -1) FROM playlist_entries WHERE playlistId = ?", id) { it.getInt(1) } ?: -1
        for (t in trackIds) insert("INSERT INTO playlist_entries(playlistId, trackId, position) VALUES (?,?,?)", id, t, ++pos)
    }
    fun removeFromPlaylist(id: Long, position: Int) = transaction {
        update("DELETE FROM playlist_entries WHERE playlistId = ? AND position = ?", id, position)
        update("UPDATE playlist_entries SET position = position - 1 WHERE playlistId = ? AND position > ?", id, position)
    }

    override fun close() = conn.close()
}
