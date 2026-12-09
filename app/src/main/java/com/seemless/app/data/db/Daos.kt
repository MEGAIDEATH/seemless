package com.seemless.app.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Update
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow

data class AlbumRow(
    val album: String,
    val artist: String?,
    val trackCount: Int,
    val year: Int?,
    val firstTrackId: Long,
    val totalDurationMs: Long,
)

/** Something new in the library for Home's "Recently Added": an album or a playlist. */
data class RecentItem(
    /** "album" or "playlist". */
    val kind: String,
    val title: String,
    val subtitle: String?,
    /** Album: its artist; playlist: its id as text. Used to open it. */
    val key: String,
    val artTrackId: Long?,
    val addedAt: Long,
)

data class ArtistRow(val artist: String, val trackCount: Int, val albumCount: Int, val firstTrackId: Long)
data class GenreRow(val genre: String, val trackCount: Int, val firstTrackId: Long)
data class FolderRow(val folder: String, val trackCount: Int)
data class StatusCount(val status: String, val count: Int)
data class AnalysisStateRow(val trackId: Long, val status: String, val algorithmVersion: Int?)

data class TrackWithStatus(
    val id: Long,
    val title: String,
    val artist: String?,
    val album: String?,
    val durationMs: Long,
    val status: String?,
    val message: String?,
)

@Dao
interface TrackDao {
    /** What the loudness normalisation needs about every track (album grouping, length, ReplayGain tags). */
    @Query("SELECT id, album, albumArtist, artist, durationMs, rgTrackGain, rgAlbumGain, rgTrackPeak, rgAlbumPeak FROM tracks")
    suspend fun gainInfo(): List<GainInfoRow>

    @Query("SELECT * FROM tracks WHERE album = :album AND hasEmbeddedArt = 1 AND available = 1 ORDER BY discNumber, trackNumber LIMIT 20")
    suspend fun withEmbeddedArtInAlbum(album: String): List<TrackEntity>

    @Query("SELECT COUNT(*) FROM tracks WHERE available = 1 AND playable = 1")
    suspend fun countPlayable(): Int

    @Query("UPDATE tracks SET hasLyrics = :has WHERE id = :id")
    suspend fun setHasLyrics(id: Long, has: Boolean)

    @Query("SELECT * FROM tracks WHERE favorite = 1 AND available = 1 ORDER BY artist, album, discNumber, trackNumber")
    suspend fun favorites(): List<TrackEntity>

    @Query("UPDATE tracks SET favorite = :favorite WHERE id = :id")
    suspend fun setFavorite(id: Long, favorite: Boolean)

    /** 0 clears the rating. */
    @Query("UPDATE tracks SET rating = :rating WHERE id = :id")
    suspend fun setRating(id: Long, rating: Int)

    @Query("UPDATE tracks SET disliked = :disliked WHERE id = :id")
    suspend fun setDisliked(id: Long, disliked: Boolean)

    @Query("UPDATE tracks SET skipCount = 0 WHERE id = :id")
    suspend fun resetSkips(id: Long)

    @Query("UPDATE tracks SET skipCount = 0")
    suspend fun resetAllSkips()

    @Query("UPDATE tracks SET unloopable = :unloopable WHERE id = :id")
    suspend fun setUnloopable(id: Long, unloopable: Boolean)

    @Query("SELECT id FROM tracks WHERE unloopable = 1")
    fun observeUnloopable(): Flow<List<Long>>

    @Query("SELECT * FROM tracks WHERE id = :id")
    fun observeById(id: Long): Flow<TrackEntity?>

    @Query("SELECT * FROM tracks WHERE available = 1 ORDER BY title COLLATE NOCASE")
    fun observeAll(): Flow<List<TrackEntity>>

    @Query("SELECT * FROM tracks WHERE available = 1")
    suspend fun allAvailable(): List<TrackEntity>

    @Query("SELECT * FROM tracks")
    suspend fun allIncludingMissing(): List<TrackEntity>

    @Query("SELECT * FROM tracks WHERE id = :id")
    suspend fun byId(id: Long): TrackEntity?

    @Query("SELECT * FROM tracks WHERE id = :id")
    fun observe(id: Long): Flow<TrackEntity?>

    @Query("SELECT * FROM tracks WHERE id IN (:ids)")
    suspend fun byIds(ids: List<Long>): List<TrackEntity>

    @Query("SELECT * FROM tracks WHERE uri = :uri")
    suspend fun byUri(uri: String): TrackEntity?

    @Query("SELECT * FROM tracks WHERE available = 0 AND sizeBytes = :size")
    suspend fun missingWithSize(size: Long): List<TrackEntity>

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insert(track: TrackEntity): Long

    @Update
    suspend fun update(track: TrackEntity)

    @Query("UPDATE tracks SET available = 0 WHERE id IN (:ids)")
    suspend fun markUnavailable(ids: List<Long>)

    @Query("SELECT * FROM tracks WHERE available = 1 AND album = :album AND COALESCE(albumArtist, artist, '') = :artist ORDER BY discNumber, trackNumber, title COLLATE NOCASE")
    fun observeAlbum(album: String, artist: String): Flow<List<TrackEntity>>

    @Query("SELECT * FROM tracks WHERE available = 1 AND album = :album AND COALESCE(albumArtist, artist, '') = :artist ORDER BY discNumber, trackNumber, title COLLATE NOCASE")
    suspend fun album(album: String, artist: String): List<TrackEntity>

    @Query("SELECT * FROM tracks WHERE available = 1 AND (artist = :artist OR albumArtist = :artist) ORDER BY album COLLATE NOCASE, discNumber, trackNumber")
    fun observeArtist(artist: String): Flow<List<TrackEntity>>

    @Query("SELECT * FROM tracks WHERE available = 1 AND genre = :genre ORDER BY artist COLLATE NOCASE, album COLLATE NOCASE, trackNumber")
    fun observeGenre(genre: String): Flow<List<TrackEntity>>

    @Query("SELECT * FROM tracks WHERE available = 1 AND folder LIKE :prefix || '%' ORDER BY folder, trackNumber, title COLLATE NOCASE")
    suspend fun inFolder(prefix: String): List<TrackEntity>

    @Query(
        """SELECT album, COALESCE(albumArtist, artist) AS artist, COUNT(*) AS trackCount, MAX(year) AS year,
           MIN(id) AS firstTrackId, SUM(durationMs) AS totalDurationMs
           FROM tracks WHERE available = 1 AND album IS NOT NULL AND album != ''
           GROUP BY album, COALESCE(albumArtist, artist) ORDER BY album COLLATE NOCASE""",
    )
    fun observeAlbums(): Flow<List<AlbumRow>>

    /** Newest albums and playlists together, newest first (an album is as new as its newest song). */
    @Query(
        """SELECT * FROM (
             SELECT 'album' AS kind, album AS title, COALESCE(albumArtist, artist) AS subtitle, IFNULL(COALESCE(albumArtist, artist), '') AS `key`,
                    MIN(id) AS artTrackId, MAX(dateAdded) AS addedAt
             FROM tracks WHERE available = 1 AND album IS NOT NULL AND album != ''
             GROUP BY album, COALESCE(albumArtist, artist)
             UNION ALL
             SELECT 'playlist' AS kind, p.name AS title, 'Playlist' AS subtitle, CAST(p.id AS TEXT) AS `key`,
                    (SELECT e.trackId FROM playlist_entries e WHERE e.playlistId = p.id ORDER BY e.position LIMIT 1) AS artTrackId,
                    p.createdAt AS addedAt
             FROM playlists p
           ) ORDER BY addedAt DESC LIMIT :limit""",
    )
    fun observeRecentAlbumsAndPlaylists(limit: Int): Flow<List<RecentItem>>

    @Query(
        """SELECT artist, COUNT(*) AS trackCount, COUNT(DISTINCT album) AS albumCount, MIN(id) AS firstTrackId
           FROM tracks WHERE available = 1 AND artist IS NOT NULL AND artist != ''
           GROUP BY artist ORDER BY artist COLLATE NOCASE""",
    )
    fun observeArtists(): Flow<List<ArtistRow>>

    @Query(
        """SELECT genre, COUNT(*) AS trackCount, MIN(id) AS firstTrackId FROM tracks
           WHERE available = 1 AND genre IS NOT NULL AND genre != '' GROUP BY genre ORDER BY genre COLLATE NOCASE""",
    )
    fun observeGenres(): Flow<List<GenreRow>>

    @Query("SELECT folder, COUNT(*) AS trackCount FROM tracks WHERE available = 1 GROUP BY folder ORDER BY folder COLLATE NOCASE")
    fun observeFolders(): Flow<List<FolderRow>>

    @Query(
        """SELECT * FROM tracks WHERE available = 1 AND (title LIKE '%' || :q || '%' OR artist LIKE '%' || :q || '%'
           OR album LIKE '%' || :q || '%' OR albumArtist LIKE '%' || :q || '%' OR composer LIKE '%' || :q || '%')
           ORDER BY CASE WHEN title LIKE :q || '%' THEN 0 ELSE 1 END, title COLLATE NOCASE LIMIT 200""",
    )
    suspend fun search(q: String): List<TrackEntity>

    @Query("SELECT * FROM tracks WHERE available = 1 ORDER BY dateAdded DESC LIMIT :limit")
    fun observeRecentlyAdded(limit: Int): Flow<List<TrackEntity>>

    @Query("SELECT * FROM tracks WHERE available = 1 AND lastPlayedAt IS NOT NULL ORDER BY lastPlayedAt DESC LIMIT :limit")
    fun observeRecentlyPlayed(limit: Int): Flow<List<TrackEntity>>

    @Query("UPDATE tracks SET skipCount = skipCount + 1 WHERE id = :id")
    suspend fun incrementSkip(id: Long)

    @Query("UPDATE tracks SET playCount = playCount + 1, lastPlayedAt = :at WHERE id = :id")
    suspend fun incrementPlay(id: Long, at: Long)

    @Query("UPDATE tracks SET playCount = 0, lastPlayedAt = NULL")
    suspend fun resetPlayStats()

    @Query("UPDATE tracks SET preferredLyricsSource = :source WHERE id = :id")
    suspend fun setLyricsSource(id: Long, source: String?)

    @Query("SELECT COUNT(*) FROM tracks WHERE available = 1")
    fun observeCount(): Flow<Int>
}

@Dao
interface LoopDao {
    @Query("SELECT * FROM loop_analysis WHERE trackId = :trackId")
    suspend fun analysis(trackId: Long): LoopAnalysisEntity?

    @Query("SELECT * FROM loop_analysis WHERE trackId = :trackId")
    fun observeAnalysis(trackId: Long): Flow<LoopAnalysisEntity?>

    @Upsert
    suspend fun upsertAnalysis(a: LoopAnalysisEntity)

    @Query("UPDATE loop_analysis SET status = :status, message = :message, updatedAt = :now WHERE trackId = :trackId")
    suspend fun setStatus(trackId: Long, status: String, message: String?, now: Long = System.currentTimeMillis())

    @Query("INSERT OR IGNORE INTO loop_analysis (trackId, status, truncated, updatedAt) VALUES (:trackId, 'NOT_ANALYZED', 0, :now)")
    suspend fun ensureRow(trackId: Long, now: Long = System.currentTimeMillis())

    @Query("SELECT * FROM loop_candidates WHERE trackId = :trackId ORDER BY rank")
    suspend fun candidates(trackId: Long): List<LoopCandidateEntity>

    @Query("SELECT * FROM loop_candidates WHERE trackId = :trackId ORDER BY rank")
    fun observeCandidates(trackId: Long): Flow<List<LoopCandidateEntity>>

    @Query("DELETE FROM loop_candidates WHERE trackId = :trackId")
    suspend fun deleteCandidates(trackId: Long)

    @Insert
    suspend fun insertCandidates(c: List<LoopCandidateEntity>)

    @Transaction
    suspend fun replaceAnalysis(a: LoopAnalysisEntity, c: List<LoopCandidateEntity>) {
        upsertAnalysis(a)
        deleteCandidates(a.trackId)
        if (c.isNotEmpty()) insertCandidates(c)
    }

    @Query("SELECT * FROM loop_selections WHERE trackId = :trackId")
    suspend fun selection(trackId: Long): LoopSelectionEntity?

    @Query("SELECT * FROM loop_selections WHERE trackId = :trackId")
    fun observeSelection(trackId: Long): Flow<LoopSelectionEntity?>

    @Upsert
    suspend fun upsertSelection(s: LoopSelectionEntity)

    @Query("DELETE FROM loop_selections WHERE trackId = :trackId")
    suspend fun deleteSelection(trackId: Long)

    @Query("UPDATE loop_selections SET valid = :valid WHERE trackId = :trackId")
    suspend fun setSelectionValid(trackId: Long, valid: Boolean)

    @Query("SELECT status, COUNT(*) AS count FROM loop_analysis la JOIN tracks t ON t.id = la.trackId WHERE t.available = 1 GROUP BY status")
    fun observeLibraryStatusCounts(): Flow<List<StatusCount>>

    @Query(
        """SELECT t.id AS id, t.title AS title, t.artist AS artist, t.album AS album, t.durationMs AS durationMs,
           la.status AS status, la.message AS message
           FROM tracks t LEFT JOIN loop_analysis la ON la.trackId = t.id
           WHERE t.available = 1 AND (:status IS NULL OR COALESCE(la.status, 'NOT_ANALYZED') = :status)
           ORDER BY t.title COLLATE NOCASE LIMIT :limit""",
    )
    fun observeTracksWithStatus(status: String?, limit: Int): Flow<List<TrackWithStatus>>

    @Query("SELECT trackId FROM loop_selections WHERE valid = 1")
    fun observeTracksWithSavedLoops(): Flow<List<Long>>

    /**
     * Tracks that can play with Smart Loop now: not marked unloopable, and either a valid saved loop or
     * an automatic result from the current algorithm (when automatic loops are used), both for the
     * unchanged file. Songs awaiting analysis and songs with no loop are excluded.
     */
    @Query(
        "SELECT t.id FROM tracks t " +
            "LEFT JOIN loop_selections s ON s.trackId = t.id AND s.valid = 1 AND s.fileSize = t.sizeBytes AND s.fileModified = t.dateModified " +
            "LEFT JOIN loop_analysis a ON a.trackId = t.id AND :includeAuto = 1 AND a.status = 'COMPLETED' AND a.algorithmVersion >= :version " +
            "AND a.fileSize = t.sizeBytes AND a.fileModified = t.dateModified " +
            "WHERE t.available = 1 AND t.playable = 1 AND t.unloopable = 0 AND (s.trackId IS NOT NULL OR a.trackId IS NOT NULL)",
    )
    suspend fun loopableTrackIds(version: Int, includeAuto: Boolean): List<Long>

    @Query("SELECT trackId, status FROM loop_analysis")
    suspend fun statuses(): List<AnalysisStatusRow>

    /** When each track first got a seamless loop (automatic result or a saved choice). */
    @Query(
        "SELECT trackId, MIN(at) AS at FROM (SELECT trackId, analyzedAt AS at FROM loop_analysis WHERE status = 'COMPLETED' AND analyzedAt IS NOT NULL " +
            "UNION ALL SELECT trackId, createdAt AS at FROM loop_selections WHERE valid = 1) GROUP BY trackId",
    )
    suspend fun seamlessSavedDates(): List<TrackTime>

    /** Results of an older detection algorithm are redone (a song is analysed again when it plays or in a scan). */
    @Query(
        """UPDATE loop_analysis SET status = 'NEEDS_REANALYSIS', message = 'Smart Loop was improved; this song will be analysed again.'
           WHERE status IN ('COMPLETED', 'NO_LOOP') AND IFNULL(algorithmVersion, 0) < :version""",
    )
    suspend fun markOutdated(version: Int): Int

    /** Tracks left in ANALYZING by a process that died; reset so they are picked up again. */
    @Query("UPDATE loop_analysis SET status = 'WAITING' WHERE status = 'ANALYZING'")
    suspend fun resetInterrupted(): Int

    /** After a cancelled scan: queued-but-unprocessed tracks return to an honest status. */
    @Query(
        """UPDATE loop_analysis SET status = CASE WHEN analyzedAt IS NULL THEN 'NOT_ANALYZED' ELSE 'NEEDS_REANALYSIS' END
           WHERE status IN ('WAITING', 'ANALYZING') AND trackId IN (:ids)""",
    )
    suspend fun revertWaiting(ids: List<Long>)

    @Query("UPDATE loop_analysis SET status = 'WAITING', updatedAt = :now WHERE trackId IN (:ids) AND status IN ('NOT_ANALYZED', 'NEEDS_REANALYSIS', 'FAILED')")
    suspend fun markWaiting(ids: List<Long>, now: Long = System.currentTimeMillis())

    @Query("SELECT trackId, status, algorithmVersion FROM loop_analysis WHERE trackId IN (:ids)")
    suspend fun statesFor(ids: List<Long>): List<AnalysisStateRow>
}

@Dao
interface ScanDao {
    @Insert
    suspend fun insertJob(job: ScanJobEntity): Long

    @Update
    suspend fun updateJob(job: ScanJobEntity)

    @Query("SELECT * FROM scan_jobs WHERE id = :id")
    suspend fun job(id: Long): ScanJobEntity?

    @Query("SELECT * FROM scan_jobs WHERE state IN ('RUNNING','PAUSED','DEFERRED') ORDER BY id DESC LIMIT 1")
    suspend fun activeJob(): ScanJobEntity?

    @Query("SELECT * FROM scan_jobs ORDER BY id DESC LIMIT 1")
    fun observeLatestJob(): Flow<ScanJobEntity?>

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun enqueue(items: List<ScanQueueEntity>)

    @Query("SELECT * FROM scan_queue WHERE jobId = :jobId AND state = 'PENDING' ORDER BY position LIMIT :limit")
    suspend fun nextPending(jobId: Long, limit: Int): List<ScanQueueEntity>

    @Query("UPDATE scan_queue SET state = :state, attempts = attempts + :attemptDelta WHERE jobId = :jobId AND trackId = :trackId")
    suspend fun setItemState(jobId: Long, trackId: Long, state: String, attemptDelta: Int = 0)

    @Query("UPDATE scan_queue SET state = 'PENDING' WHERE jobId = :jobId AND state = 'RUNNING'")
    suspend fun resetRunning(jobId: Long)

    @Query("SELECT COUNT(*) FROM scan_queue WHERE jobId = :jobId")
    fun observeTotal(jobId: Long): Flow<Int>

    /** Outcome of finished items of a job (COMPLETED / NO_LOOP / FAILED ...). */
    @Query(
        """SELECT COALESCE(la.status, 'NOT_ANALYZED') AS status, COUNT(*) AS count FROM scan_queue q
           LEFT JOIN loop_analysis la ON la.trackId = q.trackId WHERE q.jobId = :jobId AND q.state = 'DONE'
           GROUP BY COALESCE(la.status, 'NOT_ANALYZED')""",
    )
    fun observeJobOutcomeCounts(jobId: Long): Flow<List<StatusCount>>

    /** PENDING / RUNNING / DONE counts of a job. */
    @Query("SELECT state AS status, COUNT(*) AS count FROM scan_queue WHERE jobId = :jobId GROUP BY state")
    fun observeQueueStateCounts(jobId: Long): Flow<List<StatusCount>>

    @Query("SELECT trackId FROM scan_queue WHERE jobId = :jobId AND state = 'PENDING'")
    suspend fun pendingTrackIds(jobId: Long): List<Long>

    @Query("SELECT COUNT(*) FROM scan_queue WHERE jobId = :jobId AND state = 'PENDING'")
    suspend fun pendingCount(jobId: Long): Int

    @Query(
        """SELECT t.title FROM scan_queue q JOIN tracks t ON t.id = q.trackId
           WHERE q.jobId = :jobId AND q.state = 'RUNNING' LIMIT 1""",
    )
    fun observeCurrentTitle(jobId: Long): Flow<String?>
}

@Dao
interface PlaylistDao {
    @Query("SELECT * FROM playlists ORDER BY name COLLATE NOCASE")
    fun observePlaylists(): Flow<List<PlaylistEntity>>

    @Query("SELECT * FROM playlists ORDER BY name COLLATE NOCASE")
    suspend fun playlists(): List<PlaylistEntity>

    @Query("SELECT * FROM playlists WHERE id = :id")
    fun observePlaylist(id: Long): Flow<PlaylistEntity?>

    @Insert
    suspend fun insert(p: PlaylistEntity): Long

    @Query("UPDATE playlists SET name = :name, updatedAt = :now WHERE id = :id")
    suspend fun rename(id: Long, name: String, now: Long = System.currentTimeMillis())

    @Query("DELETE FROM playlists WHERE id = :id")
    suspend fun delete(id: Long)

    @Query("SELECT COUNT(*) FROM playlist_entries WHERE playlistId = :id")
    suspend fun size(id: Long): Int

    @Insert
    suspend fun insertEntries(e: List<PlaylistEntryEntity>)

    @Query("SELECT * FROM playlist_entries WHERE playlistId = :id ORDER BY position")
    suspend fun entries(id: Long): List<PlaylistEntryEntity>

    @Query(
        """SELECT t.* FROM playlist_entries e JOIN tracks t ON t.id = e.trackId
           WHERE e.playlistId = :id AND t.available = 1 ORDER BY e.position""",
    )
    fun observeTracks(id: Long): Flow<List<TrackEntity>>

    @Query(
        """SELECT t.* FROM playlist_entries e JOIN tracks t ON t.id = e.trackId
           WHERE e.playlistId = :id AND t.available = 1 ORDER BY e.position""",
    )
    suspend fun tracks(id: Long): List<TrackEntity>

    @Query("SELECT * FROM playlist_entries WHERE playlistId = :id ORDER BY position")
    fun observeEntries(id: Long): Flow<List<PlaylistEntryEntity>>

    @Query("DELETE FROM playlist_entries WHERE id = :entryId")
    suspend fun deleteEntry(entryId: Long)

    @Query("UPDATE playlist_entries SET position = :position WHERE id = :entryId")
    suspend fun setPosition(entryId: Long, position: Int)

    @Query("UPDATE playlists SET updatedAt = :now WHERE id = :id")
    suspend fun touch(id: Long, now: Long = System.currentTimeMillis())

    @Transaction
    suspend fun append(id: Long, trackIds: List<Long>) {
        val start = size(id)
        insertEntries(trackIds.mapIndexed { i, t -> PlaylistEntryEntity(playlistId = id, trackId = t, position = start + i) })
        touch(id)
    }

    @Transaction
    suspend fun reorder(id: Long, orderedEntryIds: List<Long>) {
        orderedEntryIds.forEachIndexed { i, e -> setPosition(e, i) }
        touch(id)
    }

    @Transaction
    suspend fun removeAndCompact(id: Long, entryId: Long) {
        deleteEntry(entryId)
        entries(id).forEachIndexed { i, e -> if (e.position != i) setPosition(e.id, i) }
        touch(id)
    }
}

@Dao
interface QueueDao {
    @Query("SELECT * FROM saved_queue ORDER BY position")
    suspend fun load(): List<SavedQueueEntity>

    @Query("DELETE FROM saved_queue")
    suspend fun clear()

    @Insert
    suspend fun insertAll(items: List<SavedQueueEntity>)

    @Transaction
    suspend fun replace(items: List<SavedQueueEntity>) {
        clear()
        if (items.isNotEmpty()) insertAll(items)
    }
}

@Dao
interface SmartPlaylistDao {
    @Query("SELECT * FROM smart_playlists ORDER BY updatedAt")
    fun observeAll(): Flow<List<SmartPlaylistEntity>>

    @Query("SELECT * FROM smart_playlists WHERE id = :id")
    suspend fun get(id: String): SmartPlaylistEntity?

    @Upsert
    suspend fun upsert(p: SmartPlaylistEntity)

    @Query("DELETE FROM smart_playlists WHERE id = :id")
    suspend fun delete(id: String)
}

data class AnalysisStatusRow(val trackId: Long, val status: String)

@Dao
interface ArtworkDao {
    @Query("SELECT * FROM artwork WHERE albumKey = :key")
    suspend fun get(key: String): ArtworkEntity?

    @Query("SELECT * FROM artwork WHERE albumKey = :key")
    fun observe(key: String): Flow<ArtworkEntity?>

    @Upsert
    suspend fun upsert(a: ArtworkEntity)

    @Query("DELETE FROM artwork WHERE source IN ('ONLINE', 'ONLINE_MISS')")
    suspend fun clearOnline()

    @Query("DELETE FROM artwork WHERE albumKey = :key")
    suspend fun delete(key: String)

    @Query("SELECT * FROM artwork")
    suspend fun all(): List<ArtworkEntity>
}

data class TrackTime(val trackId: Long, val at: Long)

@Dao
interface MixDao {
    @Upsert
    suspend fun upsert(m: MixAnalysisEntity)

    @Query("SELECT * FROM mix_analysis WHERE trackId = :trackId")
    suspend fun forTrack(trackId: Long): MixAnalysisEntity?
}

/** Favourite artists and albums ([FavoriteGroupEntity]); keys from [FavoriteKeys]. */
@Dao
interface FavoriteDao {
    @Query("SELECT `key` FROM favorite_groups WHERE kind = :kind")
    fun observeKeys(kind: String): Flow<List<String>>

    @Query("SELECT COUNT(*) FROM favorite_groups WHERE kind = :kind AND `key` = :key")
    fun observeIs(kind: String, key: String): Flow<Int>

    @Upsert
    suspend fun add(f: FavoriteGroupEntity)

    @Query("DELETE FROM favorite_groups WHERE kind = :kind AND `key` = :key")
    suspend fun remove(kind: String, key: String)
}

object FavoriteKeys {
    const val ARTIST = "ARTIST"
    const val ALBUM = "ALBUM"
    fun artist(name: String) = name.trim().lowercase()
    fun album(album: String, artist: String?) = album.trim().lowercase() + "\u001f" + (artist ?: "").trim().lowercase()
}

data class GainInfoRow(
    val id: Long, val album: String?, val albumArtist: String?, val artist: String?, val durationMs: Long,
    val rgTrackGain: Double?, val rgAlbumGain: Double?, val rgTrackPeak: Double?, val rgAlbumPeak: Double?,
) {
    val albumKey: String? get() = album?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }?.let { it + "\u001f" + (albumArtist ?: artist ?: "").trim().lowercase() }
}

@Dao
interface TagBackupDao {
    @Insert
    suspend fun insert(b: TagBackupEntity): Long

    /** The newest edit of a track that has not been undone. */
    @Query("SELECT * FROM tag_backups WHERE trackId = :trackId AND restoredAt IS NULL ORDER BY createdAt DESC LIMIT 1")
    fun observeLatest(trackId: Long): Flow<TagBackupEntity?>

    @Query("SELECT * FROM tag_backups WHERE trackId = :trackId AND restoredAt IS NULL ORDER BY createdAt DESC LIMIT 1")
    suspend fun latest(trackId: Long): TagBackupEntity?

    @Query("UPDATE tag_backups SET restoredAt = :at WHERE id = :id")
    suspend fun markRestored(id: Long, at: Long)
}
