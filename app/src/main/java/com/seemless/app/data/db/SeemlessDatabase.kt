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
        LoopCandidateEntity::class,
        LoopSelectionEntity::class,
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
        TrackGainEntity::class,
        SmartPlaylistEntity::class,
        FavoriteGroupEntity::class,
        MixAnalysisEntity::class,
        TagBackupEntity::class,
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
    abstract fun smart(): SmartPlaylistDao
    abstract fun mixes(): MixDao
    abstract fun favorites(): FavoriteDao
    abstract fun tagBackups(): TagBackupDao

    companion object {
        /**
         * 1 = Seemless 1.0, 2 = Seemless 2.0 (withdrawn), 3 = Seemless 1.1 (1.0's section loops).
         * Both earlier schemas migrate to 3; nothing is ever rebuilt destructively.
         * 4 = Seemless 1.2 (Smart Loop with the 70 % rule, AutoMix cache, favourite artists/albums, tag backups).
         */
        const val VERSION = 4
        const val NAME = "seemless.db"

        val MIGRATIONS: Array<Migration> = arrayOf(MIGRATION_1_3, MIGRATION_2_3, MIGRATION_3_4)

        fun build(context: Context): SeemlessDatabase =
            Room.databaseBuilder(context, SeemlessDatabase::class.java, NAME)
                .addMigrations(*MIGRATIONS)
                .setJournalMode(RoomDatabase.JournalMode.WRITE_AHEAD_LOGGING)
                .build()
    }
}

/** Tables shared by both migrations to version 3. */
internal object Schema3 {
    fun addTrackMarks(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `hasLyrics` INTEGER")
        db.execSQL("CREATE TABLE IF NOT EXISTS `smart_playlists` (`id` TEXT NOT NULL, `json` TEXT NOT NULL, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`id`))")
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `favorite` INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `rating` INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `disliked` INTEGER NOT NULL DEFAULT 0")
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
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `track_gain` (`trackId` INTEGER NOT NULL, `manualDb` REAL NOT NULL, `updatedAt` INTEGER NOT NULL, " +
                "PRIMARY KEY(`trackId`), FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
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

}

/**
 * 1.0 → 1.1. The loop tables are unchanged, so every loop the user saved or chose in 1.0 keeps
 * playing exactly as before; 1.1 adds the unloopable flag, listening history, recaps, achievements,
 * scrobbling and loudness tables.
 */
val MIGRATION_1_3 = object : Migration(1, 3) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `unloopable` INTEGER NOT NULL DEFAULT 0")
        Schema3.addTrackMarks(db)
        Schema3.createHistoryTables(db)
        Schema3.moveListeningEvents(db)
    }
}

/**
 * 2.0 (withdrawn) → 1.1. 2.0 kept 1.0's section loops (loop_candidates and loop_selections have the
 * 1.0 layout) and added full-song transitions. The section loops stay; 2.0's full-song data is
 * dropped. loop_analysis is rebuilt in the 1.0 layout keeping only the section-loop analyses.
 */
val MIGRATION_2_3 = object : Migration(2, 3) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `unloopable` INTEGER NOT NULL DEFAULT 0")
        Schema3.addTrackMarks(db)
        db.execSQL("DROP TABLE IF EXISTS `transition_candidates`")
        db.execSQL("DROP TABLE IF EXISTS `transition_selections`")
        db.execSQL(
            "CREATE TABLE `loop_analysis_new` (`trackId` INTEGER NOT NULL, `status` TEXT NOT NULL, `algorithmVersion` INTEGER, `analyzedAt` INTEGER, " +
                "`fileUri` TEXT, `fileSize` INTEGER, `fileModified` INTEGER, `fileHash` TEXT, `sampleRate` INTEGER, `channels` INTEGER, " +
                "`totalFrames` INTEGER, `tempoBpm` REAL, `tempoConfidence` REAL, `message` TEXT, `waveform` BLOB, `waveformHopSeconds` REAL, " +
                "`analysisMillis` INTEGER, `truncated` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`trackId`), " +
                "FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        )
        val cols = "trackId, status, algorithmVersion, analyzedAt, fileUri, fileSize, fileModified, fileHash, sampleRate, channels, totalFrames, " +
            "tempoBpm, tempoConfidence, message, waveform, waveformHopSeconds, analysisMillis, truncated, updatedAt"
        db.execSQL("INSERT INTO `loop_analysis_new` ($cols) SELECT $cols FROM `loop_analysis` WHERE `kind` = 'LEGACY_SECTION'")
        // songs whose only analysis was a full-song one are simply not analysed for loops yet
        db.execSQL("DROP TABLE `loop_analysis`")
        db.execSQL("ALTER TABLE `loop_analysis_new` RENAME TO `loop_analysis`")
        db.execSQL("CREATE INDEX IF NOT EXISTS `index_loop_analysis_status` ON `loop_analysis` (`status`)")
        Schema3.createHistoryTables(db)
        Schema3.moveListeningEvents(db)
    }
}

/**
 * 1.1 → 1.2. Smart Loop (algorithm 2) only accepts loops of at least 70 % of the song, so the 1.0/1.1
 * analyses are marked for reanalysis and their cached recommendations removed (they are recomputed).
 * Loops the user saved or chose are kept untouched; the app does not play one that covers less than
 * 70 % of the song, but it stays in the database.
 */
val MIGRATION_3_4 = object : Migration(3, 4) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE `loop_analysis` ADD COLUMN `usableFrames` INTEGER")
        db.execSQL("ALTER TABLE `loop_analysis` ADD COLUMN `exhaustive` INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE `loop_candidates` ADD COLUMN `coverage` REAL NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE `loop_candidates` ADD COLUMN `confidence` REAL NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE `loop_selections` ADD COLUMN `coverage` REAL")
        db.execSQL("DELETE FROM `loop_candidates` WHERE `algorithmVersion` < 2")
        db.execSQL(
            "UPDATE `loop_analysis` SET `status` = 'NEEDS_REANALYSIS', `message` = 'Smart Loop now looks for loops of at least 70 % of the song.' " +
                "WHERE IFNULL(`algorithmVersion`, 0) < 2 AND `status` IN ('COMPLETED', 'NO_LOOP')",
        )
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `rgTrackGain` REAL")
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `rgAlbumGain` REAL")
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `rgTrackPeak` REAL")
        db.execSQL("ALTER TABLE `tracks` ADD COLUMN `rgAlbumPeak` REAL")
        db.execSQL("CREATE TABLE IF NOT EXISTS `favorite_groups` (`kind` TEXT NOT NULL, `key` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, PRIMARY KEY(`kind`, `key`))")
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `mix_analysis` (`trackId` INTEGER NOT NULL, `algorithmVersion` INTEGER NOT NULL, `fileSize` INTEGER NOT NULL, " +
                "`fileModified` INTEGER NOT NULL, `json` TEXT NOT NULL, `analyzedAt` INTEGER NOT NULL, PRIMARY KEY(`trackId`), " +
                "FOREIGN KEY(`trackId`) REFERENCES `tracks`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        )
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS `tag_backups` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `trackId` INTEGER NOT NULL, `uri` TEXT NOT NULL, " +
                "`backupPath` TEXT NOT NULL, `changes` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, `restoredAt` INTEGER)",
        )
    }
}
