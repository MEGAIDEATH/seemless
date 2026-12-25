// Kotlin reference values for loudness (BS.1770-4), equalizer response/output and spectrum levels
// on the iOS test fixtures. Output: dsp_goldens.json. See ios/scripts/make_history_goldens.sh.
import com.seemless.loopengine.*
import java.io.File
import kotlin.math.*

fun main(args: Array<String>) {
    val dir = File(args[0])
    val sb = StringBuilder("{\n\"loudness\": {\n")
    val names = listOf("groove", "ambient", "noise", "silence_gap")
    sb.append(names.joinToString(",\n") { n ->
        val r = LoudnessMeter.measure(RawPcmSource.open(FileChannelInput.open(File(dir, "$n.wav"))))
        val g = LoudnessNormalization.decide(r, -18.0, 0.0)
        "\"$n\": {\"lufs\": ${r.integratedLufs}, \"tp\": ${r.truePeakDb}, \"sp\": ${r.samplePeakDb}, \"sec\": ${r.measuredSeconds}, \"gain\": ${g.appliedDb}, \"limited\": ${g.peakLimited}}"
    })
    sb.append("\n},\n\"eq\": [\n")
    val eqOut = ArrayList<String>()
    for (p in EqProfile.PRESETS) {
        val eq = GraphicEqualizer(44100, 2); eq.setProfile(p)
        val resp = listOf(31.0, 100.0, 1000.0, 5000.0, 16000.0).map { eq.responseDb(it) }
        // impulse-ish test signal, processed in two buffers to check state carry-over
        val buf = FloatArray(2 * 512) { i -> if (i / 2 == 3) 0.5f else (sin(i * 0.01) * 0.1).toFloat() }
        eq.process(buf, 256)
        val tail = buf.copyOfRange(512, 1024); eq.process(tail, 256); System.arraycopy(tail, 0, buf, 512, 512)
        var sum = 0.0; for (x in buf) sum += x * x
        eqOut += "{\"name\": \"${p.name}\", \"resp\": [${resp.joinToString(",")}], \"energy\": $sum, \"s100\": ${buf[200]}, \"s700\": ${buf[700]}}"
    }
    sb.append(eqOut.joinToString(",\n")).append("\n],\n")
    val sp = SpectrumAnalyzer(44100)
    val sig = FloatArray(4096 * 2) { i -> (sin(2 * PI * 1000.0 * (i / 2) / 44100) * 0.5).toFloat() }
    sp.feed(sig, 4096, 2)
    sb.append("\"spectrum1k\": {\"levels\": [${sp.levels().joinToString(",")}], \"band\": ${sp.bandOf(1000.0)}},\n")
    // AutoMix analysis of the fixtures
    sb.append("\"mix\": {\n").append(names.joinToString(",\n") { n ->
        val m = MixAnalyzer.analyze(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(File(dir, "$n.wav"))) })
        "\"$n\": {\"dur\": ${m.durationSec}, \"s0\": ${m.soundStartSec}, \"s1\": ${m.soundEndSec}, \"bpm\": ${m.bpm}, \"stab\": ${m.tempoStability}, \"b0\": ${m.firstBeatSec}, " +
            "\"dp\": ${m.downbeatPhase}, \"dc\": ${m.downbeatConfidence}, \"key\": ${m.keyRoot}, \"minor\": ${m.keyMinor}, \"kc\": ${m.keyConfidence}, " +
            "\"energy\": [${m.barEnergyDb.joinToString(",")}], \"bass\": [${m.barBassShare.joinToString(",")}], \"intro\": ${m.introEndSec}, \"outro\": ${m.outroStartSec}}"
    }).append("\n},\n")
    // planner on synthetic analyses
    fun ma(bpm: Double, key: Int, minor: Boolean, dur: Double, outro: Double, bass: Double) = MixAnalysis(durationSec = dur, soundStartSec = 0.4, soundEndSec = dur - 1, bpm = bpm,
        tempoStability = 0.9, firstBeatSec = 0.37, downbeatPhase = 1, downbeatConfidence = 0.7, keyRoot = key, keyMinor = minor, keyConfidence = 0.5,
        barEnergyDb = List(80) { -12.0 }, barBassShare = List(80) { bass }, barMidBusy = List(80) { 0.1 }, introEndSec = 8.0, outroStartSec = outro)
    val cases = listOf(
        Triple(ma(124.0, 0, false, 240.0, 200.0, 0.4), ma(126.0, 7, false, 200.0, 180.0, 0.3), MixPreferences()),
        Triple(ma(124.0, 0, false, 240.0, 230.0, 0.1), ma(62.5, 9, true, 200.0, 180.0, 0.3), MixPreferences()),
        Triple(ma(124.0, 0, false, 240.0, 200.0, 0.4), ma(140.0, 3, false, 200.0, 180.0, 0.3), MixPreferences()),
        Triple(ma(124.0, 0, false, 240.0, 200.0, 0.4), ma(124.0, 0, false, 200.0, 180.0, 0.3), MixPreferences(style = MixStyle.CROSSFADE, crossfadeSec = 8.0)),
    )
    sb.append("\"plans\": [\n").append(cases.joinToString(",\n") { (a, b, pr) ->
        val p = MixPlanner.plan(a, b, false, pr)
        "{\"style\": \"${p.style}\", \"bypass\": ${p.bypass?.let { "\"$it\"" } ?: "null"}, \"out\": ${p.outStartSec}, \"in\": ${p.inStartSec}, \"overlap\": ${p.overlapSec}, " +
            "\"stretch\": ${p.stretch}, \"swap\": ${p.bassSwap}, \"compat\": ${p.compatibility}, \"why\": \"${p.explanation}\"}"
    }).append("\n],\n")
    // transition render: groove -> ambient-rate-independent: groove with itself, stretched 3 %, bass swap
    val plan = MixPlan(MixStyle.BEAT_MATCHED, null, 10.0, 2.0, 4.0, 1.03, true, 0.8, "test")
    val sa = RawPcmSource.open(FileChannelInput.open(File(dir, "groove.wav"))).also { it.seekTo(220500) }
    val sbb = RawPcmSource.open(FileChannelInput.open(File(dir, "groove.wav"))).also { it.seekTo(44100) }
    val tr = MixTransition({ d, k -> sa.read(d, k) }, { d, k -> sbb.read(d, k) }, sa.channels, sa.sampleRate, plan, 0.9f, 0.8f, 0.48)
    val out = FloatArray(1000 * sa.channels); var total = 0L; var energy = 0.0; var check = 0.0
    while (true) { val n = tr.render(out, 1000); if (n == 0) break; for (i in 0 until n * sa.channels) { energy += out[i] * out[i]; check += out[i] * ((total * sa.channels + i) % 97) }; total += n }
    sb.append("\"transition\": {\"frames\": $total, \"bFrames\": ${tr.bFrames}, \"energy\": $energy, \"check\": $check, \"rate\": ${sa.sampleRate}}\n}\n")
    File(dir, "dsp_goldens.json").writeText(sb.toString())
}
