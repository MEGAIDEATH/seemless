package com.seemless.core.portable

/**
 * Small JSON reader/writer (RFC 8259) so the shared code needs no serialization library: objects
 * become [Map], arrays [List], numbers [Double] (or [Long] when integral and written as such),
 * plus [String], [Boolean] and null.
 */
object Json {
    fun parse(text: String): Any? = Parser(text).run { val v = value(); skipWs(); if (i != s.length) err("trailing data"); v }

    fun write(value: Any?, indent: String? = "  "): String = StringBuilder().also { write(it, value, indent, "") }.toString()

    private fun write(sb: StringBuilder, v: Any?, indent: String?, cur: String) {
        when (v) {
            null -> sb.append("null")
            is String -> string(sb, v)
            is Boolean -> sb.append(v)
            is Int, is Long, is Short -> sb.append(v.toString())
            is Float -> number(sb, v.toDouble())
            is Double -> number(sb, v)
            is Number -> number(sb, v.toDouble())
            is Map<*, *> -> {
                if (v.isEmpty()) { sb.append("{}"); return }
                sb.append('{')
                val next = if (indent != null) cur + indent else ""
                var first = true
                for ((k, value) in v) {
                    if (!first) sb.append(',')
                    first = false
                    if (indent != null) sb.append('\n').append(next)
                    string(sb, k.toString()); sb.append(if (indent != null) ": " else ":")
                    write(sb, value, indent, next)
                }
                if (indent != null) sb.append('\n').append(cur)
                sb.append('}')
            }
            is Iterable<*> -> {
                val list = v.toList()
                if (list.isEmpty()) { sb.append("[]"); return }
                // short arrays of numbers stay on one line
                val inline = indent == null || list.all { it is Number }
                sb.append('[')
                val next = if (indent != null) cur + indent else ""
                list.forEachIndexed { i, e ->
                    if (i > 0) sb.append(',')
                    if (!inline) sb.append('\n').append(next)
                    write(sb, e, indent, next)
                }
                if (!inline) sb.append('\n').append(cur)
                sb.append(']')
            }
            is FloatArray -> write(sb, v.toList(), indent, cur)
            is DoubleArray -> write(sb, v.toList(), indent, cur)
            is IntArray -> write(sb, v.toList(), indent, cur)
            is LongArray -> write(sb, v.toList(), indent, cur)
            else -> string(sb, v.toString())
        }
    }

    private fun number(sb: StringBuilder, d: Double) {
        if (d.isNaN() || d.isInfinite()) { sb.append("null"); return }
        if (d == Math.rint(d) && kotlin.math.abs(d) < 1e15) sb.append(d.toLong()) else sb.append(d.toString())
    }

    private fun string(sb: StringBuilder, s: String) {
        sb.append('"')
        for (c in s) when (c) {
            '"' -> sb.append("\\\""); '\\' -> sb.append("\\\\"); '\n' -> sb.append("\\n"); '\r' -> sb.append("\\r"); '\t' -> sb.append("\\t")
            '\b' -> sb.append("\\b"); '\u000c' -> sb.append("\\f")
            else -> if (c < ' ') sb.append("\\u%04x".format(c.code)) else sb.append(c)
        }
        sb.append('"')
    }

    private class Parser(val s: String) {
        var i = 0
        fun err(m: String): Nothing = throw IllegalArgumentException("Invalid JSON at $i: $m")
        fun skipWs() { while (i < s.length && s[i].isWhitespace()) i++ }
        fun value(): Any? {
            skipWs()
            if (i >= s.length) err("unexpected end")
            return when (s[i]) {
                '{' -> obj()
                '[' -> arr()
                '"' -> str()
                't' -> lit("true", true)
                'f' -> lit("false", false)
                'n' -> lit("null", null)
                else -> num()
            }
        }
        fun lit(w: String, v: Any?): Any? { if (!s.startsWith(w, i)) err("expected $w"); i += w.length; return v }
        fun obj(): Map<String, Any?> {
            val m = LinkedHashMap<String, Any?>(); i++
            skipWs(); if (i < s.length && s[i] == '}') { i++; return m }
            while (true) {
                skipWs(); if (i >= s.length || s[i] != '"') err("expected key")
                val k = str(); skipWs(); if (i >= s.length || s[i] != ':') err("expected :"); i++
                m[k] = value(); skipWs()
                if (i >= s.length) err("unterminated object")
                when (s[i]) { ',' -> i++; '}' -> { i++; return m } else -> err("expected , or }") }
            }
        }
        fun arr(): List<Any?> {
            val l = ArrayList<Any?>(); i++
            skipWs(); if (i < s.length && s[i] == ']') { i++; return l }
            while (true) {
                l += value(); skipWs()
                if (i >= s.length) err("unterminated array")
                when (s[i]) { ',' -> i++; ']' -> { i++; return l } else -> err("expected , or ]") }
            }
        }
        fun str(): String {
            val sb = StringBuilder(); i++
            while (true) {
                if (i >= s.length) err("unterminated string")
                val c = s[i++]
                when (c) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (i >= s.length) err("bad escape")
                        when (val e = s[i++]) {
                            '"' -> sb.append('"'); '\\' -> sb.append('\\'); '/' -> sb.append('/')
                            'b' -> sb.append('\b'); 'f' -> sb.append('\u000c'); 'n' -> sb.append('\n'); 'r' -> sb.append('\r'); 't' -> sb.append('\t')
                            'u' -> { if (i + 4 > s.length) err("bad unicode"); sb.append(s.substring(i, i + 4).toInt(16).toChar()); i += 4 }
                            else -> err("bad escape $e")
                        }
                    }
                    else -> sb.append(c)
                }
            }
        }
        fun num(): Any {
            val st = i
            if (s[i] == '-') i++
            while (i < s.length && (s[i].isDigit() || s[i] in ".eE+-")) i++
            val t = s.substring(st, i)
            if (t.isEmpty() || t == "-") err("bad number")
            return if (t.none { it in ".eE" }) t.toLongOrNull() ?: t.toDouble() else t.toDouble()
        }
    }
}

/** Typed access helpers for parsed JSON. */
@Suppress("UNCHECKED_CAST")
class JsonObj(val map: Map<String, Any?>) {
    fun str(k: String): String? = map[k] as? String
    fun long(k: String): Long? = (map[k] as? Number)?.toLong()
    fun int(k: String): Int? = (map[k] as? Number)?.toInt()
    fun double(k: String): Double? = (map[k] as? Number)?.toDouble()
    fun bool(k: String): Boolean? = map[k] as? Boolean
    fun obj(k: String): JsonObj? = (map[k] as? Map<String, Any?>)?.let(::JsonObj)
    fun list(k: String): List<Any?> = map[k] as? List<Any?> ?: emptyList()
    fun objects(k: String): List<JsonObj> = list(k).mapNotNull { (it as? Map<String, Any?>)?.let(::JsonObj) }
    fun floats(k: String): FloatArray? = (map[k] as? List<*>)?.let { l -> FloatArray(l.size) { (l[it] as? Number)?.toFloat() ?: 0f } }
}
