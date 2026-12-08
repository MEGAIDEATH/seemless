package com.seemless.app.eq

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import com.seemless.loopengine.EqProfile
import com.seemless.loopengine.GraphicEqualizer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

/** Where sound is going, for per-output equalizer settings. */
enum class OutputKind(val label: String) { SPEAKER("Phone speaker"), WIRED("Wired headphones"), BLUETOOTH("Bluetooth"), USB("USB audio"), OTHER("Other outputs") }

/**
 * Applies the user's equalizer to the audio engine: the global profile, or the profile chosen for
 * the current output when "different settings per output" is on. Audio files are never changed;
 * with the equalizer off (or flat) the engine does no equalizer processing at all.
 */
class EqualizerController(context: Context, private val settings: SettingsRepository, private val engine: SeemlessAudioEngine, scope: CoroutineScope) {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var last: AppSettings? = null
    private val _output = MutableStateFlow(currentOutput())
    val output: StateFlow<OutputKind> = _output

    init {
        audio.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = refreshOutput()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = refreshOutput()
        }, null)
        scope.launch { settings.settings.collect { s -> last = s; apply() } }
    }

    private fun refreshOutput() { _output.value = currentOutput(); apply() }

    private fun currentOutput(): OutputKind {
        val outs = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }
        return when {
            outs.any { it == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || it == AudioDeviceInfo.TYPE_BLE_HEADSET || it == AudioDeviceInfo.TYPE_BLE_SPEAKER } -> OutputKind.BLUETOOTH
            outs.any { it == AudioDeviceInfo.TYPE_USB_HEADSET || it == AudioDeviceInfo.TYPE_USB_DEVICE } -> OutputKind.USB
            outs.any { it == AudioDeviceInfo.TYPE_WIRED_HEADPHONES || it == AudioDeviceInfo.TYPE_WIRED_HEADSET } -> OutputKind.WIRED
            else -> OutputKind.SPEAKER
        }
    }

    private fun apply() {
        val s = last ?: return
        engine.setEqualizer(if (s.eqEnabled) profileFor(s, _output.value) else null)
    }

    companion object {
        fun profileFor(s: AppSettings, out: OutputKind): EqProfile =
            (if (s.eqPerOutput) outputMap(s)[out] else null) ?: s.eqProfileJson?.let(::fromJson) ?: EqProfile.FLAT

        fun outputMap(s: AppSettings): Map<OutputKind, EqProfile> = runCatching {
            @Suppress("UNCHECKED_CAST")
            (Json.parse(s.eqOutputJson ?: "{}") as Map<String, Any?>).mapNotNull { (k, v) ->
                val kind = runCatching { OutputKind.valueOf(k) }.getOrNull() ?: return@mapNotNull null
                @Suppress("UNCHECKED_CAST")
                val p = (v as? Map<String, Any?>)?.let { fromObj(JsonObj(it)) } ?: return@mapNotNull null
                kind to p
            }.toMap()
        }.getOrDefault(emptyMap())

        fun withOutput(s: AppSettings, out: OutputKind, p: EqProfile): String =
            Json.write(outputMap(s).plus(out to p).mapKeys { it.key.name }.mapValues { toMap(it.value) })

        fun customPresets(s: AppSettings): List<EqProfile> = runCatching {
            (Json.parse(s.eqCustomJson ?: "[]") as List<*>).mapNotNull { v ->
                @Suppress("UNCHECKED_CAST")
                (v as? Map<String, Any?>)?.let { fromObj(JsonObj(it)) }
            }
        }.getOrDefault(emptyList())

        fun withCustom(s: AppSettings, p: EqProfile): String = Json.write(customPresets(s).filter { it.name != p.name }.plus(p).map(::toMap))
        fun withoutCustom(s: AppSettings, name: String): String = Json.write(customPresets(s).filter { it.name != name }.map(::toMap))

        fun toMap(p: EqProfile): Map<String, Any?> = linkedMapOf("name" to p.name, "gains" to p.gainsDb, "preamp" to p.preampDb, "protect" to p.clippingProtection)
        fun toJson(p: EqProfile): String = Json.write(toMap(p))
        fun fromJson(json: String): EqProfile? = runCatching {
            @Suppress("UNCHECKED_CAST")
            fromObj(JsonObj(Json.parse(json) as Map<String, Any?>))
        }.getOrNull()

        private fun fromObj(o: JsonObj): EqProfile? = runCatching {
            val g = o.list("gains").map { (it as Number).toDouble() }
            if (g.size != GraphicEqualizer.BANDS_HZ.size) return null
            EqProfile(o.str("name") ?: "Custom", g, (o.map["preamp"] as? Number)?.toDouble() ?: 0.0, o.bool("protect") ?: true)
        }.getOrNull()
    }
}
