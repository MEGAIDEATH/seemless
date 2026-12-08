package com.seemless.app.scan

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import com.seemless.app.data.db.ScanJobEntity
import com.seemless.app.data.db.ScanQueueEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.StatusCount
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.scan.DeviceConditions
import com.seemless.core.scan.ScanCounts
import com.seemless.core.scan.ScanMode
import com.seemless.core.scan.ScanPlanner
import com.seemless.core.scan.TrackAnalysisState
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import java.util.concurrent.TimeUnit

sealed interface ScanScope {
    val label: String

    data object Library : ScanScope { override val label = "Entire library" }
    data class Folder(val folder: String) : ScanScope { override val label = "Folder: ${folder.trimEnd('/')}" }
    data class Album(val album: String, val artist: String) : ScanScope { override val label = "Album: $album" }
    data class Tracks(val ids: List<Long>) : ScanScope { override val label = if (ids.size == 1) "1 track" else "${ids.size} tracks" }
}

data class ScanUiState(
    val job: ScanJobEntity?,
    val counts: ScanCounts,
    val currentTitle: String?,
    val etaMs: Long?,
    /** Library-wide status totals, independent of any job. */
    val library: Map<AnalysisStatus, Int>,
) {
    val running: Boolean get() = job?.state == "RUNNING"
    val paused: Boolean get() = job?.state == "PAUSED"
    val deferred: Boolean get() = job?.state == "DEFERRED"
    val active: Boolean get() = running || paused || deferred
}

/**
 * Library-wide loop discovery. The queue and every track's status live in the database, so a scan
 * survives process death and resumes exactly where it stopped without repeating finished work.
 * A single unique WorkManager job processes the queue with controlled concurrency.
 */
class ScanManager(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
    private val isPlaying: () -> Boolean,
) {
    private val wm get() = WorkManager.getInstance(context)

    @OptIn(ExperimentalCoroutinesApi::class)
    fun observe(): Flow<ScanUiState> = db.scans().observeLatestJob().flatMapLatest { job ->
        val library = db.loops().observeLibraryStatusCounts()
        if (job == null) {
            combine(library, flowOf(Unit)) { lib, _ -> ScanUiState(null, ScanCounts(0, 0, 0, 0, 0, 0), null, null, lib.toStatusMap()) }
        } else {
            combine(
                db.scans().observeQueueStateCounts(job.id), db.scans().observeJobOutcomeCounts(job.id),
                db.scans().observeCurrentTitle(job.id), library,
            ) { states, outcomes, title, lib ->
                val st = states.associate { it.status to it.count }
                val out = outcomes.toStatusMap()
                val total = st.values.sum()
                val counts = ScanCounts(
                    total = total,
                    waiting = st["PENDING"] ?: 0,
                    analyzing = st["RUNNING"] ?: 0,
                    completed = out[AnalysisStatus.COMPLETED] ?: 0,
                    noLoop = out[AnalysisStatus.NO_LOOP] ?: 0,
                    failed = (st["DONE"] ?: 0) - (out[AnalysisStatus.COMPLETED] ?: 0) - (out[AnalysisStatus.NO_LOOP] ?: 0),
                )
                val avg = if (job.processedCount > 0) job.processingMs / job.processedCount else null
                ScanUiState(job, counts, title, counts.estimateRemainingMs(avg), lib.toStatusMap())
            }
        }
    }

    private fun List<StatusCount>.toStatusMap(): Map<AnalysisStatus, Int> =
        mapNotNull { sc -> runCatching { AnalysisStatus.valueOf(sc.status) }.getOrNull()?.let { it to sc.count } }.toMap()

    /** Creates a scan job for [scope] and starts processing it. Returns the number of queued tracks. */
    suspend fun start(scope: ScanScope, mode: ScanMode, userInitiated: Boolean = true, schedule: Boolean = true): Int {
        db.scans().activeJob()?.let { cancelInternal(it) }
        val tracks: List<TrackEntity> = when (scope) {
            ScanScope.Library -> db.tracks().allAvailable()
            is ScanScope.Folder -> db.tracks().inFolder(scope.folder)
            is ScanScope.Album -> db.tracks().album(scope.album, scope.artist)
            is ScanScope.Tracks -> scope.ids.chunked(500).flatMap { db.tracks().byIds(it) }.filter { it.available }
        }
        tracks.forEach { db.loops().ensureRow(it.id) }
        val states = tracks.map { it.id }.chunked(500).flatMap { db.loops().statesFor(it) }.associateBy { it.trackId }
        val plan = ScanPlanner.plan(
            tracks.map { t ->
                val s = states[t.id]
                TrackAnalysisState(
                    t.id, s?.status?.let { runCatching { AnalysisStatus.valueOf(it) }.getOrNull() } ?: AnalysisStatus.NOT_ANALYZED,
                    s?.algorithmVersion, hasSavedTransition = s?.hasSavedTransition == true,
                )
            },
            mode,
        )
        val now = System.currentTimeMillis()
        val jobId = db.scans().insertJob(
            ScanJobEntity(scope = scope.javaClass.simpleName.uppercase(), scopeLabel = scope.label, mode = mode.name,
                state = if (plan.isEmpty()) "COMPLETED" else "RUNNING", userInitiated = userInitiated, createdAt = now, updatedAt = now),
        )
        if (plan.isEmpty()) return 0
        plan.chunked(500).forEachIndexed { chunk, ids ->
            db.scans().enqueue(ids.mapIndexed { i, id -> ScanQueueEntity(jobId, id, chunk * 500 + i, "PENDING") })
            db.loops().markWaiting(ids)
        }
        if (schedule) enqueueWorker()
        return plan.size
    }

    suspend fun pause() {
        val job = db.scans().activeJob() ?: return
        wm.cancelUniqueWork(WORK_NAME)
        db.scans().resetRunning(job.id)
        db.loops().resetInterrupted()
        db.scans().updateJob(job.copy(state = "PAUSED", pauseReason = "Paused by you", updatedAt = System.currentTimeMillis()))
    }

    suspend fun resume(schedule: Boolean = true) {
        val job = db.scans().activeJob() ?: return
        db.scans().updateJob(job.copy(state = "RUNNING", pauseReason = null, userInitiated = true, updatedAt = System.currentTimeMillis()))
        if (schedule) enqueueWorker()
    }

    suspend fun cancel() {
        db.scans().activeJob()?.let { cancelInternal(it) }
    }

    private suspend fun cancelInternal(job: ScanJobEntity) {
        wm.cancelUniqueWork(WORK_NAME)
        db.scans().resetRunning(job.id)
        db.scans().pendingTrackIds(job.id).chunked(500).forEach { db.loops().revertWaiting(it) }
        db.loops().resetInterrupted()
        db.scans().updateJob(job.copy(state = "CANCELLED", updatedAt = System.currentTimeMillis()))
    }

    /** Called at app start: re-schedules an unfinished scan (it then follows the throttle rules). */
    suspend fun ensureScheduled() {
        val job = db.scans().activeJob() ?: return
        if (job.state == "RUNNING" || job.state == "DEFERRED") {
            db.scans().resetRunning(job.id)
            enqueueWorker(ExistingWorkPolicy.KEEP)
        }
    }

    suspend fun enqueueWorker(policy: ExistingWorkPolicy = ExistingWorkPolicy.REPLACE) {
        val onlyCharging = settings.current().scan.onlyWhileCharging
        val constraints = Constraints.Builder()
            .setRequiresBatteryNotLow(!onlyCharging)
            .setRequiresCharging(onlyCharging)
            .setRequiresStorageNotLow(true)
            .build()
        val request = OneTimeWorkRequestBuilder<LoopScanWorker>()
            .setConstraints(constraints)
            .setBackoffCriteria(BackoffPolicy.LINEAR, 60, TimeUnit.SECONDS)
            .addTag(WORK_NAME)
            .build()
        wm.enqueueUniqueWork(WORK_NAME, policy, request)
    }

    fun conditions(): DeviceConditions {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val plugged = (battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        return DeviceConditions(
            batteryPercent = if (level >= 0 && scale > 0) level * 100 / scale else 100,
            charging = plugged,
            powerSaveMode = pm.isPowerSaveMode,
            musicPlaying = isPlaying(),
            appInForeground = ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED),
            cpuCores = Runtime.getRuntime().availableProcessors(),
        )
    }

    companion object {
        const val WORK_NAME = "seemless-loop-scan"
    }
}
