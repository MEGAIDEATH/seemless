package com.seemless.app.recap

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.FileProvider
import com.seemless.core.recap.AchievementCategory
import com.seemless.core.recap.AchievementState
import com.seemless.core.recap.Achievements
import java.io.File
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * Seemless's own achievement artwork: every category has its own medal outline and colour, and
 * the tier (1st, 2nd, … threshold of the category) shows as pips under the medal. Used on screen
 * (Compose draws the same paths) and in the share image.
 */
object AchievementArt {
    fun hue(c: AchievementCategory): Int = when (c) {
        AchievementCategory.TIME -> 0xFFFF9F0A; AchievementCategory.ARTISTS -> 0xFFBF5AF2; AchievementCategory.TRACKS -> 0xFF0A84FF
        AchievementCategory.ALBUMS -> 0xFF30D158; AchievementCategory.GENRES -> 0xFFFF375F; AchievementCategory.DAYS -> 0xFF64D2FF
        AchievementCategory.RECAPS -> 0xFFFFD60A; AchievementCategory.SEAMLESS -> 0xFF8E7CFF
        AchievementCategory.PLAYS -> 0xFF5E5CE6; AchievementCategory.COLLECTION -> 0xFFAC8E68
    }.toInt()

    /** 1-based position of [a] among its category's achievements, and how many there are. */
    fun tier(a: AchievementState): Pair<Int, Int> {
        val same = Achievements.ALL.filter { it.category == a.def.category && it.measure == a.def.measure }
        return (same.indexOfFirst { it.id == a.def.id } + 1).coerceAtLeast(1) to same.size
    }

    /** The medal outline for a category, centred in a [size]×[size] square. */
    fun medal(c: AchievementCategory, size: Float): Path {
        val cx = size / 2; val cy = size / 2; val r = size * 0.46f
        fun polygon(n: Int, inner: Float = 1f, rot: Double = -PI / 2): Path = Path().apply {
            val pts = if (inner < 1f) n * 2 else n
            for (i in 0 until pts) {
                val rr = if (inner < 1f && i % 2 == 1) r * inner else r
                val a = rot + 2 * PI * i / pts
                val x = cx + (rr * cos(a)).toFloat(); val y = cy + (rr * sin(a)).toFloat()
                if (i == 0) moveTo(x, y) else lineTo(x, y)
            }
            close()
        }
        return when (c) {
            AchievementCategory.TIME -> polygon(12, 0.86f)           // sun
            AchievementCategory.PLAYS -> polygon(6)                   // hexagon
            AchievementCategory.ARTISTS -> polygon(5, 0.62f)          // star
            AchievementCategory.TRACKS -> polygon(8, rot = -PI / 8)   // octagon
            AchievementCategory.GENRES -> polygon(4)                  // diamond
            AchievementCategory.DAYS -> Path().apply { addRoundRect(cx - r * 0.86f, cy - r * 0.86f, cx + r * 0.86f, cy + r * 0.86f, r * 0.3f, r * 0.3f, Path.Direction.CW) }
            AchievementCategory.RECAPS -> Path().apply {              // shield
                moveTo(cx, cy - r); lineTo(cx + r * 0.85f, cy - r * 0.6f); lineTo(cx + r * 0.75f, cy + r * 0.25f)
                quadTo(cx + r * 0.45f, cy + r * 0.8f, cx, cy + r); quadTo(cx - r * 0.45f, cy + r * 0.8f, cx - r * 0.75f, cy + r * 0.25f)
                lineTo(cx - r * 0.85f, cy - r * 0.6f); close()
            }
            AchievementCategory.SEAMLESS -> polygon(16, 0.9f)         // rosette
            AchievementCategory.COLLECTION -> polygon(6, rot = 0.0)   // flat hexagon
            AchievementCategory.ALBUMS -> Path().apply { addCircle(cx, cy, r, Path.Direction.CW) }  // record
        }
    }

    /** A shareable image (1080×1350): the medal, name, description, milestone, unlock date and the Seemless name. */
    fun render(a: AchievementState): Bitmap {
        val w = 1080; val h = 1350
        val hue = hue(a.def.category)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), Paint().apply { shader = LinearGradient(0f, 0f, 0f, h.toFloat(), 0xFF15151C.toInt(), 0xFF07070A.toInt(), Shader.TileMode.CLAMP) })
        c.drawCircle(w / 2f, 470f, 420f, Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = RadialGradient(w / 2f, 470f, 420f, (hue and 0x00FFFFFF) or 0x66000000, 0x00000000, Shader.TileMode.CLAMP) })
        val ms = 420f
        c.save(); c.translate((w - ms) / 2, 260f)
        drawMedal(c, a, ms)
        c.restore()
        fun paint(size: Float, bold: Boolean = false, color: Int = 0xFFFFFFFF.toInt()) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color; textSize = size; textAlign = Paint.Align.CENTER; typeface = Typeface.create(Typeface.DEFAULT, if (bold) Typeface.BOLD else Typeface.NORMAL)
        }
        c.drawText("ACHIEVEMENT UNLOCKED", w / 2f, 170f, paint(34f, true, hue))
        c.drawText(a.def.title, w / 2f, 830f, paint(78f, true))
        c.drawText(a.def.description, w / 2f, 905f, paint(42f, color = 0xCCFFFFFF.toInt()))
        c.drawText("Milestone %,d · %s".format(a.def.target, a.def.category.title), w / 2f, 980f, paint(38f, color = 0x99FFFFFF.toInt()))
        a.unlockedAt?.let { c.drawText("Unlocked " + it.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG)), w / 2f, 1040f, paint(38f, color = 0x99FFFFFF.toInt())) }
        c.drawText("Seemless", w / 2f, h - 90f, paint(44f, true, 0xDDFFFFFF.toInt()))
        return bmp
    }

    /** Draws the medal (outline, gradient, inner ring, short milestone and tier pips) into [size]×[size]. */
    fun drawMedal(c: Canvas, a: AchievementState, size: Float) {
        val hue = hue(a.def.category)
        // locked: the whole medal is drawn in grey
        if (!a.unlocked) c.saveLayer(0f, 0f, size, size, Paint().apply { colorFilter = ColorMatrixColorFilter(ColorMatrix().apply { setSaturation(0f) }) })
        val p = medal(a.def.category, size * 0.9f)
        c.save(); c.translate(size * 0.05f, 0f)
        c.drawPath(p, Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = LinearGradient(0f, 0f, size, size, lighten(hue), hue, Shader.TileMode.CLAMP) })
        c.drawPath(p, Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = size * 0.025f; color = 0x55FFFFFF })
        val m = size * 0.45f
        c.drawCircle(m, m, size * 0.25f, Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = size * 0.012f; color = 0x88FFFFFF.toInt() })
        c.drawText(short(a.def.target), m, m + size * 0.07f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFFFFFFFF.toInt(); textSize = size * 0.19f; textAlign = Paint.Align.CENTER; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        })
        c.restore()
        val (t, n) = tier(a)
        val pip = size * 0.03f
        val total = n * pip * 3
        for (i in 0 until n) c.drawCircle(size / 2 - total / 2 + pip * 1.5f + i * pip * 3, size * 0.97f, pip, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = if (i < t) hue else 0x44FFFFFF })
        if (!a.unlocked) c.restore()
    }

    fun short(n: Int): String = when {
        n >= 1000 && n % 1000 == 0 -> "${n / 1000}K"
        n >= 1000 -> "%.1fK".format(n / 1000.0)
        else -> "$n"
    }

    private fun lighten(c: Int): Int {
        val r = (c shr 16 and 0xff); val g = (c shr 8 and 0xff); val b = (c and 0xff)
        fun l(v: Int) = v + (255 - v) * 2 / 5
        return (0xFF shl 24) or (l(r) shl 16) or (l(g) shl 8) or l(b)
    }

    /** Opens the share sheet with the image (nothing is posted by Seemless). */
    fun share(context: Context, a: AchievementState) {
        val dir = File(context.cacheDir, "share").apply { mkdirs() }
        val f = File(dir, "seemless-achievement.png")
        f.outputStream().use { render(a).compress(Bitmap.CompressFormat.PNG, 100, it) }
        val uri = FileProvider.getUriForFile(context, context.packageName + ".share", f)
        val send = Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, "Share achievement").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** Saves the image to Pictures/Seemless; returns its address, or null if it could not be saved. */
    fun save(context: Context, a: AchievementState): Uri? = runCatching {
        // before Android 10 this would need the storage permission, which Seemless does not ask for
        if (Build.VERSION.SDK_INT < 29) return null
        val name = "Seemless " + a.def.title.replace(Regex("[^A-Za-z0-9 ]"), "") + ".png"
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Seemless")
        }
        val uri = context.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return null
        context.contentResolver.openOutputStream(uri)?.use { render(a).compress(Bitmap.CompressFormat.PNG, 100, it) } ?: return null
        uri
    }.getOrNull()
}
