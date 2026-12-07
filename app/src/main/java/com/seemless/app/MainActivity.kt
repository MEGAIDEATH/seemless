package com.seemless.app

import android.app.SearchManager
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import android.provider.MediaStore
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.mutableStateOf
import androidx.lifecycle.lifecycleScope
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import com.seemless.app.playback.PlaybackService
import com.seemless.app.ui.SeemlessRoot
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val destination = mutableStateOf<String?>(null)
    private var controllerFuture: ListenableFuture<MediaController>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        destination.value = intent?.getStringExtra(EXTRA_DESTINATION)
        handleVoiceSearch(intent)
        val container = (application as SeemlessApp).container
        setContent { SeemlessRoot(container, destination) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        destination.value = intent.getStringExtra(EXTRA_DESTINATION)
        handleVoiceSearch(intent)
    }

    /** MEDIA_PLAY_FROM_SEARCH: play matching songs, or shuffle the library for an empty query. */
    private fun handleVoiceSearch(intent: Intent?) {
        if (intent?.action != MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH) return
        val query = intent.getStringExtra(SearchManager.QUERY).orEmpty().trim()
        val c = (application as SeemlessApp).container
        lifecycleScope.launch {
            val tracks = if (query.isEmpty()) c.db.tracks().allAvailable() else c.db.tracks().search(query)
            if (tracks.isNotEmpty()) {
                c.playback.play(tracks, 0, shuffle = query.isEmpty())
                destination.value = "now_playing"
            }
        }
    }

    override fun onStart() {
        super.onStart()
        // Binding a controller creates the playback service (and its media session) while the UI is
        // visible; the UI itself drives the same in-process player directly.
        controllerFuture = MediaController.Builder(this, SessionToken(this, ComponentName(this, PlaybackService::class.java))).buildAsync()
    }

    override fun onStop() {
        controllerFuture?.let { MediaController.releaseFuture(it) }
        controllerFuture = null
        super.onStop()
    }

    companion object {
        const val EXTRA_DESTINATION = "destination"
    }
}
