package com.seemless.app.data.db

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

@Database(
    entities = [
        TrackEntity::class,
        LoopAnalysisEntity::class,
        LoopCandidateEntity::class,
        LoopSelectionEntity::class,
        TransitionCandidateEntity::class,
        TransitionSelectionEntity::class,
        ScanJobEntity::class,
        ScanQueueEntity::class,
        PlaylistEntity::class,
        PlaylistEntryEntity::class,
        ListeningEventEntity::class,
        SavedQueueEntity::class,
        ArtworkEntity::class,
    ],
    version = SeemlessDatabase.VERSION,
    exportSchema = true,
)
abstract class SeemlessDatabase : RoomDatabase() {
    abstract fun tracks(): TrackDao
    abstract fun loops(): LoopDao
    abstract fun scans(): ScanDao
    abstract fun playlists(): PlaylistDao
    abstract fun stats(): StatsDao
    abstract fun queue(): QueueDao
    abstract fun artwork(): ArtworkDao

    companion object {
        const val VERSION = 2
        const val NAME = "seemless.db"

        /**
         * Explicit migrations. Version 1 is the first released schema; future schema changes must add
         * a Migration here (validated by MigrationTest against the exported JSON schemas) rather than
         * falling back to a destructive rebuild, because saved loops are user data.
         */
        val MIGRATIONS: Array<Migration> = arrayOf(MIGRATION_1_2)

        fun build(context: Context): SeemlessDatabase =
            Room.databaseBuilder(context, SeemlessDatabase::class.java, NAME)
                .addMigrations(*MIGRATIONS)
                .setJournalMode(RoomDatabase.JournalMode.WRITE_AHEAD_LOGGING)
                .build()
    }
}

/**
 * 1 → 2: Seemless 1.0 detected internal SECTION loops; 2.0 joins the END of a song to its BEGINNING.
 * Old section-loop timestamps are never reinterpreted as transitions: their tables stay as they are
 * (legacy, unused for playback), every old analysis is marked as needing a new (full-song)
 * analysis, and new tables hold the transitions.
 */
val MIGRATION_1_2 = object : Migration(1, 2) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE loop_analysis ADD COLUMN kind TEXT NOT NULL DEFAULT 'LEGACY_SECTION'")
        for (col in listOf("outcome TEXT", "introStartFrame INTEGER", "contentEndFrame INTEGER", "fadeOutStartFrame INTEGER",
            "fadeInEndFrame INTEGER", "introTempoBpm REAL", "introKey TEXT", "endingKey TEXT")) {
            db.execSQL("ALTER TABLE loop_analysis ADD COLUMN $col")
        }
        db.execSQL(
            "UPDATE loop_analysis SET status = 'NEEDS_REANALYSIS', message = 'Analysed by Seemless 1.0 for section loops; " +
                "full-song transitions need a new analysis.' WHERE status IN ('COMPLETED', 'NO_LOOP', 'FAILED')",
        )
        db.execSQL("UPDATE loop_analysis SET status = 'NOT_ANALYZED' WHERE status IN ('WAITING', 'ANALYZING')")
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
}
