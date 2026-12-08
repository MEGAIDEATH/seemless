package com.seemless.core.scan

import com.seemless.loopengine.TRANSITION_ALGORITHM_VERSION

/** Per-track loop analysis status, persisted for every track. */
enum class AnalysisStatus(val label: String) {
    NOT_ANALYZED("Not analyzed"),
    WAITING("Waiting"),
    ANALYZING("Analyzing"),
    COMPLETED("Completed"),
    NO_LOOP("No usable transition"),
    FAILED("Failed"),
    NEEDS_REANALYSIS("Needs reanalysis");

    /** Analysis that is valid and need not be repeated by a default scan. */
    val isSettled: Boolean get() = this == COMPLETED || this == NO_LOOP
}

data class TrackAnalysisState(
    val trackId: Long,
    val status: AnalysisStatus,
    val algorithmVersion: Int?,
    /** True when the file identity no longer matches the analysed file. */
    val fileChanged: Boolean = false,
    /** A transition the user chose or made is saved and valid: nothing to analyse. */
    val hasSavedTransition: Boolean = false,
)

enum class ScanMode {
    /** Default: only tracks without valid analysis (new, failed, outdated, changed). */
    MISSING_ONLY,
    /** Explicit re-analysis of everything in scope. */
    REANALYZE_ALL,
}

object ScanPlanner {
    /** Whether a track needs analysis under [mode]. */
    fun needsAnalysis(s: TrackAnalysisState, mode: ScanMode): Boolean {
        if (mode == ScanMode.REANALYZE_ALL) return true
        if (s.fileChanged) return true
        if (s.hasSavedTransition) return false
        if (s.status == AnalysisStatus.NEEDS_REANALYSIS || s.status == AnalysisStatus.NOT_ANALYZED) return true
        if (s.status == AnalysisStatus.FAILED) return true
        if (s.status == AnalysisStatus.WAITING || s.status == AnalysisStatus.ANALYZING) return true
        // settled analysis from an older algorithm is outdated
        return s.status.isSettled && (s.algorithmVersion ?: 0) < TRANSITION_ALGORITHM_VERSION
    }

    fun plan(states: List<TrackAnalysisState>, mode: ScanMode): List<Long> =
        states.filter { needsAnalysis(it, mode) }.map { it.trackId }.distinct()
}

data class ScanCounts(
    val total: Int,
    val waiting: Int,
    val analyzing: Int,
    val completed: Int,
    val noLoop: Int,
    val failed: Int,
) {
    val done: Int get() = completed + noLoop + failed
    val progress: Float get() = if (total == 0) 0f else done.toFloat() / total

    /** Remaining time from the measured average per finished track; null until a few tracks are done. */
    fun estimateRemainingMs(avgMsPerTrack: Long?): Long? {
        if (avgMsPerTrack == null || done < 3) return null
        return (waiting + analyzing).toLong() * avgMsPerTrack
    }
}

enum class ScanPerformanceMode { BALANCED, BATTERY_SAVER, FAST_WHEN_CHARGING }

data class DeviceConditions(
    val batteryPercent: Int,
    val charging: Boolean,
    val powerSaveMode: Boolean,
    val musicPlaying: Boolean,
    val appInForeground: Boolean,
    val cpuCores: Int,
)

data class ScanPreferences(
    val mode: ScanPerformanceMode = ScanPerformanceMode.BALANCED,
    val onlyWhileCharging: Boolean = false,
    val pauseDuringPlayback: Boolean = false,
    /** Allow scanning to continue when the app is in the background. */
    val allowBackground: Boolean = true,
)

sealed interface ThrottleDecision {
    /** Run with [workers] parallel analyses and an idle gap of [pauseBetweenMs] between tracks. */
    data class Run(val workers: Int, val pauseBetweenMs: Long, val lowPriority: Boolean) : ThrottleDecision
    data class Defer(val reason: String) : ThrottleDecision
}

/**
 * Adaptive analysis throttle. Playback always wins: analysis never competes with audio output.
 * The decision is re-evaluated between tracks, so conditions changing mid-scan take effect quickly.
 */
object AnalysisThrottle {
    const val CRITICAL_BATTERY = 15

    /**
     * [userInitiated] is false for scans that resume on their own (e.g. after a restart); those never
     * start expensive work while music is playing.
     */
    fun decide(c: DeviceConditions, p: ScanPreferences, userInitiated: Boolean = true): ThrottleDecision {
        if (!c.charging && c.batteryPercent in 0 until CRITICAL_BATTERY) return ThrottleDecision.Defer("Battery is low (${c.batteryPercent}%). Scanning resumes when charging.")
        if (p.onlyWhileCharging && !c.charging) return ThrottleDecision.Defer("Waiting for the device to charge (set in Settings).")
        if (c.powerSaveMode && !c.charging) return ThrottleDecision.Defer("Battery Saver is on. Scanning resumes when it is turned off.")
        if (!c.appInForeground && !p.allowBackground) return ThrottleDecision.Defer("Background analysis is restricted in Settings.")
        if (c.musicPlaying && p.pauseDuringPlayback) return ThrottleDecision.Defer("Paused while music is playing (set in Settings).")
        if (c.musicPlaying && !userInitiated) return ThrottleDecision.Defer("Waiting for playback to stop before resuming the scan.")
        val maxWorkers = (c.cpuCores / 4).coerceIn(1, 2)
        return when {
            c.musicPlaying -> ThrottleDecision.Run(1, 1500, lowPriority = true)
            p.mode == ScanPerformanceMode.BATTERY_SAVER -> ThrottleDecision.Run(1, if (c.charging) 250 else 1000, lowPriority = true)
            p.mode == ScanPerformanceMode.FAST_WHEN_CHARGING && c.charging -> ThrottleDecision.Run(maxWorkers, 0, lowPriority = false)
            c.charging -> ThrottleDecision.Run(maxWorkers, 100, lowPriority = true)
            else -> ThrottleDecision.Run(1, 300, lowPriority = true)
        }
    }
}
