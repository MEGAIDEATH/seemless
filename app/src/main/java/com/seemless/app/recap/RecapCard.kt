package com.seemless.app.recap

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.graphics.Typeface
import androidx.core.content.FileProvider
import com.seemless.core.recap.PeriodRecap
import com.seemless.core.recap.RecapPeriod
import java.io.File
import java.time.format.DateTimeFormatter
import java.util.Locale

/** A shareable image of a recap (1080×1350). Only what the recap shows; no account or device details. */
object RecapCard {
    const val W = 1080
    const val H = 1350

    fun title(r: PeriodRecap): String = when (r.period) {
        RecapPeriod.DAY -> "My day in music"
        RecapPeriod.WEEK -> "My week in music"
        RecapPeriod.MONTH -> "My " + r.start.format(DateTimeFormatter.ofPattern("MMMM yyyy", Locale.getDefault())) + " in music"
        RecapPeriod.YEAR -> "My ${r.start.year} in music"
    }

    fun render(r: PeriodRecap, accent: Int): Bitmap {
        val bmp = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val bg = Paint().apply { shader = LinearGradient(0f, 0f, W.toFloat(), H.toFloat(), accent, 0xFF101014.toInt(), Shader.TileMode.CLAMP) }
        c.drawRect(0f, 0f, W.toFloat(), H.toFloat(), bg)
        fun paint(size: Float, bold: Boolean = false, alpha: Int = 255) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFFFFFFFF.toInt(); this.alpha = alpha; textSize = size
            typeface = Typeface.create(Typeface.DEFAULT, if (bold) Typeface.BOLD else Typeface.NORMAL)
        }
        val left = 80f
        var y = 150f
        c.drawText(title(r), left, y, paint(56f, bold = true))
        y += 70f
        val range = if (r.start == r.end) r.start.format(DateTimeFormatter.ofPattern("d MMM yyyy")) else
            r.start.format(DateTimeFormatter.ofPattern("d MMM")) + " – " + r.end.format(DateTimeFormatter.ofPattern("d MMM yyyy"))
        c.drawText(range, left, y, paint(36f, alpha = 190))
        y += 210f
        c.drawText("%,d".format(r.listenedMs / 60_000), left, y, paint(190f, bold = true))
        y += 70f
        c.drawText("minutes · ${r.plays} plays · ${r.uniqueArtists} artists", left, y, paint(40f, alpha = 220))
        y += 120f
        fun list(heading: String, items: List<String>) {
            if (items.isEmpty()) return
            c.drawText(heading, left, y, paint(38f, bold = true, alpha = 210)); y += 64f
            items.take(5).forEachIndexed { i, s -> c.drawText(ellipsize("${i + 1}  $s", paint(42f), W - 2 * left), left, y, paint(42f)); y += 58f }
            y += 40f
        }
        list("Top songs", r.topTracks.map { t -> t.label + (t.sub?.let { " — $it" } ?: "") })
        list("Top artists", r.topArtists.map { it.label })
        c.drawText("Seemless", left, H - 80f, paint(36f, bold = true, alpha = 200))
        return bmp
    }

    private fun ellipsize(s: String, p: Paint, max: Float): String {
        if (p.measureText(s) <= max) return s
        var end = s.length
        while (end > 1 && p.measureText(s.substring(0, end) + "…") > max) end--
        return s.substring(0, end) + "…"
    }

    /** Writes the card to the cache and opens the system share sheet. */
    fun share(context: Context, r: PeriodRecap, accent: Int) {
        val dir = File(context.cacheDir, "share").apply { mkdirs() }
        val f = File(dir, "seemless-recap.png")
        f.outputStream().use { render(r, accent).compress(Bitmap.CompressFormat.PNG, 100, it) }
        val uri = FileProvider.getUriForFile(context, context.packageName + ".share", f)
        val send = Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, "Share recap").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}
