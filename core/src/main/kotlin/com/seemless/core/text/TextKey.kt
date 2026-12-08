package com.seemless.core.text

import java.text.Normalizer

/**
 * Normalised keys for artist, album and track names, so "The Beatles", "Beatles" and "the beatles "
 * count once, "Björk" and "Bjork" match, and "Artist feat. Guest" counts for Artist.
 * Placeholder names ("Unknown artist", "<unknown>") give null: they are not an artist.
 */
object TextKey {
    private val FEATURING = Regex("""\s+(feat\.?|ft\.?|featuring|with)\s+.*$""", RegexOption.IGNORE_CASE)
    private val BRACKETED_FEAT = Regex("""\s*[(\[]\s*(feat\.?|ft\.?|featuring)\s+[^)\]]*[)\]]""", RegexOption.IGNORE_CASE)
    private val NON_WORD = Regex("""[^\p{L}\p{N}]+""")
    private val MARKS = Regex("""\p{M}+""")
    private val PLACEHOLDERS = setOf("", "unknown", "unknown artist", "unknown album", "various", "various artists", "va", "unknown title", "untitled", "track")

    fun fold(s: String): String =
        MARKS.replace(Normalizer.normalize(s.trim().lowercase(), Normalizer.Form.NFKD), "")
            .replace("&", " and ").let { NON_WORD.replace(it, " ") }.trim().replace(Regex("\\s+"), " ")

    /** Primary artist key, or null for a missing/placeholder artist. */
    fun artist(name: String?): String? {
        if (name == null) return null
        val primary = name.split(';', '/', '\u0000').first().let { BRACKETED_FEAT.replace(it, "") }.let { FEATURING.replace(it, "") }
        var k = fold(primary)
        if (k.startsWith("the ")) k = k.removePrefix("the ")
        return k.takeUnless { it in PLACEHOLDERS || name.trim().startsWith("<") }
    }

    fun album(artist: String?, album: String?): String? {
        val a = album?.let(::fold)?.takeUnless { it in PLACEHOLDERS } ?: return null
        return (artist(artist) ?: "?") + "\u0001" + a
    }

    fun title(t: String?): String = fold(BRACKETED_FEAT.replace(t ?: "", ""))

    fun track(artist: String?, title: String?): String = (artist(artist) ?: "?") + "\u0001" + title(title)

    fun genre(g: String?): String? = g?.let(::fold)?.takeUnless { it in PLACEHOLDERS || it == "other" }
}
