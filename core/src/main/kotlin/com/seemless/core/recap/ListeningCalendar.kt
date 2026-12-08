package com.seemless.core.recap

import java.time.DayOfWeek
import java.time.LocalDate
import java.time.YearMonth

/** One cell of the listening calendar. [level] 0 = nothing, 1–4 = how much compared with the month's busiest day. */
data class CalendarDay(val date: LocalDate, val listenedMs: Long, val level: Int)

/** A month laid out in weeks (Monday first); null cells pad the first and last week. */
data class CalendarMonth(val month: YearMonth, val weeks: List<List<CalendarDay?>>, val activeDays: Int, val totalMs: Long)

object ListeningCalendar {
    fun level(ms: Long, maxMs: Long): Int = when {
        ms <= 0 || maxMs <= 0 -> 0
        else -> (1 + (ms * 4 - 1) / maxMs).toInt().coerceIn(1, 4)
    }

    fun month(month: YearMonth, listenedMs: Map<LocalDate, Long>, firstDay: DayOfWeek = DayOfWeek.MONDAY): CalendarMonth {
        val days = (1..month.lengthOfMonth()).map { month.atDay(it) }
        val max = days.maxOf { listenedMs[it] ?: 0L }
        val cells = ArrayList<CalendarDay?>()
        repeat((days.first().dayOfWeek.value - firstDay.value + 7) % 7) { cells += null }
        days.forEach { d -> val ms = listenedMs[d] ?: 0L; cells += CalendarDay(d, ms, level(ms, max)) }
        while (cells.size % 7 != 0) cells += null
        return CalendarMonth(month, cells.chunked(7), days.count { (listenedMs[it] ?: 0L) > 0 }, days.sumOf { listenedMs[it] ?: 0L })
    }
}
