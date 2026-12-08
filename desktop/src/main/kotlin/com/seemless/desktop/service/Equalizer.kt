package com.seemless.desktop.service

import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import com.seemless.desktop.audio.DesktopEngine
import com.seemless.desktop.data.Database
import com.seemless.loopengine.EqProfile
import com.seemless.loopengine.GraphicEqualizer

/** Desktop equalizer settings (same presets and profile format as Android). */
class Equalizer(private val db: Database, private val engine: DesktopEngine) {
    var enabled: Boolean = db.flag("eqEnabled", false)
        private set
    var profile: EqProfile = db.setting("eqProfile")?.let(::fromJson) ?: EqProfile.FLAT
        private set
    var custom: List<EqProfile> = db.setting("eqCustom")?.let(::listFromJson) ?: emptyList()
        private set

    init { apply() }

    fun setEnabled(v: Boolean) { enabled = v; db.setSetting("eqEnabled", v.toString()); apply() }
    fun setProfile(p: EqProfile) { profile = p; db.setSetting("eqProfile", Json.write(toMap(p))); apply() }
    fun savePreset(p: EqProfile) { custom = custom.filter { it.name != p.name } + p; db.setSetting("eqCustom", Json.write(custom.map(::toMap))) }
    fun deletePreset(name: String) { custom = custom.filter { it.name != name }; db.setSetting("eqCustom", Json.write(custom.map(::toMap))) }

    private fun apply() = engine.setEqualizer(if (enabled) profile else null)

    companion object {
        fun toMap(p: EqProfile): Map<String, Any?> = linkedMapOf("name" to p.name, "gains" to p.gainsDb, "preamp" to p.preampDb, "protect" to p.clippingProtection)
        @Suppress("UNCHECKED_CAST")
        fun fromJson(s: String): EqProfile? = runCatching { fromObj(JsonObj(Json.parse(s) as Map<String, Any?>)) }.getOrNull()
        @Suppress("UNCHECKED_CAST")
        fun listFromJson(s: String): List<EqProfile> = runCatching { (Json.parse(s) as List<*>).mapNotNull { (it as? Map<String, Any?>)?.let { m -> fromObj(JsonObj(m)) } } }.getOrDefault(emptyList())
        private fun fromObj(o: JsonObj): EqProfile? = runCatching {
            val g = o.list("gains").map { (it as Number).toDouble() }
            if (g.size != GraphicEqualizer.BANDS_HZ.size) return null
            EqProfile(o.str("name") ?: "Custom", g, (o.map["preamp"] as? Number)?.toDouble() ?: 0.0, o.bool("protect") ?: true)
        }.getOrNull()
    }
}
