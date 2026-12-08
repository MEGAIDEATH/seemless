package com.seemless.app.data.db

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Upsert
import com.seemless.core.recap.ListenRecord
import kotlinx.coroutines.flow.Flow

/**
 * One stretch of listening to one track: the source of truth for recaps, achievements and
 * scrobbling (see [ListenRecord]). Metadata is copied at listening time so history survives
 * library changes.
 */
@Entity(tableName = "listens", indices = [Index("startedAt"), Index("localDate"), Index("trackId")])
data class ListenEntity(
    @PrimaryKey val id: String,
    val trackId: Long?,
    val trackKey: String,
    val title: String,
    val artist: String?,
    val album: String?,
    val albumArtist: String?,
    val genre: String?,
    val trackNumber: Int?,
    val startedAt: Long,
    val utcOffsetSeconds: Int,
    /** ISO local date at listening time (derived from startedAt + offset; indexed for recaps). */
    val localDate: String,
    val listenedMs: Long,
    val durationMs: Long,
    val completed: Boolean,
    val skipped: Boolean,
    /** Which pass of a seamless loop this was (0 for ordinary playback). */
    val loopPass: Int,
    val platform: String,
) {
    fun toRecord() = ListenRecord(id, trackKey, title, artist, album, albumArtist, genre, startedAt, utcOffsetSeconds, listenedMs, durationMs, completed, skipped, trackId)
}

/** The listen in progress, saved every few seconds so a crash or a killed app loses almost nothing. */
@Entity(tableName = "open_listen")
data class OpenListenEntity(@PrimaryKey val slot: Int = 0, val json: String, val savedAt: Long)

@Entity(tableName = "daily_recaps")
data class DailyRecapEntity(@PrimaryKey val date: String, val json: String, val updatedAt: Long)

/** First day each artist/track/album/genre was heard (discoveries and achievements). */
@Entity(tableName = "first_heard", primaryKeys = ["kind", "key"])
data class FirstHeardEntity(val kind: String, val key: String, val date: String)

/** Completed years, stored once and never recalculated. */
@Entity(tableName = "yearly_recaps")
data class YearlyRecapEntity(@PrimaryKey val year: Int, val json: String, val finalizedAt: Long)

@Entity(tableName = "achievements")
data class AchievementEntity(@PrimaryKey val id: String, val unlockedDate: String, val unlockedAt: Long, val seen: Boolean = false)

@Entity(tableName = "scrobble_queue", indices = [Index(value = ["service", "listenId"], unique = true), Index(value = ["service", "state", "nextAttemptAt"])])
data class ScrobbleQueueEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val service: String,
    val listenId: String,
    val artist: String,
    val track: String,
    val album: String?,
    val albumArtist: String?,
    val durationMs: Long,
    val trackNumber: Int?,
    val timestampSec: Long,
    /** 0 = waiting, 1 = sent, 2 = rejected by the service. */
    val state: Int = 0,
    val attempts: Int = 0,
    val nextAttemptAt: Long = 0,
    val lastError: String? = null,
)

/** Measured loudness for normalisation; tied to the file identity so a changed file is re-measured. */
@Entity(
    tableName = "track_loudness",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
)
data class TrackLoudnessEntity(
    @PrimaryKey val trackId: Long,
    val integratedLufs: Double,
    val truePeakDb: Double,
    val samplePeakDb: Double,
    val version: Int,
    val fileSize: Long,
    val fileModified: Long,
    val measuredAt: Long,
)

/** The user's own gain correction for a track (dB, added to the automatic one). Kept until reset. */
@Entity(
    tableName = "track_gain",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
)
data class TrackGainEntity(
    @PrimaryKey val trackId: Long,
    val manualDb: Double,
    val updatedAt: Long,
)

data class DayTotal(val localDate: String, val ms: Long)

data class DayCount(val localDate: String, val n: Int)

@Dao
interface ListenDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insert(l: ListenEntity): Long

    @Query("SELECT * FROM listens WHERE localDate = :date")
    suspend fun onDate(date: String): List<ListenEntity>

    @Query("SELECT * FROM listens WHERE startedAt >= :since ORDER BY startedAt")
    suspend fun since(since: Long): List<ListenEntity>

    @Query("SELECT * FROM listens ORDER BY startedAt")
    suspend fun all(): List<ListenEntity>

    @Query("SELECT COUNT(*) FROM listens")
    fun observeCount(): Flow<Int>

    @Query("SELECT COUNT(*) FROM listens")
    suspend fun count(): Int

    @Query("SELECT localDate, SUM(listenedMs) AS ms FROM listens GROUP BY localDate")
    suspend fun dailyTotals(): List<DayTotal>

    /** Qualified plays per day: not a skip, and completed or heard for min(30 s, half the song). */
    @Query(
        "SELECT localDate, COUNT(*) AS n FROM listens WHERE skipped = 0 AND (completed = 1 OR listenedMs >= " +
            "MIN(30000, CASE WHEN durationMs > 0 THEN durationMs / 2 ELSE 30000 END)) GROUP BY localDate",
    )
    suspend fun dailyPlays(): List<DayCount>

    /** Seamless loop passes per day (each listen record after a loop jump is one pass). */
    @Query("SELECT localDate, COUNT(*) AS n FROM listens WHERE loopPass > 0 GROUP BY localDate")
    suspend fun dailyLoopPasses(): List<DayCount>

    @Query("DELETE FROM listens")
    suspend fun clear()

    @Upsert
    suspend fun saveOpen(o: OpenListenEntity)

    @Query("SELECT * FROM open_listen WHERE slot = 0")
    suspend fun open(): OpenListenEntity?

    @Query("DELETE FROM open_listen")
    suspend fun clearOpen()
}

@Dao
interface RecapDao {
    @Upsert
    suspend fun upsertDay(d: DailyRecapEntity)

    @Query("SELECT * FROM daily_recaps WHERE date BETWEEN :from AND :to ORDER BY date")
    suspend fun days(from: String, to: String): List<DailyRecapEntity>

    @Query("SELECT * FROM daily_recaps ORDER BY date")
    suspend fun allDays(): List<DailyRecapEntity>

    @Query("SELECT MAX(updatedAt) FROM daily_recaps")
    fun observeLastUpdate(): Flow<Long?>

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertFirstHeard(f: List<FirstHeardEntity>)

    @Query("SELECT * FROM first_heard")
    suspend fun firstHeard(): List<FirstHeardEntity>

    @Query("UPDATE first_heard SET date = :date WHERE kind = :kind AND `key` = :key AND date > :date")
    suspend fun lowerFirstHeard(kind: String, key: String, date: String)

    /** Insert only: a finalised year is never overwritten. */
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertYear(y: YearlyRecapEntity): Long

    @Query("SELECT * FROM yearly_recaps ORDER BY year DESC")
    suspend fun years(): List<YearlyRecapEntity>

    @Query("SELECT * FROM yearly_recaps WHERE year = :year")
    suspend fun year(year: Int): YearlyRecapEntity?

    @Query("DELETE FROM daily_recaps")
    suspend fun clearDays()

    @Query("DELETE FROM first_heard")
    suspend fun clearFirstHeard()

    @Query("DELETE FROM yearly_recaps")
    suspend fun clearYears()

    @Transaction
    suspend fun clearDerived(includeYears: Boolean) {
        clearDays(); clearFirstHeard(); if (includeYears) clearYears()
    }
}

@Dao
interface AchievementDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun unlock(a: AchievementEntity): Long

    @Query("SELECT * FROM achievements")
    suspend fun all(): List<AchievementEntity>

    @Query("SELECT * FROM achievements")
    fun observeAll(): Flow<List<AchievementEntity>>

    @Query("UPDATE achievements SET seen = 1")
    suspend fun markAllSeen()

    @Query("DELETE FROM achievements")
    suspend fun clear()
}

@Dao
interface ScrobbleDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun enqueue(s: ScrobbleQueueEntity): Long

    @Query("SELECT * FROM scrobble_queue WHERE service = :service AND state = 0 AND nextAttemptAt <= :now ORDER BY timestampSec LIMIT :limit")
    fun due(service: String, now: Long, limit: Int): List<ScrobbleQueueEntity>

    @Query("UPDATE scrobble_queue SET state = 1, lastError = NULL WHERE id IN (:ids)")
    fun markSent(ids: List<Long>)

    @Query("UPDATE scrobble_queue SET attempts = :attempts, nextAttemptAt = :next, lastError = :error WHERE id IN (:ids)")
    fun markRetry(ids: List<Long>, attempts: Int, next: Long, error: String)

    @Query("UPDATE scrobble_queue SET state = 2, lastError = :error WHERE id IN (:ids)")
    fun markRejected(ids: List<Long>, error: String)

    @Query("SELECT COUNT(*) FROM scrobble_queue WHERE service = :service AND state = 0")
    fun observePending(service: String): Flow<Int>

    @Query("SELECT COUNT(*) FROM scrobble_queue WHERE service = :service AND state = 1")
    fun observeSent(service: String): Flow<Int>

    @Query("SELECT MIN(nextAttemptAt) FROM scrobble_queue WHERE state = 0")
    suspend fun nextDue(): Long?

    @Query("DELETE FROM scrobble_queue WHERE service = :service")
    suspend fun clear(service: String)

    @Query("DELETE FROM scrobble_queue WHERE state != 0 AND timestampSec < :beforeSec")
    suspend fun pruneFinished(beforeSec: Long)
}

@Dao
interface LoudnessDao {
    @Upsert
    suspend fun upsert(l: TrackLoudnessEntity)

    @Query("SELECT * FROM track_loudness WHERE trackId = :trackId")
    suspend fun forTrack(trackId: Long): TrackLoudnessEntity?

    @Query("SELECT l.* FROM track_loudness l JOIN tracks t ON t.id = l.trackId WHERE l.fileSize = t.sizeBytes AND l.fileModified = t.dateModified AND l.version = :version")
    suspend fun valid(version: Int): List<TrackLoudnessEntity>

    @Query("SELECT COUNT(*) FROM track_loudness l JOIN tracks t ON t.id = l.trackId WHERE t.available = 1 AND l.fileSize = t.sizeBytes AND l.fileModified = t.dateModified")
    fun observeMeasuredCount(): Flow<Int>

    @Query("SELECT t.id FROM tracks t LEFT JOIN track_loudness l ON l.trackId = t.id WHERE t.available = 1 AND t.playable = 1 AND (l.trackId IS NULL OR l.fileSize != t.sizeBytes OR l.fileModified != t.dateModified OR l.version < :version)")
    suspend fun unmeasured(version: Int): List<Long>

    @Upsert
    suspend fun setManual(g: TrackGainEntity)

    @Query("DELETE FROM track_gain WHERE trackId = :trackId")
    suspend fun clearManual(trackId: Long)

    @Query("SELECT * FROM track_gain")
    suspend fun allManual(): List<TrackGainEntity>
}

@Suppress("unused") private val colInfoUsed = ColumnInfo.BLOB
