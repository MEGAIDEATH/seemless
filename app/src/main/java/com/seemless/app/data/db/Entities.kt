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
    /** The user marked this track to always play to its end (never repeated). */
    @ColumnInfo(defaultValue = "0") val unloopable: Boolean = false,
) {
    val displayArtist: String get() = artist?.takeIf { it.isNotBlank() } ?: "Unknown Artist"
    val displayAlbum: String get() = album?.takeIf { it.isNotBlank() } ?: "Unknown Album"
    val albumKey: String get() = albumKeyOf(album, albumArtist ?: artist)

    companion object {
        fun albumKeyOf(album: String?, artist: String?) = "${album.orEmpty().lowercase().trim()}\u001f${artist.orEmpty().lowercase().trim()}"
    }
}

@Entity(
    tableName = "transition_analysis",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("status")],
)
data class LoopAnalysisEntity(
    @PrimaryKey val trackId: Long,
    /** [com.seemless.core.scan.AnalysisStatus] name. */
    val status: String,
    /** [com.seemless.loopengine.TransitionOutcome] name for full-song results. */
    val outcome: String? = null,
    val introStartFrame: Long? = null,
    val contentEndFrame: Long? = null,
    val fadeOutStartFrame: Long? = null,
    val fadeInEndFrame: Long? = null,
    val introTempoBpm: Double? = null,
    val introKey: String? = null,
    val endingKey: String? = null,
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
) {
    override fun equals(other: Any?) = other is LoopAnalysisEntity && other.trackId == trackId && other.status == status && other.updatedAt == updatedAt
    override fun hashCode() = (trackId * 31 + updatedAt).hashCode()

    /** Every row of this table describes the end-to-start transition analysis (version 1.1+). */
    val isFullSong: Boolean get() = true
}

/** One recommended end → beginning transition for a track (rank 0 is the best). */
@Entity(
    tableName = "transition_candidates",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index(value = ["trackId", "rank"], unique = true)],
)
data class TransitionCandidateEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val trackId: Long,
    val rank: Int,
    val sampleRate: Int,
    /** Where the ending starts to give way (frames). */
    val outStartFrame: Long,
    /** Where the introduction enters on repetitions (frames). */
    val inStartFrame: Long,
    val crossfadeFrames: Int,
    /** [com.seemless.loopengine.FadeShape] name. */
    val shape: String,
    val correlation: Double,
    val quality: Double,
    val confidence: Double,
    val beatMatched: Boolean,
    val timbre: Double,
    val harmony: Double,
    val loudness: Double,
    val rhythm: Double,
    val transients: Double,
    val completeness: Double,
    val stereo: Double,
    val clarity: Double,
    val rendered: Double,
    val skippedEndSeconds: Double,
    val skippedIntroSeconds: Double,
    val explanation: String,
    val algorithmVersion: Int,
) {
    val outStartMs: Long get() = outStartFrame * 1000 / sampleRate
    val inStartMs: Long get() = inStartFrame * 1000 / sampleRate
    val crossfadeMs: Long get() = crossfadeFrames.toLong() * 1000 / sampleRate
}

/**
 * The transition the user chose or made for a track (or their choice of plain repeat). Source of
 * truth for playback; automatic analysis never overwrites it.
 */
@Entity(
    tableName = "transition_selections",
    foreignKeys = [ForeignKey(entity = TrackEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
)
data class TransitionSelectionEntity(
    @PrimaryKey val trackId: Long,
    /** [com.seemless.core.identity.LoopSelectionType] name: MANUAL, AUTO_SELECTED or PLAIN_REPEAT. */
    val selectionType: String,
    val candidateRank: Int?,
    val sampleRate: Int,
    val outStartFrame: Long,
    val inStartFrame: Long,
    val crossfadeFrames: Int,
    val shape: String,
    val correlation: Double,
    val createdAt: Long,
    val algorithmVersion: Int?,
    val fileUri: String,
    val fileSize: Long,
    val fileModified: Long,
    val fileHash: String?,
    val trackDurationMs: Long,
    /** Loudness fingerprints around the ending point and the introduction point. */
    @ColumnInfo(typeAffinity = ColumnInfo.BLOB) val signatureOut: ByteArray?,
    @ColumnInfo(typeAffinity = ColumnInfo.BLOB) val signatureIn: ByteArray?,
    /** False when the file changed and the transition could not be verified; it is then not applied. */
    val valid: Boolean = true,
) {
    val outStartMs: Long get() = outStartFrame * 1000 / sampleRate
    val inStartMs: Long get() = inStartFrame * 1000 / sampleRate
    val crossfadeMs: Long get() = crossfadeFrames.toLong() * 1000 / sampleRate

    override fun equals(other: Any?) = other is TransitionSelectionEntity && other.trackId == trackId && other.outStartFrame == outStartFrame &&
        other.inStartFrame == inStartFrame && other.crossfadeFrames == crossfadeFrames && other.selectionType == selectionType &&
        other.valid == valid && other.createdAt == createdAt
    override fun hashCode() = (trackId * 31 + outStartFrame * 17 + inStartFrame).hashCode()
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
