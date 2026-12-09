package com.seemless.app.ui.theme

import android.graphics.BitmapFactory
import androidx.core.graphics.ColorUtils
import androidx.palette.graphics.Palette
import com.seemless.app.AppContainer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

/**
 * An accent colour taken from a song's artwork, analysed on the phone from a small decoded copy
 * of the image and kept per artwork file, so each cover is analysed once.
 */
class ArtworkAccent(private val c: AppContainer) {
    private val byFile = ConcurrentHashMap<String, Int>()

    /** ARGB accent for [trackId]'s artwork, or null (no artwork, or too grey to use). */
    suspend fun accentFor(trackId: Long): Int? = withContext(Dispatchers.IO) {
        val t = c.db.tracks().byId(trackId) ?: return@withContext null
        val file = c.artwork.fileFor(t) ?: return@withContext null
        val key = file.path + ":" + file.lastModified()
        byFile[key]?.let { return@withContext it.takeIf { v -> v != 0 } }
        val bmp = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = 8 }) ?: return@withContext null
        val p = Palette.from(bmp).maximumColorCount(16).generate()
        bmp.recycle()
        val v = pick(p)
        byFile[key] = v ?: 0
        v
    }

    /** The most present colourful swatch, brought to a lightness that reads well as an accent. */
    private fun pick(p: Palette): Int? {
        val candidates = listOfNotNull(p.vibrantSwatch, p.lightVibrantSwatch, p.darkVibrantSwatch, p.mutedSwatch, p.dominantSwatch)
        val hsl = FloatArray(3)
        val best = candidates.filter { ColorUtils.colorToHSL(it.rgb, hsl); hsl[1] >= 0.22f }.maxByOrNull { it.population } ?: return null
        ColorUtils.colorToHSL(best.rgb, hsl)
        hsl[1] = hsl[1].coerceIn(0.45f, 0.9f)
        hsl[2] = hsl[2].coerceIn(0.45f, 0.62f)
        return ColorUtils.HSLToColor(hsl)
    }
}
