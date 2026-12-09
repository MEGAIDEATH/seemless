package com.seemless.app.ui

import android.Manifest
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AllInclusive
import androidx.compose.material.icons.filled.Insights
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.produceState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.seemless.app.AppContainer
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.library.LibraryScanState
import com.seemless.app.ui.components.LocalContainer
import com.seemless.app.ui.components.LocalTrackActions
import com.seemless.app.ui.components.TrackActions
import com.seemless.app.ui.home.HomeScreen
import com.seemless.app.ui.info.TrackInfoScreen
import com.seemless.app.ui.library.CollectionScreen
import com.seemless.app.ui.library.LibraryDest
import com.seemless.app.ui.library.LibraryScreen
import com.seemless.app.ui.library.LibraryTab
import com.seemless.app.ui.loop.LoopEditorScreen
import com.seemless.app.ui.loop.ScanScreen
import com.seemless.app.ui.player.MiniPlayer
import com.seemless.app.ui.player.NowPlayingScreen
import com.seemless.app.ui.player.PlayerViewModel
import com.seemless.app.ui.playlists.AddToPlaylistDialog
import com.seemless.app.ui.playlists.PlaylistDetailScreen
import com.seemless.app.ui.playlists.PlaylistsScreen
import com.seemless.app.ui.search.SearchScreen
import com.seemless.app.ui.settings.SettingsScreen
import com.seemless.app.ui.theme.LocalSeemlessColors
import com.seemless.app.ui.theme.SeemlessTheme
import kotlinx.coroutines.launch

private const val EMPTY = "~empty~"

private data class Tab(val route: String, val label: String, val icon: androidx.compose.ui.graphics.vector.ImageVector)

private val tabs = listOf(
    Tab("home", "Home", Icons.Filled.PlayCircle),
    Tab("library", "Library", Icons.Filled.LibraryMusic),
    Tab("recap", "Recap", Icons.Filled.Insights),
    Tab("loops", "Loops", Icons.Filled.AllInclusive),
    Tab("search", "Search", Icons.Filled.Search),
)

@Composable
fun SeemlessRoot(container: AppContainer, destination: MutableState<String?>) {
    val settings by container.settings.settings.collectAsState(initial = null)
    val s = settings ?: return // first DataStore read is near-instant; avoids a theme flash
    val playingId by container.playback.currentTrackId.collectAsState()
    val fromArt by produceState<Int?>(null, playingId, s.accentFromArtwork) {
        val id = playingId
        value = if (s.accentFromArtwork && id != null) container.artworkAccent.accentFor(id) else null
    }
    val accent = fromArt ?: (if (s.accentColor == AppSettings.DEFAULT_ACCENT) com.seemless.app.ui.theme.themeAccent(s.appTheme) else null) ?: s.accentColor
    SeemlessTheme(s.themeMode, s.appTheme, s.customBackground, accent) {
        CompositionLocalProvider(LocalContainer provides container) { AppShell(container, s, destination) }
    }
}

@Composable
private fun AppShell(c: AppContainer, settings: AppSettings, destination: MutableState<String?>) {
    val nav = rememberNavController()
    val vm: PlayerViewModel = viewModel { PlayerViewModel(c) }
    val scope = rememberCoroutineScope()
    var nowPlaying by rememberSaveable { mutableStateOf(false) }
    var editLoop by rememberSaveable { mutableStateOf(false) }
    var infoFor by rememberSaveable { mutableStateOf<Long?>(null) }
    var addToPlaylist by remember { mutableStateOf<TrackEntity?>(null) }
    val snackbar = remember { SnackbarHostState() }
    val libState by c.library.state.collectAsState()
    val onboarded by c.settings.onboarded.collectAsState(initial = true)

    LaunchedEffect(Unit) { c.playback.failures.collect { snackbar.showSnackbar(it) } }
    // the chosen launch page, once per app start (not again after rotation or returning to the app)
    var launched by rememberSaveable { mutableStateOf(false) }
    var libraryStartTab by rememberSaveable { mutableStateOf(com.seemless.app.ui.library.LibraryTab.SONGS) }
    LaunchedEffect(onboarded) {
        if (launched || !onboarded) return@LaunchedEffect
        launched = true
        val route = when (settings.launchPage) {
            com.seemless.app.data.prefs.LaunchPage.HOME -> null
            com.seemless.app.data.prefs.LaunchPage.LIBRARY -> "library"
            com.seemless.app.data.prefs.LaunchPage.ALBUMS -> { libraryStartTab = com.seemless.app.ui.library.LibraryTab.ALBUMS; "library" }
            com.seemless.app.data.prefs.LaunchPage.ARTISTS -> { libraryStartTab = com.seemless.app.ui.library.LibraryTab.ARTISTS; "library" }
            com.seemless.app.data.prefs.LaunchPage.PLAYLISTS -> { libraryStartTab = com.seemless.app.ui.library.LibraryTab.PLAYLISTS; "library" }
            com.seemless.app.data.prefs.LaunchPage.RECAP -> "recap"
            com.seemless.app.data.prefs.LaunchPage.ACHIEVEMENTS -> "achievements"
        }
        if (route != null) runCatching {
            if (route == "achievements") { nav.navigate("recap") { popUpTo("home") { saveState = true }; launchSingleTop = true }; nav.navigate("achievements") }
            else nav.navigate(route) { popUpTo("home") { saveState = true }; launchSingleTop = true }
        }
    }
    LaunchedEffect(Unit) {
        c.library.watchMediaStore(c.appScope)
        if (c.library.hasAudioPermission() || settings.libraryFolders.isNotEmpty()) c.library.scan()
    }
    LaunchedEffect(destination.value) {
        when (destination.value) {
            "now_playing" -> nowPlaying = true
            "scan" -> { nowPlaying = false; nav.navigate("loops") { launchSingleTop = true } }
        }
        destination.value = null
    }

    val actions = remember(c) {
        TrackActions(
            play = { list, i -> c.playback.play(list, i) },
            playNext = { c.playback.playNext(it) },
            addToQueue = { c.playback.addToQueue(it) },
            addToPlaylist = { addToPlaylist = it },
            showInfo = { infoFor = it.id },
        )
    }
    val openDest: (LibraryDest) -> Unit = { d ->
        nav.navigate(
            when (d) {
                is LibraryDest.Album -> "album/${Uri.encode(d.album)}/${Uri.encode(d.artist.ifEmpty { EMPTY })}"
                is LibraryDest.Artist -> "artist/${Uri.encode(d.name)}"
                is LibraryDest.Genre -> "genre/${Uri.encode(d.name)}"
                is LibraryDest.Folder -> "folder/${Uri.encode(d.path.ifEmpty { EMPTY })}"
            },
        )
    }

    CompositionLocalProvider(LocalTrackActions provides actions) {
        Box(Modifier.fillMaxSize()) {
            Scaffold(
                snackbarHost = { SnackbarHost(snackbar) },
                bottomBar = {
                    if (onboarded) Column {
                        MiniPlayer(vm, onExpand = { nowPlaying = true })
                        BottomBar(nav)
                    }
                },
            ) { padding ->
                Box(Modifier.fillMaxSize().padding(padding)) {
                    if (!onboarded) {
                        Onboarding(c, onDone = { scope.launch { c.settings.setOnboarded() } })
                    } else {
                        val empty: @Composable () -> Unit = { LibraryEmpty(c, libState) }
                        NavHost(nav, startDestination = "home", modifier = Modifier.statusBarsPadding()) {
                            composable("home") {
                                HomeScreen(
                                    onOpenTab = { nav.navigate("library/${it.name}") },
                                    onOpenAlbum = { album, artist -> openDest(LibraryDest.Album(album, artist)) },
                                    onOpenPlaylist = { nav.navigate("playlist/$it") },
                                    onSettings = { nav.navigate("settings") }, empty = empty,
                                )
                            }
                            composable("library/{tab}") { e ->
                                val tab = LibraryTab.entries.firstOrNull { it.name == e.arguments?.getString("tab") } ?: LibraryTab.SONGS
                                LibraryScreen(openDest, onSettings = { nav.navigate("settings") }, empty = empty,
                                    onOpenPlaylist = { nav.navigate("playlist/$it") }, onSearch = { nav.navigate("search") { launchSingleTop = true } },
                                    initialTab = tab, onOpenSmart = { nav.navigate("smart/${Uri.encode(it)}") })
                            }
                            composable("library") {
                                LibraryScreen(openDest, onSettings = { nav.navigate("settings") }, empty = empty,
                                    onOpenPlaylist = { nav.navigate("playlist/$it") }, onSearch = { nav.navigate("search") { launchSingleTop = true } },
                                    initialTab = libraryStartTab, onOpenSmart = { nav.navigate("smart/${Uri.encode(it)}") })
                            }
                            composable("recap") { com.seemless.app.ui.recap.RecapScreen(onAchievements = { nav.navigate("achievements") }) }
                            composable("achievements") { com.seemless.app.ui.recap.AchievementsScreen(onBack = { nav.popBackStack() }) }
                            composable("playlists") { PlaylistsScreen(onOpen = { nav.navigate("playlist/$it") }, onOpenSmart = { nav.navigate("smart/${Uri.encode(it)}") }) }
                            composable("smart/{id}") { e -> com.seemless.app.ui.playlists.SmartPlaylistScreen(Uri.decode(e.arguments?.getString("id").orEmpty()), onBack = { nav.popBackStack() }) }
                            composable("playlist/{id}") { e -> PlaylistDetailScreen(e.arguments?.getString("id")?.toLongOrNull() ?: 0, onBack = { nav.popBackStack() }) }
                            composable("loops") { ScanScreen() }
                            composable("search") { SearchScreen(openDest) }
                            composable("settings") { SettingsScreen(onBack = { nav.popBackStack() }, onEqualizer = { nav.navigate("equalizer") }, onDuplicates = { nav.navigate("duplicates") }) }
                            composable("duplicates") { com.seemless.app.ui.library.DuplicatesScreen(onBack = { nav.popBackStack() }) }
                            composable("equalizer") { com.seemless.app.ui.settings.EqualizerScreen(onBack = { nav.popBackStack() }) }
                            composable("album/{a}/{b}") { e ->
                                val artist = e.arguments?.getString("b").orEmpty().let { if (it == EMPTY) "" else it }
                                CollectionScreen(LibraryDest.Album(e.arguments?.getString("a").orEmpty(), artist), { nav.popBackStack() }, { nav.navigate("loops") })
                            }
                            composable("artist/{a}") { e -> CollectionScreen(LibraryDest.Artist(e.arguments?.getString("a").orEmpty()), { nav.popBackStack() }, { nav.navigate("loops") }) }
                            composable("genre/{a}") { e -> CollectionScreen(LibraryDest.Genre(e.arguments?.getString("a").orEmpty()), { nav.popBackStack() }, { nav.navigate("loops") }) }
                            composable("folder/{a}") { e ->
                                val p = e.arguments?.getString("a").orEmpty().let { if (it == EMPTY) "" else it }
                                CollectionScreen(LibraryDest.Folder(p), { nav.popBackStack() }, { nav.navigate("loops") })
                            }
                        }
                    }
                }
            }
            AnimatedVisibility(nowPlaying, enter = slideInVertically(tween(320)) { it } + fadeIn(), exit = slideOutVertically(tween(260)) { it } + fadeOut()) {
                Surface(Modifier.fillMaxSize()) {
                    NowPlayingScreen(vm, onCollapse = { nowPlaying = false }, onEditLoop = { editLoop = true },
                        onOpenScan = { nowPlaying = false; nav.navigate("loops") { launchSingleTop = true } })
                }
            }
            if (editLoop) Surface(Modifier.fillMaxSize()) { LoopEditorScreen(vm, onBack = { editLoop = false }) }
            infoFor?.let { id -> Surface(Modifier.fillMaxSize()) { TrackInfoScreen(id, onBack = { infoFor = null }) } }
            addToPlaylist?.let { t -> AddToPlaylistDialog(t, onDismiss = { addToPlaylist = null }) }
        }
    }
}

@Composable
private fun BottomBar(nav: NavHostController) {
    val entry by nav.currentBackStackEntryAsState()
    val route = entry?.destination?.route
    val colors = LocalSeemlessColors.current
    NavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainerLow) {
        tabs.forEach { t ->
            NavigationBarItem(
                selected = route == t.route,
                onClick = {
                    // Settings is never restored when coming back to a tab: leaving it closes it
                    while (nav.currentBackStackEntry?.destination?.route in setOf("settings", "equalizer", "duplicates")) nav.popBackStack()
                    // a search is transient: leaving it clears it, and the Search tab always opens empty
                    val leavingSearch = nav.currentBackStackEntry?.destination?.route == "search"
                    nav.navigate(t.route) {
                        popUpTo("home") { saveState = !leavingSearch }
                        launchSingleTop = true
                        restoreState = t.route != "search"
                    }
                },
                icon = { Icon(t.icon, null) },
                label = { Text(t.label, maxLines = 1) },
                colors = NavigationBarItemDefaults.colors(selectedIconColor = colors.accentText, selectedTextColor = colors.accentText, indicatorColor = colors.accent.copy(alpha = 0.14f)),
            )
        }
    }
}

private fun audioPermissions(): Array<String> = buildList {
    add(if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO else Manifest.permission.READ_EXTERNAL_STORAGE)
    if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
}.toTypedArray()

@Composable
private fun Onboarding(c: AppContainer, onDone: () -> Unit) {
    val scope = rememberCoroutineScope()
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        onDone()
        scope.launch { c.library.scan() }
    }
    val colors = LocalSeemlessColors.current
    Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Icons.Filled.AllInclusive, null, tint = colors.accentText, modifier = Modifier.size(72.dp))
        Spacer(Modifier.height(16.dp))
        Text("Welcome to Seemless", style = MaterialTheme.typography.headlineMedium, textAlign = TextAlign.Center)
        Spacer(Modifier.height(12.dp))
        Text(
            "Seemless plays the music stored on your phone and can loop songs so smoothly you never hear where they repeat.\n\n" +
                "To find your music it needs permission to read audio files. Notifications show playback controls and loop-scan progress. Everything stays on this device.",
            style = MaterialTheme.typography.bodyLarge, color = colors.secondaryText, textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(24.dp))
        Button(onClick = { launcher.launch(audioPermissions()) }, colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.onAccent), modifier = Modifier.fillMaxWidth()) {
            Text("Continue")
        }
    }
}

@Composable
private fun LibraryEmpty(c: AppContainer, state: LibraryScanState) {
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    val colors = LocalSeemlessColors.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { scope.launch { c.library.scan() } }
    val pickFolder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) {
            ctx.contentResolver.takePersistableUriPermission(uri, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
            scope.launch { c.settings.update { it.copy(libraryFolders = it.libraryFolders + uri.toString()) }; c.library.scan() }
        }
    }
    Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        when (state) {
            is LibraryScanState.Scanning -> {
                Text("Finding your music…", style = MaterialTheme.typography.titleLarge)
                LinearProgressIndicator(progress = { if (state.found == 0) 0f else state.processed.toFloat() / state.found }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
                Text("${state.processed} of ${state.found} files", color = colors.secondaryText)
            }
            LibraryScanState.NoPermission -> {
                Text("Seemless can't see your music yet", style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
                Text("Allow access to audio files, or choose a folder that contains your music.", color = colors.secondaryText, textAlign = TextAlign.Center)
                Button(onClick = { launcher.launch(audioPermissions()) }) { Text("Allow access") }
                OutlinedButton(onClick = { pickFolder.launch(null) }) { Text("Choose a folder") }
            }
            is LibraryScanState.Error -> {
                Text("The library scan failed", style = MaterialTheme.typography.titleLarge)
                Text(state.message, color = colors.secondaryText, textAlign = TextAlign.Center)
                Button(onClick = { scope.launch { c.library.scan() } }) { Text("Try again") }
            }
            else -> {
                Text("No music found", style = MaterialTheme.typography.titleLarge)
                Text("Copy music to this device or add a folder that contains your music files.", color = colors.secondaryText, textAlign = TextAlign.Center)
                OutlinedButton(onClick = { pickFolder.launch(null) }) { Text("Add a folder") }
                Button(onClick = { scope.launch { c.library.scan() } }) { Text("Scan again") }
            }
        }
    }
}
