package com.seemless.app

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.memory.MemoryCache
import android.content.Context
import com.seemless.app.artwork.ArtworkRepository
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.library.LibraryScanner
import com.seemless.app.loop.LoopAnalysisRunner
import com.seemless.app.loop.LoopRepository
import com.seemless.app.lyrics.LyricsRepository
import com.seemless.app.playback.PlaybackCore
import com.seemless.app.scan.ScanManager
import com.seemless.app.stats.ListeningRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** Manual dependency container (one per process). Everything heavy is created lazily. */
class AppContainer(private val context: Context) {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    val db: SeemlessDatabase by lazy { SeemlessDatabase.build(context) }
    val settings by lazy { SettingsRepository(context) }
    val loops by lazy { LoopRepository(context, db, settings) }
    val loudness by lazy { com.seemless.app.loudness.LoudnessRepository(context, db, settings, appScope) }
    val analysisRunner by lazy { LoopAnalysisRunner(context, db, loops, loudness) }
    val library by lazy { LibraryScanner(context, db, settings, loops) { loudness.refreshInfo() } }
    val artwork by lazy { ArtworkRepository(context, db, settings) }
    val lyrics by lazy { LyricsRepository(context, db, settings) }
    val recaps by lazy { com.seemless.app.recap.RecapRepository(db) }
    val scrobbles by lazy { com.seemless.app.scrobble.ScrobbleRepository(context, db, settings) }
    val listening by lazy { ListeningRepository(db, settings, appScope, recaps, scrobbles) }
    val portability by lazy { com.seemless.app.portable.LoopPortability(context, db, loops) }
    val smart by lazy { com.seemless.app.smart.SmartPlaylistRepository(context, db, settings) }
    val mixes by lazy { com.seemless.app.mix.AutoMixRepository(context, db) }
    val artworkAccent by lazy { com.seemless.app.ui.theme.ArtworkAccent(this) }
    val metadata by lazy { com.seemless.app.metadata.MetadataRepository(context, db) }
    private val playbackLazy = lazy { PlaybackCore(context, this) }
    /** Created on the main thread on first access (the player is bound to the main looper). */
    val playback by playbackLazy
    /** True when audio is playing; never forces the playback stack into existence. */
    fun isPlaying(): Boolean = playbackLazy.isInitialized() && playback.engine.isPlaying
    val scanManager by lazy { ScanManager(context, db, settings) { isPlaying() } }
}

class SeemlessApp : Application(), ImageLoaderFactory {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
        container.appScope.launch {
            // An unfinished loop scan resumes on its own (subject to battery/playback rules).
            runCatching { container.scanManager.ensureScheduled() }
        }
    }

    /** Artwork comes from local files only; a bounded memory cache keeps bitmap use predictable. */
    override fun newImageLoader(): ImageLoader = ImageLoader.Builder(this)
        .memoryCache { MemoryCache.Builder(this).maxSizePercent(0.15).build() }
        .crossfade(true)
        .build()
}
