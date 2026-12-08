package com.seemless.app.loop

import androidx.core.net.toUri
import android.content.Context
import android.net.Uri
import android.os.Process
import android.util.Log
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.playback.engine.ContentInput
import com.seemless.app.playback.engine.PcmSources
import com.seemless.core.identity.FileIdentity
import com.seemless.core.scan.AnalysisStatus
import com.seemless.loopengine.AnalysisCancelledException
import com.seemless.loopengine.CancellationSignal
import com.seemless.loopengine.TransitionAnalyzer
import com.seemless.loopengine.TransitionOutcome
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

sealed interface AnalysisOutcome {
    /** [seamless] is false when only lower-confidence transitions were found. */
    data class Found(val candidates: Int, val millis: Long, val seamless: Boolean, val message: String?) : AnalysisOutcome
    data class NoLoop(val message: String?) : AnalysisOutcome
    data class Failed(val message: String) : AnalysisOutcome
    data object Cancelled : AnalysisOutcome
}

/**
 * Runs the full-song transition analysis for one track and stores the result. Analysis runs on a small dedicated
 * pool of background-priority threads (never the main thread, never the audio thread), so the
 * scheduler favours UI and playback.
 */
class LoopAnalysisRunner(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val loops: LoopRepository,
    private val loudness: com.seemless.app.loudness.LoudnessRepository,
) {
    val dispatcher: CoroutineDispatcher = Executors.newFixedThreadPool(2) { r ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND + Process.THREAD_PRIORITY_MORE_FAVORABLE)
            r.run()
        }, "SeemlessAnalysis-${counter.incrementAndGet()}")
    }.asCoroutineDispatcher()

    suspend fun analyze(trackId: Long, onProgress: (Float) -> Unit = {}): AnalysisOutcome = withContext(dispatcher) {
        val track = db.tracks().byId(trackId) ?: return@withContext AnalysisOutcome.Failed("Track no longer exists")
        if (!track.available) {
            loops.setStatus(trackId, AnalysisStatus.FAILED, "The file could not be found.")
            return@withContext AnalysisOutcome.Failed("The file could not be found.")
        }
        if (!track.playable) {
            val msg = track.unsupportedReason ?: "This format cannot be decoded on this device."
            loops.setStatus(trackId, AnalysisStatus.FAILED, msg)
            return@withContext AnalysisOutcome.Failed(msg)
        }
        loops.setStatus(trackId, AnalysisStatus.ANALYZING)
        val ctx = currentCoroutineContext()
        val cancel = CancellationSignal { !ctx.isActive }
        try {
            val uri = track.uri.toUri()
            val hash = runCatching { ContentInput.open(context, uri).use { FileIdentity.quickHash(it) } }.getOrNull()
            val result = TransitionAnalyzer().analyze(PcmSources.factory(context, uri), cancel) { onProgress(it) }
            loops.storeAnalysis(track, result, hash)
            // loudness was measured in the same decoding pass: normalisation needs no second decode
            result.loudness?.let { loudness.store(track, it) }
            Log.i("SeemlessPerf", "analysis ${track.uri.substringAfterLast('/')}: ${result.outcome} " +
                result.candidates.joinToString { "out=${it.outStartMs}ms in=${it.inStartMs}ms xf=${it.crossfadeMs}ms q=${"%.2f".format(it.quality)}" } +
                " in ${result.analysisMillis} ms")
            when (result.outcome) {
                TransitionOutcome.NONE -> AnalysisOutcome.NoLoop(result.message)
                else -> AnalysisOutcome.Found(result.candidates.size, result.analysisMillis, result.outcome == TransitionOutcome.SEAMLESS, result.message)
            }
        } catch (e: AnalysisCancelledException) {
            loops.setStatus(trackId, AnalysisStatus.WAITING)
            AnalysisOutcome.Cancelled
        } catch (e: kotlinx.coroutines.CancellationException) {
            withContext(kotlinx.coroutines.NonCancellable) { loops.setStatus(trackId, AnalysisStatus.WAITING) }
            throw e
        } catch (e: Throwable) {
            Log.w("LoopAnalysis", "Analysis failed for ${track.uri}", e)
            val msg = when (e) {
                is java.io.FileNotFoundException, is SecurityException -> "The file could not be opened."
                is OutOfMemoryError -> "Not enough memory to analyse this file."
                else -> "Decoding failed: ${e.message ?: e.javaClass.simpleName}"
            }
            loops.setStatus(trackId, AnalysisStatus.FAILED, msg)
            AnalysisOutcome.Failed(msg)
        }
    }

    private companion object {
        val counter = AtomicInteger()
    }
}
