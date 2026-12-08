package com.seemless.app.playback

import kotlinx.coroutines.flow.first
import android.app.PendingIntent
import android.content.Intent
import android.os.Bundle
import android.util.Base64
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaConstants
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionError
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import com.seemless.app.AppContainer
import com.seemless.app.MainActivity
import com.seemless.app.R
import com.seemless.app.SeemlessApp
import com.seemless.app.data.db.TrackEntity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Media3 library service: background playback, media notification, lock-screen and Bluetooth
 * controls, and the browsable library for Android Auto (Songs, Albums, Artists, Playlists,
 * Saved loops). It shares the same player and library as the phone UI.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaLibraryService() {

    private var session: MediaLibraryService.MediaLibrarySession? = null
    private val scope = MainScope()

    override fun onCreate() {
        super.onCreate()
        val c = (application as SeemlessApp).container
        val core = c.playback
        core.restoreIfNeeded()
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).putExtra(MainActivity.EXTRA_DESTINATION, "now_playing"),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        setMediaNotificationProvider(DefaultMediaNotificationProvider.Builder(this).build().apply { setSmallIcon(R.drawable.ic_notification) })
        session = MediaLibraryService.MediaLibrarySession.Builder(this, core.player, LibraryCallback(c, scope))
            .setSessionActivity(open)
            .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibraryService.MediaLibrarySession? = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        val p = session?.player
        if (p == null || !p.playWhenReady || p.mediaItemCount == 0) {
            scope.launch { (application as SeemlessApp).container.playback.saveNow(); stopSelf() }
        }
    }

    override fun onDestroy() {
        val c = (application as SeemlessApp).container
        c.appScope.launch { c.playback.saveNow() }
        session?.release()
        session = null
        scope.cancel()
        super.onDestroy()
    }
}

/** Browse tree and item resolution for Android Auto and other media browsers. */
@OptIn(UnstableApi::class)
private class LibraryCallback(private val c: AppContainer, private val scope: CoroutineScope) : MediaLibraryService.MediaLibrarySession.Callback {

    private fun <T> future(block: suspend () -> T): ListenableFuture<T> {
        val f = SettableFuture.create<T>()
        scope.launch {
            try { f.set(block()) } catch (t: Throwable) { f.setException(t) }
        }
        return f
    }

    private fun enc(s: String) = Base64.encodeToString(s.toByteArray(), Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    private fun dec(s: String) = String(Base64.decode(s, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))

    private val gridExtras = Bundle().apply {
        putInt(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_BROWSABLE, MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_GRID_ITEM)
        putInt(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_PLAYABLE, MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM)
    }

    override fun onGetLibraryRoot(
        session: MediaLibraryService.MediaLibrarySession, browser: MediaSession.ControllerInfo, params: MediaLibraryService.LibraryParams?,
    ): ListenableFuture<LibraryResult<MediaItem>> {
        val root = MediaItems.folder(ROOT, "Seemless")
        return SettableFuture.create<LibraryResult<MediaItem>>().apply { set(LibraryResult.ofItem(root, MediaLibraryService.LibraryParams.Builder().setExtras(gridExtras).build())) }
    }

    override fun onGetItem(session: MediaLibraryService.MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String): ListenableFuture<LibraryResult<MediaItem>> = future {
        val id = trackIdOf(mediaId)
        val t = id?.let { c.db.tracks().byId(it) }
        if (t != null) LibraryResult.ofItem(c.playback.item(t), null) else LibraryResult.ofError(SessionError.ERROR_BAD_VALUE)
    }

    override fun onGetChildren(
        session: MediaLibraryService.MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int,
        params: MediaLibraryService.LibraryParams?,
    ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> = future {
        val all = children(parentId)
        val from = (page * pageSize).coerceAtMost(all.size)
        val to = (from + pageSize).coerceAtMost(all.size)
        LibraryResult.ofItemList(ImmutableList.copyOf(all.subList(from, to)), params)
    }

    private suspend fun children(parentId: String): List<MediaItem> {
        val tracks = c.db.tracks()
        return when {
            parentId == ROOT -> listOf(
                MediaItems.folder(PLAYLISTS, "Playlists", type = MediaMetadata.MEDIA_TYPE_FOLDER_PLAYLISTS),
                MediaItems.folder(ARTISTS, "Artists", type = MediaMetadata.MEDIA_TYPE_FOLDER_ARTISTS),
                MediaItems.folder(ALBUMS, "Albums", type = MediaMetadata.MEDIA_TYPE_FOLDER_ALBUMS, extras = gridExtras),
                MediaItems.folder(SONGS, "Songs", type = MediaMetadata.MEDIA_TYPE_FOLDER_MIXED),
                MediaItems.folder(FAVORITES, "Favorite Songs", type = MediaMetadata.MEDIA_TYPE_FOLDER_MIXED),
                MediaItems.folder(LOOPS, "Loopable songs", type = MediaMetadata.MEDIA_TYPE_FOLDER_MIXED),
            )
            parentId == SONGS -> tracks.allAvailable().sortedBy { it.title.lowercase() }.take(MAX_ITEMS).map { trackItem(it, SONGS) }
            parentId == ALBUMS -> albumsList()
            parentId == ARTISTS -> tracks.allAvailable().mapNotNull { it.artist }.distinct().sortedBy { it.lowercase() }.take(MAX_ITEMS)
                .map { MediaItems.folder("artist:" + enc(it), it, type = MediaMetadata.MEDIA_TYPE_ARTIST) }
            parentId == PLAYLISTS -> c.db.playlists().playlists().map { MediaItems.folder("playlist:${it.id}", it.name, type = MediaMetadata.MEDIA_TYPE_PLAYLIST) } +
                (c.smart.custom.first() + com.seemless.core.library.SmartPlaylists.BUILT_IN).map { MediaItems.folder("smart:" + enc(it.id), it.name, type = MediaMetadata.MEDIA_TYPE_PLAYLIST) }
            parentId == FAVORITES -> listForParent(FAVORITES).map { trackItem(it, FAVORITES) }
            parentId.startsWith("smart:") -> listForParent(parentId).map { trackItem(it, parentId) }
            parentId == LOOPS -> savedLoopTracks().map { trackItem(it, LOOPS) }
            parentId.startsWith("album:") -> listForParent(parentId).map { trackItem(it, parentId) }
            parentId.startsWith("artist:") -> listForParent(parentId).map { trackItem(it, parentId) }
            parentId.startsWith("playlist:") -> listForParent(parentId).map { trackItem(it, parentId) }
            else -> emptyList()
        }
    }

    private suspend fun albumsList(): List<MediaItem> {
        val tracks = c.db.tracks().allAvailable().filter { !it.album.isNullOrBlank() }
        return tracks.groupBy { it.album!! to (it.albumArtist ?: it.artist ?: "") }.entries
            .sortedBy { it.key.first.lowercase() }.take(MAX_ITEMS)
            .map { (k, list) ->
                MediaItems.folder("album:" + enc(k.first + SEP + k.second), k.first, k.second.ifEmpty { null },
                    c.artwork.providerUri(list.first().id), MediaMetadata.MEDIA_TYPE_ALBUM)
            }
    }

    /** Songs that loop seamlessly now (saved or automatic loop, unchanged file, not unloopable). */
    private suspend fun savedLoopTracks(): List<TrackEntity> {
        val all = c.db.tracks().allAvailable()
        val ids = c.db.loops().loopableTrackIds(com.seemless.loopengine.LOOP_ALGORITHM_VERSION, c.settings.current().useDetectedLoopByDefault).toHashSet()
        return all.filter { it.id in ids && !it.unloopable }.sortedBy { it.title.lowercase() }.take(MAX_ITEMS)
    }

    private suspend fun listForParent(parentId: String): List<TrackEntity> = when {
        parentId == SONGS -> c.db.tracks().allAvailable().sortedBy { it.title.lowercase() }.take(MAX_ITEMS)
        parentId == LOOPS -> savedLoopTracks()
        parentId == FAVORITES -> c.db.tracks().favorites().take(MAX_ITEMS)
        parentId.startsWith("smart:") -> c.smart.get(dec(parentId.removePrefix("smart:")))?.let { c.smart.tracks(it) }.orEmpty().take(MAX_ITEMS)
        parentId.startsWith("album:") -> {
            val (album, artist) = dec(parentId.removePrefix("album:")).split(SEP, limit = 2).let { it[0] to it.getOrElse(1) { "" } }
            c.db.tracks().album(album, artist)
        }
        parentId.startsWith("artist:") -> {
            val artist = dec(parentId.removePrefix("artist:"))
            c.db.tracks().allAvailable().filter { it.artist == artist || it.albumArtist == artist }.sortedWith(compareBy({ it.album?.lowercase() }, { it.discNumber ?: 0 }, { it.trackNumber ?: 0 }))
        }
        parentId.startsWith("playlist:") -> parentId.removePrefix("playlist:").toLongOrNull()?.let { c.db.playlists().tracks(it) } ?: emptyList()
        else -> emptyList()
    }

    private fun trackItem(t: TrackEntity, parent: String) = MediaItems.track(t, c.artwork.providerUri(t.id), "t:${t.id}:$parent")

    private fun trackIdOf(mediaId: String): Long? =
        if (mediaId.startsWith("t:")) mediaId.removePrefix("t:").substringBefore(':').toLongOrNull() else mediaId.toLongOrNull()

    override fun onAddMediaItems(
        mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>,
    ): ListenableFuture<MutableList<MediaItem>> = future {
        mediaItems.mapNotNull { mi -> trackIdOf(mi.mediaId)?.let { c.db.tracks().byId(it) }?.let { c.playback.item(it) } }.toMutableList()
    }

    /**
     * Selecting a song in Android Auto plays its whole list (album, playlist, ...) from that song.
     * Voice requests ("play X on Seemless") arrive as a search query.
     */
    override fun onSetMediaItems(
        mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>, startIndex: Int, startPositionMs: Long,
    ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> = future {
        val single = mediaItems.singleOrNull()
        val query = single?.requestMetadata?.searchQuery
        when {
            single != null && single.mediaId.isEmpty() && query != null -> {
                val results = if (query.isBlank()) c.db.tracks().allAvailable().shuffled().take(100) else c.db.tracks().search(query)
                MediaSession.MediaItemsWithStartPosition(results.map { c.playback.item(it) }, 0, 0)
            }
            single != null && single.mediaId.startsWith("t:") -> {
                val id = trackIdOf(single.mediaId)
                val parent = single.mediaId.removePrefix("t:").substringAfter(':', "")
                val list = if (parent.isNotEmpty()) listForParent(parent) else emptyList()
                val idx = list.indexOfFirst { it.id == id }
                if (idx >= 0) MediaSession.MediaItemsWithStartPosition(list.map { c.playback.item(it) }, idx, startPositionMs)
                else MediaSession.MediaItemsWithStartPosition(listOfNotNull(id?.let { c.db.tracks().byId(it) }?.let { c.playback.item(it) }), 0, startPositionMs)
            }
            else -> {
                val resolved = mediaItems.mapNotNull { mi -> trackIdOf(mi.mediaId)?.let { c.db.tracks().byId(it) }?.let { c.playback.item(it) } }
                MediaSession.MediaItemsWithStartPosition(resolved, startIndex.coerceAtLeast(0), startPositionMs)
            }
        }
    }

    override fun onSearch(
        session: MediaLibraryService.MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, params: MediaLibraryService.LibraryParams?,
    ): ListenableFuture<LibraryResult<Void>> = future {
        val n = c.db.tracks().search(query).size
        session.notifySearchResultChanged(browser, query, n, params)
        LibraryResult.ofVoid()
    }

    override fun onGetSearchResult(
        session: MediaLibraryService.MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, page: Int, pageSize: Int,
        params: MediaLibraryService.LibraryParams?,
    ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> = future {
        val all = c.db.tracks().search(query).map { MediaItems.track(it, c.artwork.providerUri(it.id)) }
        val from = (page * pageSize).coerceAtMost(all.size)
        LibraryResult.ofItemList(ImmutableList.copyOf(all.subList(from, (from + pageSize).coerceAtMost(all.size))), params)
    }

    companion object {
        const val ROOT = "root"
        const val SONGS = "songs"
        const val ALBUMS = "albums"
        const val ARTISTS = "artists"
        const val PLAYLISTS = "playlists"
        const val LOOPS = "loops"
        const val FAVORITES = "favorites"
        const val SEP = "\u001f"
        const val MAX_ITEMS = 500
    }
}
