package com.seemless.app.scan

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.CoroutineWorker
import androidx.work.ForegroundInfo
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.seemless.app.MainActivity
import com.seemless.app.R
import com.seemless.app.SeemlessApp
import com.seemless.core.scan.AnalysisThrottle
import com.seemless.core.scan.ThrottleDecision
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Processes the persistent loop-scan queue. One worker instance for the whole queue (never one
 * job per track); between tracks it re-checks pause/cancel flags and device conditions, so it backs
 * off for Battery Saver, low battery, playback and user preferences. When Android stops it, finished
 * results are already stored and the rest resumes later.
 */
class LoopScanWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val c = (applicationContext as SeemlessApp).container
        val scans = c.db.scans()
        var job = scans.activeJob() ?: return Result.success()
        if (job.state == "PAUSED" || job.state == "CANCELLED" || job.state == "COMPLETED") return Result.success()
        scans.resetRunning(job.id)
        c.db.loops().resetInterrupted()
        var foreground = false

        while (true) {
            job = scans.job(job.id) ?: return Result.success()
            if (job.state == "PAUSED" || job.state == "CANCELLED") return Result.success()
            if (isStopped) return Result.retry()

            val prefs = c.settings.current().scan
            when (val d = AnalysisThrottle.decide(c.scanManager.conditions(), prefs, job.userInitiated)) {
                is ThrottleDecision.Defer -> {
                    scans.updateJob(job.copy(state = "DEFERRED", pauseReason = d.reason, updatedAt = System.currentTimeMillis()))
                    return Result.retry()
                }
                is ThrottleDecision.Run -> {
                    if (job.state != "RUNNING") {
                        job = job.copy(state = "RUNNING", pauseReason = null, updatedAt = System.currentTimeMillis())
                        scans.updateJob(job)
                    }
                    if (!foreground && job.userInitiated) {
                        foreground = runCatching { setForeground(foregroundInfo(applicationContext, null, 0, 0)) }.isSuccess
                    }
                    val batch = scans.nextPending(job.id, d.workers)
                    if (batch.isEmpty()) {
                        scans.updateJob(job.copy(state = "COMPLETED", pauseReason = null, updatedAt = System.currentTimeMillis()))
                        return Result.success()
                    }
                    batch.forEach { scans.setItemState(job.id, it.trackId, "RUNNING", attemptDelta = 1) }
                    val started = System.currentTimeMillis()
                    coroutineScope {
                        batch.map { item ->
                            async {
                                c.analysisRunner.analyze(item.trackId)
                                scans.setItemState(job.id, item.trackId, "DONE")
                            }
                        }.awaitAll()
                    }
                    val elapsed = System.currentTimeMillis() - started
                    val fresh = scans.job(job.id) ?: return Result.success()
                    scans.updateJob(fresh.copy(processedCount = fresh.processedCount + batch.size, processingMs = fresh.processingMs + elapsed * d.workers, updatedAt = System.currentTimeMillis()))
                    val pending = scans.pendingCount(job.id)
                    setProgress(workDataOf("pending" to pending))
                    if (foreground) {
                        val total = pending + fresh.processedCount + batch.size
                        runCatching { setForeground(foregroundInfo(applicationContext, null, total - pending, total)) }
                    }
                    if (d.pauseBetweenMs > 0) delay(d.pauseBetweenMs)
                }
            }
        }
    }

    override suspend fun getForegroundInfo(): ForegroundInfo = foregroundInfo(applicationContext, null, 0, 0)

    companion object {
        const val CHANNEL = "loop_scan"
        const val NOTIFICATION_ID = 4201

        fun foregroundInfo(context: Context, title: String?, done: Int, total: Int): ForegroundInfo {
            val nm = context.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(NotificationChannel(CHANNEL, context.getString(R.string.channel_loop_scan), NotificationManager.IMPORTANCE_LOW))
            }
            val open = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DESTINATION, "scan"),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            fun action(a: String) = PendingIntent.getBroadcast(context, a.hashCode(), Intent(context, ScanActionReceiver::class.java).setAction(a), PendingIntent.FLAG_IMMUTABLE)
            val n: Notification = NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(context.getString(R.string.scan_notification_title))
                .setContentText(if (total > 0) "$done of $total tracks analysed" else (title ?: context.getString(R.string.scan_notification_preparing)))
                .setProgress(total, done, total == 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(open)
                .addAction(0, context.getString(R.string.pause), action(ScanActionReceiver.PAUSE))
                .addAction(0, context.getString(R.string.cancel), action(ScanActionReceiver.CANCEL))
                .build()
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ForegroundInfo(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else ForegroundInfo(NOTIFICATION_ID, n)
        }
    }
}

/** Pause/Cancel buttons in the scan notification. */
class ScanActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val c = (context.applicationContext as SeemlessApp).container
        val pending = goAsync()
        c.appScope.launch {
            try {
                when (intent.action) {
                    PAUSE -> c.scanManager.pause()
                    CANCEL -> c.scanManager.cancel()
                }
            } finally {
                pending.finish()
            }
        }
    }

    companion object {
        const val PAUSE = "com.seemless.app.scan.PAUSE"
        const val CANCEL = "com.seemless.app.scan.CANCEL"
    }
}
