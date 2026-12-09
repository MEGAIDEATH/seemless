package com.seemless.app.data.prefs

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.doublePreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.seemless.core.scan.ScanPerformanceMode
import com.seemless.core.scan.ScanPreferences
import com.seemless.core.shuffle.ShuffleMode
import com.seemless.core.shuffle.ShuffleSettings
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

enum class ThemeMode { SYSTEM, LIGHT, DARK }

/** How the visualizer draws the playing audio. */
enum class VisualizerStyle(val label: String) { BARS("Frequency bars"), SPECTRUM("Spectrum"), WAVEFORM("Waveform"), CIRCULAR("Circular"), AMBIENT("Ambient") }

/** Colour themes; [CLASSIC] follows [ThemeMode] (light, dark or the system's), the others are fixed. */
enum class AppTheme(val label: String) {
    CLASSIC("Classic"), OLED("OLED Black"), MIDNIGHT("Midnight"), DEEP_VIOLET("Deep Violet"), AURORA("Aurora"),
    WARM_PAPER("Warm Paper"), GRAPHITE("Graphite"), OCEAN("Ocean"), DARK_EMERALD("Dark Emerald"), ROSE_DUSK("Rose Dusk"), CUSTOM("Custom"),
}

/** Where Seemless opens. */
enum class LaunchPage(val label: String) {
    HOME("Home"), LIBRARY("Library"), ALBUMS("Albums"), ARTISTS("Artists"), PLAYLISTS("Playlists"), RECAP("Listening Recap"), ACHIEVEMENTS("Achievements"),
}

enum class CrossfadeMode(val label: String, val fixedMs: Int?) {
    AUTO("Automatic (recommended)", null),
    SHORT("Short (40 ms)", 40),
    MEDIUM("Medium (120 ms)", 120),
    LONG("Long (300 ms)", 300),
}

/** How AutoMix joins songs. */
enum class MixMode(val label: String) {
    BEAT_MATCHED("Beat-matched mix"),
    CROSSFADE("Crossfade"),
    NONE("No transition (gapless)"),
}

data class AppSettings(
    val themeMode: ThemeMode = ThemeMode.SYSTEM,
    /** ARGB accent colour. */
    val accentColor: Int = DEFAULT_ACCENT,
    val artworkColors: Boolean = true,
    val appTheme: AppTheme = AppTheme.CLASSIC,
    /** Background of the custom theme (light or dark is chosen from it). */
    val customBackground: Int = 0xFF141A22.toInt(),
    /** Accent taken from the playing song's artwork (falls back to [accentColor]). */
    val accentFromArtwork: Boolean = false,
    val onlineArtwork: Boolean = false,
    val shuffle: ShuffleSettings = ShuffleSettings(),
    val historyEnabled: Boolean = true,
    val seamlessEnabled: Boolean = false,
    val launchPage: LaunchPage = LaunchPage.HOME,
    /** Equalizer: on/off, the profile in use (JSON), the user's saved presets (JSON list). */
    val eqEnabled: Boolean = false,
    val eqProfileJson: String? = null,
    val eqCustomJson: String? = null,
    /** Different equalizer per output (speaker, headphones, Bluetooth, USB): JSON {category: profile JSON}. */
    val eqPerOutput: Boolean = false,
    val eqOutputJson: String? = null,
    /** Normalisation target, LUFS. */
    val normalizationTargetLufs: Double = -18.0,
    val playIntroOnce: Boolean = true,
    /** The next song starts at the exact last sample of the current one. */
    val gapless: Boolean = true,
    /** Frequency bars on Now Playing (off by default: it costs a little CPU). */
    val visualizer: Boolean = false,
    val visualizerStyle: VisualizerStyle = VisualizerStyle.BARS,
    /** Library shortcuts on the Home screen, in order (names of LibraryTab); changed with "..." → Edit. */
    val homeItems: String = "PLAYLISTS,ARTISTS,ALBUMS,SONGS",
    val useDetectedLoopByDefault: Boolean = true,
    val crossfadeMode: CrossfadeMode = CrossfadeMode.AUTO,
    val analyzeOnDemand: Boolean = true,
    val scan: ScanPreferences = ScanPreferences(),
    val libraryFolders: Set<String> = emptySet(),
    val useMediaStore: Boolean = true,
    val restoreQueue: Boolean = true,
    val showQualityBadge: Boolean = true,
    /** Loudness normalisation during playback (files are never changed). */
    val normalizationEnabled: Boolean = true,
    /** Scrobbling is opt-in per service, and only after the account is connected. */
    val lastFmEnabled: Boolean = false,
    val listenBrainzEnabled: Boolean = false,
    /** AutoMix: transitions between different songs (never inside a song; Smart Loop is separate). */
    /** Track or album gain. */
    val normalizationMode: com.seemless.loopengine.GainMode = com.seemless.loopengine.GainMode.TRACK,
    /** Use ReplayGain tags when a file has them (instead of measuring). */
    val useReplayGain: Boolean = true,
    val autoMixEnabled: Boolean = false,
    val autoMixMode: MixMode = MixMode.BEAT_MATCHED,
    val autoMixCrossfadeSec: Int = 6,
) {
    companion object {
        const val DEFAULT_ACCENT = 0xFFFA2D48.toInt()
    }
}

data class PlaybackSnapshot(val index: Int, val positionMs: Long, val repeatMode: Int, val shuffle: Boolean)

private val Context.dataStore: DataStore<Preferences> by preferencesDataStore(name = "seemless_settings")

class SettingsRepository(private val context: Context) {
    private object K {
        val theme = stringPreferencesKey("theme")
        val accent = intPreferencesKey("accent")
        val artworkColors = booleanPreferencesKey("artwork_colors")
        val appTheme = stringPreferencesKey("app_theme")
        val customBackground = intPreferencesKey("custom_background")
        val accentFromArtwork = booleanPreferencesKey("accent_from_artwork")
        val onlineArtwork = booleanPreferencesKey("online_artwork")
        val shuffleMode = stringPreferencesKey("shuffle_mode")
        val skipAware = booleanPreferencesKey("skip_aware")
        val skipStrength = floatPreferencesKey("skip_strength")
        val diversity = floatPreferencesKey("diversity")
        val deprioritizeRecent = booleanPreferencesKey("deprioritize_recent")
        val history = booleanPreferencesKey("history")
        val seamless = booleanPreferencesKey("seamless")
        val launchPage = stringPreferencesKey("launch_page")
        val normTarget = doublePreferencesKey("norm_target")
        val eqEnabled = booleanPreferencesKey("eq_enabled")
        val eqProfile = stringPreferencesKey("eq_profile")
        val eqCustom = stringPreferencesKey("eq_custom")
        val eqPerOutput = booleanPreferencesKey("eq_per_output")
        val eqOutput = stringPreferencesKey("eq_output")
        val playIntro = booleanPreferencesKey("play_intro")
        val gapless = booleanPreferencesKey("gapless")
        val visualizer = booleanPreferencesKey("visualizer")
        val visualizerStyle = stringPreferencesKey("visualizer_style")
        val homeItems = stringPreferencesKey("home_items")
        val crossfade = stringPreferencesKey("crossfade")
        val useDetected = booleanPreferencesKey("use_detected")
        val analyzeOnDemand = booleanPreferencesKey("analyze_on_demand")
        val scanMode = stringPreferencesKey("scan_mode")
        val scanCharging = booleanPreferencesKey("scan_charging")
        val scanPausePlayback = booleanPreferencesKey("scan_pause_playback")
        val scanBackground = booleanPreferencesKey("scan_background")
        val folders = stringSetPreferencesKey("folders")
        val useMediaStore = booleanPreferencesKey("use_mediastore")
        val restoreQueue = booleanPreferencesKey("restore_queue")
        val qualityBadge = booleanPreferencesKey("quality_badge")
        val lastIndex = intPreferencesKey("last_index")
        val lastPosition = longPreferencesKey("last_position")
        val repeatMode = intPreferencesKey("repeat_mode")
        val shuffleOn = booleanPreferencesKey("shuffle_on")
        val onboarded = booleanPreferencesKey("onboarded")
        val normalization = booleanPreferencesKey("normalization")
        val lastFm = booleanPreferencesKey("lastfm_enabled")
        val listenBrainz = booleanPreferencesKey("listenbrainz_enabled")
        val normMode = stringPreferencesKey("normalization_mode")
        val replayGain = booleanPreferencesKey("replaygain")
        val autoMix = booleanPreferencesKey("automix")
        val autoMixMode = stringPreferencesKey("automix_mode")
        val autoMixCrossfade = intPreferencesKey("automix_crossfade")
    }

    val settings: Flow<AppSettings> = context.dataStore.data.map { p ->
        AppSettings(
            themeMode = p[K.theme]?.let { runCatching { ThemeMode.valueOf(it) }.getOrNull() } ?: ThemeMode.SYSTEM,
            accentColor = p[K.accent] ?: AppSettings.DEFAULT_ACCENT,
            artworkColors = p[K.artworkColors] ?: true,
            appTheme = p[K.appTheme]?.let { v -> AppTheme.entries.firstOrNull { it.name == v } } ?: AppTheme.CLASSIC,
            customBackground = p[K.customBackground] ?: 0xFF141A22.toInt(),
            accentFromArtwork = p[K.accentFromArtwork] ?: false,
            onlineArtwork = p[K.onlineArtwork] ?: false,
            shuffle = ShuffleSettings(
                mode = p[K.shuffleMode]?.let { runCatching { ShuffleMode.valueOf(it) }.getOrNull() } ?: ShuffleMode.SMART,
                skipAware = p[K.skipAware] ?: true,
                skipBiasStrength = p[K.skipStrength] ?: 0.5f,
                diversityStrength = p[K.diversity] ?: 0.5f,
                deprioritizeRecent = p[K.deprioritizeRecent] ?: true,
            ),
            historyEnabled = p[K.history] ?: true,
            seamlessEnabled = p[K.seamless] ?: false,
            // an unknown saved value (e.g. a page that no longer exists) falls back to Home
            launchPage = p[K.launchPage]?.let { v -> LaunchPage.entries.firstOrNull { it.name == v } } ?: LaunchPage.HOME,
            normalizationTargetLufs = p[K.normTarget] ?: -18.0,
            eqEnabled = p[K.eqEnabled] ?: false,
            eqProfileJson = p[K.eqProfile],
            eqCustomJson = p[K.eqCustom],
            eqPerOutput = p[K.eqPerOutput] ?: false,
            eqOutputJson = p[K.eqOutput],
            playIntroOnce = p[K.playIntro] ?: true,
            gapless = p[K.gapless] ?: true,
            visualizer = p[K.visualizer] ?: false,
            visualizerStyle = p[K.visualizerStyle]?.let { v -> VisualizerStyle.entries.firstOrNull { it.name == v } } ?: VisualizerStyle.BARS,
            homeItems = p[K.homeItems] ?: "PLAYLISTS,ARTISTS,ALBUMS,SONGS",
            crossfadeMode = p[K.crossfade]?.let { runCatching { CrossfadeMode.valueOf(it) }.getOrNull() } ?: CrossfadeMode.AUTO,
            useDetectedLoopByDefault = p[K.useDetected] ?: true,
            analyzeOnDemand = p[K.analyzeOnDemand] ?: true,
            scan = ScanPreferences(
                mode = p[K.scanMode]?.let { runCatching { ScanPerformanceMode.valueOf(it) }.getOrNull() } ?: ScanPerformanceMode.BALANCED,
                onlyWhileCharging = p[K.scanCharging] ?: false,
                pauseDuringPlayback = p[K.scanPausePlayback] ?: false,
                allowBackground = p[K.scanBackground] ?: true,
            ),
            libraryFolders = p[K.folders] ?: emptySet(),
            useMediaStore = p[K.useMediaStore] ?: true,
            restoreQueue = p[K.restoreQueue] ?: true,
            showQualityBadge = p[K.qualityBadge] ?: true,
            normalizationEnabled = p[K.normalization] ?: true,
            lastFmEnabled = p[K.lastFm] ?: false,
            listenBrainzEnabled = p[K.listenBrainz] ?: false,
            normalizationMode = p[K.normMode]?.let { v -> com.seemless.loopengine.GainMode.entries.firstOrNull { it.name == v } } ?: com.seemless.loopengine.GainMode.TRACK,
            useReplayGain = p[K.replayGain] ?: true,
            autoMixEnabled = p[K.autoMix] ?: false,
            autoMixMode = p[K.autoMixMode]?.let { v -> MixMode.entries.firstOrNull { it.name == v } } ?: MixMode.BEAT_MATCHED,
            autoMixCrossfadeSec = (p[K.autoMixCrossfade] ?: 6).coerceIn(1, 12),
        )
    }

    suspend fun current(): AppSettings = settings.first()

    val onboarded: Flow<Boolean> = context.dataStore.data.map { it[K.onboarded] ?: false }

    suspend fun setOnboarded() = context.dataStore.edit { it[K.onboarded] = true }

    suspend fun update(transform: (AppSettings) -> AppSettings) {
        val old = current()
        val n = transform(old)
        context.dataStore.edit { p ->
            p[K.theme] = n.themeMode.name
            p[K.accent] = n.accentColor
            p[K.artworkColors] = n.artworkColors
            p[K.appTheme] = n.appTheme.name
            p[K.customBackground] = n.customBackground
            p[K.accentFromArtwork] = n.accentFromArtwork
            p[K.onlineArtwork] = n.onlineArtwork
            p[K.shuffleMode] = n.shuffle.mode.name
            p[K.skipAware] = n.shuffle.skipAware
            p[K.skipStrength] = n.shuffle.skipBiasStrength
            p[K.diversity] = n.shuffle.diversityStrength
            p[K.deprioritizeRecent] = n.shuffle.deprioritizeRecent
            p[K.history] = n.historyEnabled
            p[K.seamless] = n.seamlessEnabled
            p[K.useDetected] = n.useDetectedLoopByDefault
            p[K.analyzeOnDemand] = n.analyzeOnDemand
            p[K.scanMode] = n.scan.mode.name
            p[K.scanCharging] = n.scan.onlyWhileCharging
            p[K.scanPausePlayback] = n.scan.pauseDuringPlayback
            p[K.scanBackground] = n.scan.allowBackground
            p[K.folders] = n.libraryFolders
            p[K.useMediaStore] = n.useMediaStore
            p[K.restoreQueue] = n.restoreQueue
            p[K.qualityBadge] = n.showQualityBadge
            p[K.playIntro] = n.playIntroOnce
            p[K.gapless] = n.gapless
            p[K.visualizer] = n.visualizer
            p[K.visualizerStyle] = n.visualizerStyle.name
            p[K.homeItems] = n.homeItems
            p[K.launchPage] = n.launchPage.name
            p[K.normTarget] = n.normalizationTargetLufs
            p[K.eqEnabled] = n.eqEnabled
            p[K.eqPerOutput] = n.eqPerOutput
            n.eqProfileJson?.let { p[K.eqProfile] = it } ?: p.remove(K.eqProfile)
            n.eqCustomJson?.let { p[K.eqCustom] = it } ?: p.remove(K.eqCustom)
            n.eqOutputJson?.let { p[K.eqOutput] = it } ?: p.remove(K.eqOutput)
            p[K.crossfade] = n.crossfadeMode.name
            p[K.normalization] = n.normalizationEnabled
            p[K.lastFm] = n.lastFmEnabled
            p[K.listenBrainz] = n.listenBrainzEnabled
            p[K.normMode] = n.normalizationMode.name
            p[K.replayGain] = n.useReplayGain
            p[K.autoMix] = n.autoMixEnabled
            p[K.autoMixMode] = n.autoMixMode.name
            p[K.autoMixCrossfade] = n.autoMixCrossfadeSec
        }
    }

    suspend fun savePlayback(s: PlaybackSnapshot) = context.dataStore.edit { p ->
        p[K.lastIndex] = s.index
        p[K.lastPosition] = s.positionMs
        p[K.repeatMode] = s.repeatMode
        p[K.shuffleOn] = s.shuffle
    }

    suspend fun playback(): PlaybackSnapshot {
        val p = context.dataStore.data.first()
        return PlaybackSnapshot(p[K.lastIndex] ?: 0, p[K.lastPosition] ?: 0, p[K.repeatMode] ?: 0, p[K.shuffleOn] ?: false)
    }
}
