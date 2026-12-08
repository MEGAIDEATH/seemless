package com.seemless.core.library

import com.seemless.core.portable.Json
import com.seemless.core.text.TextKey

/** What a smart playlist rule can look at, for one track (same on every platform). */
data class TrackFacts(
    val id: Long,
    val title: String,
    val artist: String?,
    val album: String?,
    val albumArtist: String?,
    val genre: String?,
    /** Codec as shown to the user (FLAC, ALAC, MP3, AAC, Vorbis, Opus, PCM...). */
    val format: String?,
    val sampleRate: Int?,
    val bitDepth: Int?,
    val rating: Int,
    val favorite: Boolean,
    val disliked: Boolean,
    val playCount: Int,
    val skipCount: Int,
    val dateAdded: Long,
    val lastPlayedAt: Long?,
    val loopStatus: LoopState,
    /** null when not known yet. */
    val hasLyrics: Boolean?,
    val hasArtwork: Boolean,
)

enum class LoopState(val label: String) {
    LOOPABLE("Has a seamless loop"),
    UNLOOPABLE("Marked unloopable"),
    AWAITING("Not analysed yet"),
    NO_LOOP("No suitable loop"),
    FAILED("Analysis failed"),
}

enum class SmartField(val label: String, val kind: Kind) {
    ARTIST("Artist", Kind.TEXT), ALBUM("Album", Kind.TEXT), GENRE("Genre", Kind.TEXT), TITLE("Title", Kind.TEXT),
    FORMAT("File format", Kind.TEXT),
    RATING("Rating", Kind.NUMBER), PLAY_COUNT("Play count", Kind.NUMBER), SKIP_COUNT("Skip count", Kind.NUMBER),
    SAMPLE_RATE("Sample rate (Hz)", Kind.NUMBER), BIT_DEPTH("Bit depth", Kind.NUMBER),
    ADDED_DAYS_AGO("Added (days ago)", Kind.NUMBER), PLAYED_DAYS_AGO("Last played (days ago)", Kind.NUMBER),
    FAVORITE("Favourite", Kind.FLAG), DISLIKED("Disliked", Kind.FLAG), HAS_LYRICS("Has lyrics", Kind.FLAG), HAS_ARTWORK("Has artwork", Kind.FLAG),
    NEVER_PLAYED("Never played", Kind.FLAG),
    LOOP_STATUS("Loop status", Kind.CHOICE),
    ;
    enum class Kind { TEXT, NUMBER, FLAG, CHOICE }
}

enum class SmartOp(val label: String) {
    IS("is"), IS_NOT("is not"), CONTAINS("contains"), NOT_CONTAINS("does not contain"),
    EQ("="), GT(">"), GTE("≥"), LT("<"), LTE("≤"),
    ;
    companion object {
        fun forKind(k: SmartField.Kind) = when (k) {
            SmartField.Kind.TEXT -> listOf(IS, IS_NOT, CONTAINS, NOT_CONTAINS)
            SmartField.Kind.NUMBER -> listOf(EQ, GT, GTE, LT, LTE)
            SmartField.Kind.FLAG, SmartField.Kind.CHOICE -> listOf(IS, IS_NOT)
        }
    }
}

data class SmartRule(val field: SmartField, val op: SmartOp, val value: String)

enum class SmartSort(val label: String) { TITLE("Title"), ARTIST("Artist"), RECENTLY_ADDED("Recently added"), MOST_PLAYED("Most played"), LEAST_PLAYED("Least played"), MOST_SKIPPED("Most skipped"), RATING("Rating"), RECENTLY_PLAYED("Recently played") }

/** A rule-based playlist: its songs are computed from the library every time it is shown. */
data class SmartPlaylist(
    val id: String,
    val name: String,
    /** true: every rule must hold (AND); false: any rule (OR). */
    val matchAll: Boolean,
    val rules: List<SmartRule>,
    val sort: SmartSort = SmartSort.TITLE,
    /** 0 = no limit. */
    val limit: Int = 0,
    val builtIn: Boolean = false,
)

object SmartPlaylists {
    private const val DAY = 86_400_000L

    fun matches(r: SmartRule, t: TrackFacts, now: Long): Boolean {
        fun text(v: String?): Boolean {
            val a = TextKey.fold(v ?: ""); val b = TextKey.fold(r.value)
            return when (r.op) {
                SmartOp.IS -> a == b; SmartOp.IS_NOT -> a != b
                SmartOp.CONTAINS -> b.isNotEmpty() && a.contains(b); SmartOp.NOT_CONTAINS -> b.isEmpty() || !a.contains(b)
                else -> false
            }
        }
        fun num(v: Long?): Boolean {
            val x = r.value.trim().toDoubleOrNull() ?: return false
            if (v == null) return false
            return when (r.op) {
                SmartOp.EQ -> v.toDouble() == x; SmartOp.GT -> v > x; SmartOp.GTE -> v >= x; SmartOp.LT -> v < x; SmartOp.LTE -> v <= x
                else -> false
            }
        }
        fun flag(v: Boolean?): Boolean {
            if (v == null) return false
            val want = r.value.trim().lowercase() !in setOf("false", "no", "0")
            return if (r.op == SmartOp.IS_NOT) v != want else v == want
        }
        return when (r.field) {
            SmartField.ARTIST -> text(t.artist) || (r.op == SmartOp.IS || r.op == SmartOp.CONTAINS) && text(t.albumArtist)
            SmartField.ALBUM -> text(t.album)
            SmartField.GENRE -> text(t.genre)
            SmartField.TITLE -> text(t.title)
            SmartField.FORMAT -> text(t.format)
            SmartField.RATING -> num(t.rating.toLong())
            SmartField.PLAY_COUNT -> num(t.playCount.toLong())
            SmartField.SKIP_COUNT -> num(t.skipCount.toLong())
            SmartField.SAMPLE_RATE -> num(t.sampleRate?.toLong())
            SmartField.BIT_DEPTH -> num(t.bitDepth?.toLong())
            SmartField.ADDED_DAYS_AGO -> num((now - t.dateAdded) / DAY)
            SmartField.PLAYED_DAYS_AGO -> num(t.lastPlayedAt?.let { (now - it) / DAY })
            SmartField.FAVORITE -> flag(t.favorite)
            SmartField.DISLIKED -> flag(t.disliked)
            SmartField.HAS_LYRICS -> flag(t.hasLyrics)
            SmartField.HAS_ARTWORK -> flag(t.hasArtwork)
            SmartField.NEVER_PLAYED -> flag(t.playCount == 0)
            SmartField.LOOP_STATUS -> (t.loopStatus.name == r.value.trim().uppercase()) == (r.op != SmartOp.IS_NOT)
        }
    }

    fun evaluate(p: SmartPlaylist, tracks: List<TrackFacts>, now: Long = System.currentTimeMillis()): List<TrackFacts> {
        val hits = tracks.filter { t ->
            if (p.rules.isEmpty()) true
            else if (p.matchAll) p.rules.all { matches(it, t, now) } else p.rules.any { matches(it, t, now) }
        }
        val sorted = when (p.sort) {
            SmartSort.TITLE -> hits.sortedBy { it.title.lowercase() }
            SmartSort.ARTIST -> hits.sortedWith(compareBy({ (it.artist ?: "").lowercase() }, { (it.album ?: "").lowercase() }, { it.title.lowercase() }))
            SmartSort.RECENTLY_ADDED -> hits.sortedByDescending { it.dateAdded }
            SmartSort.MOST_PLAYED -> hits.sortedWith(compareByDescending<TrackFacts> { it.playCount }.thenBy { it.title.lowercase() })
            SmartSort.LEAST_PLAYED -> hits.sortedWith(compareBy<TrackFacts> { it.playCount }.thenBy { it.title.lowercase() })
            SmartSort.MOST_SKIPPED -> hits.sortedWith(compareByDescending<TrackFacts> { it.skipCount }.thenBy { it.title.lowercase() })
            SmartSort.RATING -> hits.sortedWith(compareByDescending<TrackFacts> { it.rating }.thenBy { it.title.lowercase() })
            SmartSort.RECENTLY_PLAYED -> hits.sortedByDescending { it.lastPlayedAt ?: 0 }
        }
        return if (p.limit > 0) sorted.take(p.limit) else sorted
    }

    private fun rule(f: SmartField, op: SmartOp, v: String) = SmartRule(f, op, v)

    /** Ready-made smart playlists (the "selected artists / genres" ones are templates the user fills in). */
    val BUILT_IN: List<SmartPlaylist> = listOf(
        // every song marked with the heart, kept up to date by itself
        SmartPlaylist("b:fav", "Favorite Songs", true, listOf(rule(SmartField.FAVORITE, SmartOp.IS, "true")), SmartSort.ARTIST, builtIn = true),
        SmartPlaylist("b:loopable", "Loopable Songs", true, listOf(rule(SmartField.LOOP_STATUS, SmartOp.IS, "LOOPABLE")), builtIn = true),
        SmartPlaylist("b:unloopable", "Unloopable Songs", true, listOf(rule(SmartField.LOOP_STATUS, SmartOp.IS, "UNLOOPABLE")), builtIn = true),
        SmartPlaylist("b:awaiting", "Songs Awaiting Loop Analysis", true, listOf(rule(SmartField.LOOP_STATUS, SmartOp.IS, "AWAITING")), builtIn = true),
        SmartPlaylist("b:never", "Never Played", true, listOf(rule(SmartField.NEVER_PLAYED, SmartOp.IS, "true")), builtIn = true),
        SmartPlaylist("b:recent", "Recently Added", true, listOf(rule(SmartField.ADDED_DAYS_AGO, SmartOp.LTE, "30")), SmartSort.RECENTLY_ADDED, builtIn = true),
        SmartPlaylist("b:most", "Most Played", true, listOf(rule(SmartField.PLAY_COUNT, SmartOp.GT, "0")), SmartSort.MOST_PLAYED, 50, builtIn = true),
        SmartPlaylist("b:least", "Least Played", true, emptyList(), SmartSort.LEAST_PLAYED, 50, builtIn = true),
        SmartPlaylist("b:skipped", "Most Skipped", true, listOf(rule(SmartField.SKIP_COUNT, SmartOp.GT, "0")), SmartSort.MOST_SKIPPED, 50, builtIn = true),
        SmartPlaylist("b:rated", "Highly Rated", true, listOf(rule(SmartField.RATING, SmartOp.GTE, "4")), SmartSort.RATING, builtIn = true),
        SmartPlaylist("b:nolyrics", "Songs Without Lyrics", true, listOf(rule(SmartField.HAS_LYRICS, SmartOp.IS, "false")), SmartSort.ARTIST, builtIn = true),
        SmartPlaylist("b:noart", "Songs Without Artwork", true, listOf(rule(SmartField.HAS_ARTWORK, SmartOp.IS, "false")), SmartSort.ARTIST, builtIn = true),
        SmartPlaylist("b:flac", "FLAC Collection", true, listOf(rule(SmartField.FORMAT, SmartOp.IS, "FLAC")), SmartSort.ARTIST, builtIn = true),
        SmartPlaylist("b:alac", "ALAC Collection", true, listOf(rule(SmartField.FORMAT, SmartOp.IS, "ALAC")), SmartSort.ARTIST, builtIn = true),
    )

    // ------------------------------------------------------------------ storage

    fun toJson(p: SmartPlaylist): String = Json.write(linkedMapOf(
        "name" to p.name, "matchAll" to p.matchAll, "sort" to p.sort.name, "limit" to p.limit,
        "rules" to p.rules.map { linkedMapOf("field" to it.field.name, "op" to it.op.name, "value" to it.value) },
    ))

    fun fromJson(id: String, json: String): SmartPlaylist? = runCatching {
        @Suppress("UNCHECKED_CAST")
        val o = com.seemless.core.portable.JsonObj(Json.parse(json) as Map<String, Any?>)
        SmartPlaylist(
            id, o.str("name") ?: "Smart playlist", o.bool("matchAll") ?: true,
            o.list("rules").mapNotNull { r ->
                @Suppress("UNCHECKED_CAST")
                val x = (r as? Map<String, Any?>)?.let { com.seemless.core.portable.JsonObj(it) } ?: return@mapNotNull null
                val f = runCatching { SmartField.valueOf(x.str("field") ?: "") }.getOrNull() ?: return@mapNotNull null
                val op = runCatching { SmartOp.valueOf(x.str("op") ?: "") }.getOrNull() ?: return@mapNotNull null
                SmartRule(f, op, x.str("value") ?: "")
            },
            runCatching { SmartSort.valueOf(o.str("sort") ?: "") }.getOrDefault(SmartSort.TITLE), o.int("limit") ?: 0,
        )
    }.getOrNull()
}
