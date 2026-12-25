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
    sb.append("\"spectrum1k\": {\"levels\": [${sp.levels().joinToString(",")}], \"band\": ${sp.bandOf(1000.0)}}\n}\n")
    File(dir, "dsp_goldens.json").writeText(sb.toString())
}
