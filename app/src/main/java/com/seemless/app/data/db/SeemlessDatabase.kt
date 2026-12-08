package com.seemless.app.data.db

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

@Database(
    entities = [
        TrackEntity::class,
        LoopAnalysisEntity::class,
        TransitionCandidateEntity::class,
        TransitionSelectionEntity::class,
        ScanJobEntity::class,
        ScanQueueEntity::class,
        PlaylistEntity::class,
        PlaylistEntryEntity::class,
        SavedQueueEntity::class,
        ArtworkEntity::class,
        ListenEntity::class,
        OpenListenEntity::class,
        DailyRecapEntity::class,
        FirstHeardEntity::class,
        YearlyRecapEntity::class,
        AchievementEntity::class,
        ScrobbleQueueEntity::class,
        TrackLoudnessEntity::class,
        LegacySectionLoopEntity::class,
    ],
    version = SeemlessDatabase.VERSION,
    exportSchema = true,
)
abstract class SeemlessDatabase : RoomDatabase() {
    abstract fun tracks(): TrackDao
    abstract fun loops(): LoopDao
    abstract fun scans(): ScanDao
    abstract fun playlists(): PlaylistDao
    abstract fun queue(): QueueDao
    abstract fun artwork(): ArtworkDao
    abstract fun listens(): ListenDao
    abstract fun recaps(): RecapDao
    abstract fun achievements(): AchievementDao
    abstract fun scrobbles(): ScrobbleDao
    abstract fun loudness(): LoudnessDao

    companion object {
        /**
         * 1 = Seemless 1.0 (section loops), 2 = Seemless 2.0 (withdrawn), 3 = Seemless 1.1.
         * Both earlier schemas migrate to 3; nothing is ever rebuilt destructively.
         */
        const val VERSION = 3
        const val NAME = "seemless.db"

        val MIGRATIONS: Array<Migration> = arrayOf(MIGRATION_1_3, MIGRATION_2_3)

        fun build(context: Context): SeemlessDatabase =
            Room.databaseBuilder(context, SeemlessDatabase::class.java, NAME)
                .addMigrations(*MIGRATIONS)
                .setJournalMode(RoomDatabase.JournalMode.WRITE_AHEAD_LOGGING)
                .build()
    }
}

/** Tables shared by both migrations to version 3. */
internal object Schema3 {
    fun createTransitionTables(db: SupportSQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `transition_analysis` (`trackId` INTEGER NOT NULL, `status` TEXT NOT NULL, `outcome` TEXT, " +
                "`introStartFrame` INTEGER, `contentEndFrame` INTEGER, `fadeOutStartFrame` INTEGER, `fadeInEndFrame` INTEGER, " +
                "`introTempoBpm` REAL, `introKey` TEXT, `endingKey` TEXT, `algorithmVersion` INTEGER, `analyzedAt` INTEGER, " +
                "`fileUri` TEXT, `fileSize` INTEGER, `fileModified` INTEGER, `fileHash` TEXT, `sampleRate` INTEGER, `channels` INTEGER, " +
                "`totalFrames` INTEGER, `tempoBpm` REAL, `tempoConfidence` REAL, `message` TEXT, `waveform` BLOB, `waveformHopSeconds` REAL, " +
                "`analysisMillis` INTEGER, `truncated` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`trackId`), " +
                "FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS `index_transition_analysis_status` ON `transition_analysis` (`status`)")
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `transition_candidates` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `trackId` INTEGER NOT NULL, " +
                "`rank` INTEGER NOT NULL, `sampleRate` INTEGER NOT NULL, `outStartFrame` INTEGER NOT NULL, `inStartFrame` INTEGER NOT NULL, " +
                "`crossfadeFrames` INTEGER NOT NULL, `shape` TEXT NOT NULL, `correlation` REAL NOT NULL, `quality` REAL NOT NULL, " +
                "`confidence` REAL NOT NULL, `beatMatched` INTEGER NOT NULL, `timbre` REAL NOT NULL, `harmony` REAL NOT NULL, " +
                "`loudness` REAL NOT NULL, `rhythm` REAL NOT NULL, `transients` REAL NOT NULL, `completeness` REAL NOT NULL, " +
                "`stereo` REAL NOT NULL, `clarity` REAL NOT NULL, `rendered` REAL NOT NULL, `skippedEndSeconds` REAL NOT NULL, " +
                "`skippedIntroSeconds` REAL NOT NULL, `explanation` TEXT NOT NULL, `algorithmVersion` INTEGER NOT NULL, " +
                "FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        )
        db.execSQL("CREATE UNIQUE INDEX IF NOT EXISTS `index_transition_candidates_trackId_rank` ON `transition_candidates` (`trackId`, `rank`)")
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `transition_selections` (`trackId` INTEGER NOT NULL, `selectionType` TEXT NOT NULL, " +
                "`candidateRank` INTEGER, `sampleRate` INTEGER NOT NULL, `outStartFrame` INTEGER NOT NULL, `inStartFrame` INTEGER NOT NULL, " +
                "`crossfadeFrames` INTEGER NOT NULL, `shape` TEXT NOT NULL, `correlation` REAL NOT NULL, `createdAt` INTEGER NOT NULL, " +
                "`algorithmVersion` INTEGER, `fileUri` TEXT NOT NULL, `fileSize` INTEGER NOT NULL, `fileModified` INTEGER NOT NULL, " +
                "`fileHash` TEXT, `trackDurationMs` INTEGER NOT NULL, `signatureOut` BLOB, `signatureIn` BLOB, `valid` INTEGER NOT NULL, " +
                "PRIMARY KEY(`trackId`), FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        )
    }

    fun createHistoryTables(db: SupportSQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `listens` (`id` TEXT NOT NULL, `trackId` INTEGER, `trackKey` TEXT NOT NULL, `title` TEXT NOT NULL, " +
                "`artist` TEXT, `album` TEXT, `albumArtist` TEXT, `genre` TEXT, `trackNumber` INTEGER, `startedAt` INTEGER NOT NULL, " +
                "`utcOffsetSeconds` INTEGER NOT NULL, `localDate` TEXT NOT NULL, `listenedMs` INTEGER NOT NULL, `durationMs` INTEGER NOT NULL, " +
                "`completed` INTEGER NOT NULL, `skipped` INTEGER NOT NULL, `loopPass` INTEGER NOT NULL, `platform` TEXT NOT NULL, PRIMARY KEY(`id`))",
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS `index_listens_startedAt` ON `listens` (`startedAt`)")
        db.execSQL("CREATE INDEX IF NOT EXISTS `index_listens_localDate` ON `listens` (`localDate`)")
        db.execSQL("CREATE INDEX IF NOT EXISTS `index_listens_trackId` ON `listens` (`trackId`)")
        db.execSQL("CREATE TABLE IF NOT EXISTS `open_listen` (`slot` INTEGER NOT NULL, `json` TEXT NOT NULL, `savedAt` INTEGER NOT NULL, PRIMARY KEY(`slot`))")
        db.execSQL("CREATE TABLE IF NOT EXISTS `daily_recaps` (`date` TEXT NOT NULL, `json` TEXT NOT NULL, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`date`))")
        db.execSQL("CREATE TABLE IF NOT EXISTS `first_heard` (`kind` TEXT NOT NULL, `key` TEXT NOT NULL, `date` TEXT NOT NULL, PRIMARY KEY(`kind`, `key`))")
        db.execSQL("CREATE TABLE IF NOT EXISTS `yearly_recaps` (`year` INTEGER NOT NULL, `json` TEXT NOT NULL, `finalizedAt` INTEGER NOT NULL, PRIMARY KEY(`year`))")
        db.execSQL("CREATE TABLE IF NOT EXISTS `achievements` (`id` TEXT NOT NULL, `unlockedDate` TEXT NOT NULL, `unlockedAt` INTEGER NOT NULL, `seen` INTEGER NOT NULL, PRIMARY KEY(`id`))")
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `scrobble_queue` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `service` TEXT NOT NULL, " +
                "`listenId` TEXT NOT NULL, `artist` TEXT NOT NULL, `track` TEXT NOT NULL, `album` TEXT, `albumArtist` TEXT, " +
                "`durationMs` INTEGER NOT NULL, `trackNumber` INTEGER, `timestampSec` INTEGER NOT NULL, `state` INTEGER NOT NULL, " +
                "`attempts` INTEGER NOT NULL, `nextAttemptAt` INTEGER NOT NULL, `lastError` TEXT)",
        )
        db.execSQL("CREATE UNIQUE INDEX IF NOT EXISTS `index_scrobble_queue_service_listenId` ON `scrobble_queue` (`service`, `listenId`)")
        db.execSQL("CREATE INDEX IF NOT EXISTS `index_scrobble_queue_service_state_nextAttemptAt` ON `scrobble_queue` (`service`, `state`, `nextAttemptAt`)")
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `track_loudness` (`trackId` INTEGER NOT NULL, `integratedLufs` REAL NOT NULL, `truePeakDb` REAL NOT NULL, " +
                "`samplePeakDb` REAL NOT NULL, `version` INTEGER NOT NULL, `fileSize` INTEGER NOT NULL, `fileModified` INTEGER NOT NULL, " +
                "`measuredAt` INTEGER NOT NULL, PRIMARY KEY(`trackId`), FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        )
    }

    /**
     * The 1.0/2.0 `listening_events` become `listens` (the new source of truth). The UTC offset of
     * the device's zone at each listen's time is recorded (the old table stored only local hour);
     * daily recaps are rebuilt from the listens on first use.
     */
    fun moveListeningEvents(db: SupportSQLiteDatabase) {
        val zone = ZoneId.systemDefault()
        db.query(
            "SELECT e.trackId, e.startedAt, e.listenedMs, e.durationMs, e.completed, e.skipped, t.title, t.artist, t.album, t.albumArtist, " +
                "t.genre, t.trackNumber, t.quickHash FROM listening_events e LEFT JOIN tracks t ON t.id = e.trackId ORDER BY e.startedAt",
        ).use { c ->
            while (c.moveToNext()) {
                val startedAt = c.getLong(1)
                val offset = zone.rules.getOffset(Instant.ofEpochMilli(startedAt))
                val artist = c.getString(7); val title = c.getString(6) ?: "Unknown title"
                val v = ContentValues().apply {
                    put("id", UUID.randomUUID().toString())
                    put("trackId", c.getLong(0))
                    put("trackKey", c.getString(12) ?: com.seemless.core.text.TextKey.track(artist, title))
                    put("title", title); put("artist", artist); put("album", c.getString(8)); put("albumArtist", c.getString(9))
                    put("genre", c.getString(10)); if (!c.isNull(11)) put("trackNumber", c.getInt(11))
                    put("startedAt", startedAt); put("utcOffsetSeconds", offset.totalSeconds)
                    put("localDate", Instant.ofEpochMilli(startedAt).atOffset(offset).toLocalDate().toString())
                    put("listenedMs", c.getLong(2)); put("durationMs", c.getLong(3))
                    put("completed", c.getInt(4)); put("skipped", c.getInt(5)); put("loopPass", 0); put("platform", "android")
                }
                db.insert("listens", SQLiteDatabase.CONFLICT_IGNORE, v)
            }
        }
        db.execSQL("DROP TABLE IF EXISTS `listening_events`")
    }

    /**
     * Section loops the user saved in 1.0 are kept in `legacy_section_loops` (never read for
     * playback); the old automatic section-loop analyses and candidates are dropped.
     */
    fun retireSectionLoopTables(db: SupportSQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `legacy_section_loops` (`trackId` INTEGER NOT NULL, `selectionType` TEXT NOT NULL, `startFrame` INTEGER NOT NULL, " +
                "`endFrame` INTEGER NOT NULL, `sampleRate` INTEGER NOT NULL, `crossfadeMs` INTEGER NOT NULL, `createdAt` INTEGER NOT NULL, PRIMARY KEY(`trackId`))",
        )
        db.execSQL(
            "INSERT OR IGNORE INTO `legacy_section_loops` (trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, createdAt) " +
                "SELECT trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, createdAt FROM `loop_selections`",
        )
        db.execSQL("DROP TABLE IF EXISTS `loop_selections`")
        db.execSQL("DROP TABLE IF EXISTS `loop_candidates`")
        db.execSQL("DROP TABLE IF EXISTS `loop_analysis`")
    }
}

/**
 * 1.0 → 1.1. Seemless 1.0 found internal SECTION loops; 1.1 joins the END of a song to its BEGINNING.
 * Section-loop data is never reinterpreted as a transition: saved section loops are kept in
 * legacy_section_loops, which nothing reads for playback. Every track starts without a transition analysis.
 */
val MIGRATION_1_3 = object : Migration(1, 3) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `unloopable` INTEGER NOT NULL DEFAULT 0")
        Schema3.retireSectionLoopTables(db)
        Schema3.createTransitionTables(db)
        Schema3.createHistoryTables(db)
        Schema3.moveListeningEvents(db)
    }
}

/**
 * 2.0 (withdrawn) → 1.1. 2.0's automatic analyses were made with a beat tracker that failed on real
 * recordings, so they are discarded and re-analysed; transitions the user made or chose by hand
 * (MANUAL) and plain-repeat choices are kept. 2.0's own copies of 1.0 section loops are retired the same way.
 */
val MIGRATION_2_3 = object : Migration(2, 3) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `unloopable` INTEGER NOT NULL DEFAULT 0")
        Schema3.retireSectionLoopTables(db)
        db.execSQL("DELETE FROM `transition_candidates`")
        db.execSQL("DELETE FROM `transition_selections` WHERE selectionType NOT IN ('MANUAL', 'PLAIN_REPEAT')")
        Schema3.createTransitionTables(db) // creates transition_analysis; the other two already exist
        Schema3.createHistoryTables(db)
        Schema3.moveListeningEvents(db)
    }
}

/** A section loop saved by Seemless 1.0. Kept so the user's data is not lost; never used for playback. */
@androidx.room.Entity(tableName = "legacy_section_loops")
data class LegacySectionLoopEntity(
    @androidx.room.PrimaryKey val trackId: Long,
    val selectionType: String,
    val startFrame: Long,
    val endFrame: Long,
    val sampleRate: Int,
    val crossfadeMs: Int,
    val createdAt: Long,
)
