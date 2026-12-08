package com.seemless.app.data.db

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration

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
        const val VERSION = 1
        const val NAME = "seemless.db"

        /**
         * Explicit migrations. Version 1 is the first released schema; future schema changes must add
         * a Migration here (validated by MigrationTest against the exported JSON schemas) rather than
         * falling back to a destructive rebuild, because saved loops are user data.
         */
        val MIGRATIONS: Array<Migration> = emptyArray()

        fun build(context: Context): SeemlessDatabase =
            Room.databaseBuilder(context, SeemlessDatabase::class.java, NAME)
                .addMigrations(*MIGRATIONS)
                .setJournalMode(RoomDatabase.JournalMode.WRITE_AHEAD_LOGGING)
                .build()
    }
}
