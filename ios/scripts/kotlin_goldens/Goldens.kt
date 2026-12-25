// Runs the Kotlin loop detector (loopengine, the reference implementation) on the iOS test fixtures
// and prints goldens.json. See ios/scripts/make_goldens.sh.
import com.seemless.loopengine.*
import java.io.File

fun main(args: Array<String>) {
    val dir = File(args[0])
    val names = listOf("groove", "ambient", "noise", "silence_gap")
    val sb = StringBuilder("{\n")
    for ((i, name) in names.withIndex()) {
        val f = File(dir, "$name.wav")
        val r = LoopAnalyzer().analyze(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) })
        sb.append("  \"$name\": {\"outcome\": \"${r.outcome}\", \"totalFrames\": ${r.totalFrames}, \"sampleRate\": ${r.sampleRate}, ")
        sb.append("\"tempoBpm\": ${r.tempoBpm ?: "null"}, \"tempoConfidence\": ${r.tempoConfidence}, \"waveformCount\": ${r.waveform.size}, ")
        sb.append("\"waveformSum\": ${r.waveform.sumOf { it.toInt() and 0xFF }}, \"candidates\": [")
        sb.append(r.candidates.joinToString(", ") { c ->
            "{\"start\": ${c.startFrame}, \"end\": ${c.endFrame}, \"score\": ${c.score}, \"crossfadeMs\": ${c.crossfadeMs}, " +
                "\"correlation\": ${c.seamCorrelation}, \"beats\": ${c.beats ?: "null"}, \"timbre\": ${c.breakdown.timbre}, " +
                "\"harmony\": ${c.breakdown.harmony}, \"energy\": ${c.breakdown.energy}, \"seam\": ${c.breakdown.seam}, " +
                "\"beat\": ${c.breakdown.beat}, \"length\": ${c.breakdown.length}, \"penalty\": ${c.breakdown.penalty}}"
        })
        sb.append("]}").append(if (i < names.size - 1) ",\n" else "\n")
    }
    sb.append("}\n")
    print(sb)
}
