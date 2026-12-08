package com.seemless.app.data.db

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.PrimaryKey

/**
 * A track in the library. Rows are never deleted when a file disappears: they are marked
 * unavailable so that loops, statistics and playlist entries can be reconnected if the file
 * reappears under another URI (moved/renamed), identified by size + quick content hash.
 */
@Entity(
    tableName = "tracks",
    indices = [
        Index(value = ["uri"], unique = true),
        Index("album"), Index("artist"), Index("genre"), Index("folder"),
        Index(value = ["sizeBytes", "quickHash"]),
        Index("available"),
    ],
)
data class TrackEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val uri: String,
    val mediaStoreId: Long?,
    val displayName: String,
    /** Relative folder path, e.g. "Music/Ambient/". */
    val folder: String,
    val title: String,
    val artist: String?,
    val album: String?,
    val albumArtist: String?,
    val trackNumber: Int?,
    val discNumber: Int?,
    val year: Int?,
    val genre: String?,
    val composer: String?,
    val durationMs: Long,
    val sizeBytes: Long,
    /** Last-modified time in milliseconds. */
    val dateModified: Long,
    val dateAdded: Long,
    val mimeType: String?,
    val codec: String?,
    val sampleRate: Int?,
    val bitDepth: Int?,
    val channels: Int?,
    val bitrate: Int?,
    val quickHash: String?,
    val hasEmbeddedArt: Boolean,
    /** False when no decoder on this device can play the file (checked during the library scan). */
    val playable: Boolean = true,
    val unsupportedReason: String? = null,
    /** Library source: MEDIASTORE or SAF. */
    val source: String = "MEDIASTORE",
    val available: Boolean = true,
    val skipCount: Int = 0,
    val playCount: Int = 0,
    val lastPlayedAt: Long? = null,
    val preferredLyricsSource: String? = null,
    val lastScannedAt: Long = 0,
    /** The user marked this track to always play to its end (never looped). */
    @ColumnInfo(defaultValue = "0") val unloopable: Boolean = false,
    /** Personal marks: favourite, 0-5 stars (0 = not rated), disliked. */
    @ColumnInfo(defaultValue = "0") val favorite: Boolean = false,
    @ColumnInfo(defaultValue = "0") val rating: Int = 0,
    @ColumnInfo(defaultValue = "0") val disliked: Boolean = false,
    /** ReplayGain tags read from the file (dB), used when present instead of Seemless's own measurement if the user chooses. */
    val rgTrackGain: Double? = null,
    val rgAlbumGain: Double? = null,
    val rgTrackPeak: Double? = null,
    val rgAlbumPeak: Double? = null,
    /** Embedded lyrics present (null: not known yet, e.g. tracks scanned before 1.1). */
    val hasLyrics: Boolean? = null,
) {
    val displayArtist: String get() = artist?.takeIf { it.isNotBlank() } ?: "Unknown Artist"
    val displayAlbum: String get() = album?.takeIf { it.isNotBlank() } ?: "Unknown Album"
    val albumKey: String get() = albumKeyOf(album, albumArtist ?: artist)

    companion object {
        fun albumKeyOf(album: String?, artist: String?) = "${album.orEmpty().lowercase().trim()}\u001f${artist.orEmpty().lowercase().trim()}"
    }
}

@Entity(
    tableName = "loop_analysis",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("status")],
)
data class LoopAnalysisEntity(
    @PrimaryKey val trackId: Long,
    /** [com.seemless.core.scan.AnalysisStatus] name. */
    val status: String,
    val algorithmVersion: Int? = null,
    val analyzedAt: Long? = null,
    val fileUri: String? = null,
    val fileSize: Long? = null,
    val fileModified: Long? = null,
    val fileHash: String? = null,
    val sampleRate: Int? = null,
    val channels: Int? = null,
    val totalFrames: Long? = null,
    val tempoBpm: Double? = null,
    val tempoConfidence: Double? = null,
    val message: String? = null,
    @ColumnInfo(typeAffinity = ColumnInfo.BLOB) val waveform: ByteArray? = null,
    val waveformHopSeconds: Double? = null,
    val analysisMillis: Long? = null,
    val truncated: Boolean = false,
    val updatedAt: Long = System.currentTimeMillis(),
    /** Song length for the 70 % rule, in frames at [sampleRate] (trailing silence excluded). */
    val usableFrames: Long? = null,
    /** The thorough search was used. */
    @ColumnInfo(defaultValue = "0") val exhaustive: Boolean = false,
) {
    override fun equals(other: Any?) = other is LoopAnalysisEntity && other.trackId == trackId && other.status == status && other.updatedAt == updatedAt
    override fun hashCode() = (trackId * 31 + updatedAt).hashCode()
}

@Entity(
    tableName = "loop_candidates",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index(value = ["trackId", "rank"], unique = true)],
)
data class LoopCandidateEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val trackId: Long,
    val rank: Int,
    val startFrame: Long,
    val endFrame: Long,
    val sampleRate: Int,
    val score: Double,
    val timbre: Double,
    val harmony: Double,
    val energy: Double,
    val seam: Double,
    val beat: Double,
    val lengthScore: Double,
    val penalty: Double,
    val correlation: Double,
    val crossfadeMs: Int,
    val beats: Int?,
    val explanation: String,
    val algorithmVersion: Int,
    /** Share of the usable song (0..1). */
    @ColumnInfo(defaultValue = "0") val coverage: Double = 0.0,
    @ColumnInfo(defaultValue = "0") val confidence: Double = 0.0,
) {
    val startMs: Long get() = startFrame * 1000 / sampleRate
    val endMs: Long get() = endFrame * 1000 / sampleRate
    val durationMs: Long get() = endMs - startMs
}

/**
 * The loop the user chose (or created) for a track. This is the source of truth for playback and
 * is never overwritten by automatic analysis when the type is MANUAL.
 */
@Entity(
    tableName = "loop_selections",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
)
data class LoopSelectionEntity(
    @PrimaryKey val trackId: Long,
    /** [com.seemless.core.identity.LoopSelectionType] name. */
    val selectionType: String,
    val candidateRank: Int?,
    val startFrame: Long,
    val endFrame: Long,
    val sampleRate: Int,
    val crossfadeMs: Int,
    val correlation: Double,
    val createdAt: Long,
    val algorithmVersion: Int?,
    val fileUri: String,
    val fileSize: Long,
    val fileModified: Long,
    val fileHash: String?,
    val trackDurationMs: Long,
    @ColumnInfo(typeAffinity = ColumnInfo.BLOB) val signatureA: ByteArray?,
    @ColumnInfo(typeAffinity = ColumnInfo.BLOB) val signatureB: ByteArray?,
    /** False when the file changed and the loop could not be verified; it is then not applied. */
    val valid: Boolean = true,
    /** Share of the usable song when saved (null for loops saved before 1.2). Below 70 % the loop is kept but not played. */
    val coverage: Double? = null,
) {
    val startMs: Long get() = startFrame * 1000 / sampleRate
    val endMs: Long get() = endFrame * 1000 / sampleRate
    val durationMs: Long get() = endMs - startMs

    override fun equals(other: Any?) = other is LoopSelectionEntity && other.trackId == trackId && other.startFrame == startFrame &&
        other.endFrame == endFrame && other.selectionType == selectionType && other.valid == valid && other.createdAt == createdAt
    override fun hashCode() = (trackId * 31 + startFrame * 17 + endFrame).hashCode()
}

@Entity(tableName = "scan_jobs")
data class ScanJobEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    /** LIBRARY, FOLDER, ALBUM, TRACKS. */
    val scope: String,
    val scopeLabel: String,
    /** [com.seemless.core.scan.ScanMode] name. */
    val mode: String,
    /** RUNNING, PAUSED, DEFERRED, CANCELLED, COMPLETED. */
    val state: String,
    val userInitiated: Boolean,
    val createdAt: Long,
    val updatedAt: Long,
    val pauseReason: String? = null,
    val processedCount: Int = 0,
    val processingMs: Long = 0,
)

@Entity(
    tableName = "scan_queue",
    primaryKeys = ["jobId", "trackId"],
    foreignKeys = [
        ForeignKey(entity = ScanJobEntity::class, parentColumns = ["id"], childColumns = ["jobId"], onDelete = ForeignKey.CASCADE),
        ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [Index(value = ["jobId", "state", "position"]), Index("trackId")],
)
data class ScanQueueEntity(
    val jobId: Long,
    val trackId: Long,
    val position: Int,
    /** PENDING, RUNNING, DONE. */
    val state: String,
    val attempts: Int = 0,
)

/** A user-made smart playlist (rules as JSON, see SmartPlaylists). Built-in ones live in code. */
@Entity(tableName = "smart_playlists")
data class SmartPlaylistEntity(
    @PrimaryKey val id: String,
    val json: String,
    val updatedAt: Long,
)

@Entity(tableName = "playlists")
data class PlaylistEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val name: String,
    val createdAt: Long,
    val updatedAt: Long,
)

@Entity(
    tableName = "playlist_entries",
    foreignKeys = [
        ForeignKey(entity = PlaylistEntity::class, parentColumns = ["id"], childColumns = ["playlistId"], onDelete = ForeignKey.CASCADE),
        ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [Index(value = ["playlistId", "position"]), Index("trackId")],
)
data class PlaylistEntryEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val playlistId: Long,
    val trackId: Long,
    val position: Int,
)

@Entity(
    tableName = "saved_queue",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("trackId")],
)
data class SavedQueueEntity(
    @PrimaryKey val position: Int,
    val trackId: Long,
    /** Position before shuffling, so turning shuffle off restores the original order. */
    val originalPosition: Int,
)

@Entity(tableName = "artwork")
data class ArtworkEntity(
    /** [TrackEntity.albumKey]. */
    @PrimaryKey val albumKey: String,
    /** Absolute path of the cached image, or null for a remembered "not found online". */
    val filePath: String?,
    /** EMBEDDED, MANUAL, ONLINE, ONLINE_MISS. */
    val source: String,
    val updatedAt: Long,
)

/** A favourite artist or album (songs keep their own flag in [TrackEntity.favorite]). */
@Entity(tableName = "favorite_groups", primaryKeys = ["kind", "key"])
data class FavoriteGroupEntity(
    /** ARTIST or ALBUM. */
    val kind: String,
    /** Normalised artist name or album key. */
    val key: String,
    val createdAt: Long,
)

/** Cached AutoMix analysis of one track (tempo, beat grid, sections), reused until the file changes. */
@Entity(
    tableName = "mix_analysis",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
)
data class MixAnalysisEntity(
    @PrimaryKey val trackId: Long,
    val algorithmVersion: Int,
    val fileSize: Long,
    val fileModified: Long,
    val json: String,
    val analyzedAt: Long,
)

/** A copy of a music file taken before Seemless edited its tags, so the edit can be undone. */
@Entity(tableName = "tag_backups")
data class TagBackupEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val trackId: Long,
    val uri: String,
    /** Absolute path of the copy in the app's private storage. */
    val backupPath: String,
    /** JSON of the fields that were changed: old and new values. */
    val changes: String,
    val createdAt: Long,
    /** Set when the edit was undone. */
    val restoredAt: Long? = null,
)
