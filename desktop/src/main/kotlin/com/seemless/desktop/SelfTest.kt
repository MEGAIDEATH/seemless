package com.seemless.desktop

import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.portable.ImportAction
import com.seemless.core.playback.EndBehavior
import com.seemless.core.portable.LoopArchive
import com.seemless.core.recap.ListenRecord
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.scrobble.ScrobbleService
import com.seemless.desktop.audio.Decoders
import com.seemless.loopengine.FileChannelInput
import com.seemless.desktop.audio.DesktopEngine
import com.seemless.desktop.audio.JavaSoundSink
import com.seemless.desktop.audio.NullSink
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.service.RepeatMode
import com.seemless.loopengine.LoudnessMeter
import com.seemless.loopengine.LoudnessNormalization
import com.seemless.loopengine.LoopAnalysisOutcome
import com.seemless.loopengine.LoopRenderer
import com.seemless.loopengine.readRegion
import com.sun.net.httpserver.HttpServer
import java.io.File
import java.net.InetSocketAddress
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.math.abs
import kotlin.math.log10

/**
 * Tests the installed desktop application itself (the packaged runtime, the bundled FFmpeg, SQLite
 * and Java Sound), on the machine it runs on. Phase 1 exercises every feature and saves state;
 * phase 2 is a second process that checks the state survived the restart.
 *
 *   Seemless --self-test <fixture folder> <report folder> --phase 1|2
 *
 * Writes <report>/selftest-phase<N>.txt and exits with 0 only if every check passed.
 */
class SelfTest(private val fixtures: File, private val report: File, private val phase: Int) {
    private val lines = ArrayList<String>()
    private var failures = 0

    private fun check(name: String, block: () -> String) {
        val t0 = System.currentTimeMillis()
        val r = runCatching(block)
        val ms = System.currentTimeMillis() - t0
        if (r.isSuccess) lines += "PASS  $name (${ms} ms): ${r.getOrNull()}"
        else { failures++; lines += "FAIL  $name (${ms} ms): ${r.exceptionOrNull()?.let { it.javaClass.simpleName + ": " + it.message }}" }
        println(lines.last())
    }

    private fun ensure(c: Boolean, msg: () -> String) { if (!c) throw AssertionError(msg()) }

    fun run(): Int {
        report.mkdirs()
        val data = File(report, "data")
        lines += "Seemless 1.2.1 self-test phase $phase on ${System.getProperty("os.name")} ${System.getProperty("os.arch")}, Java ${System.getProperty("java.version")}"
        if (phase == 1) phaseOne(data) else phaseTwo(data)
        lines += if (failures == 0) "ALL CHECKS PASSED" else "$failures CHECK(S) FAILED"
        File(report, "selftest-phase$phase.txt").writeText(lines.joinToString("\n") + "\n")
        return if (failures == 0) 0 else 1
    }

    private fun phaseOne(data: File) {
        data.deleteRecursively()
        val sink = NullSink(realtime = false)
        val s = AppServices(data, sink)
        s.db.addFolder(fixtures.absolutePath)
        var tracks = emptyList<DTrack>()

        check("library scan") {
            val r = s.library.scan(); tracks = s.db.tracks()
            ensure(tracks.size >= 8) { "only ${tracks.size} tracks" }
            "${r.found} files, ${r.added} added, ${r.unplayable} unplayable in ${r.millis} ms"
        }
        check("Home: Recently Added lists new albums and playlists, newest first") {
            ensure(s.db.version >= 4) { "database version ${s.db.version}" }
            val before = s.db.recentAlbumsAndPlaylists(24)
            ensure(before.any { it.kind == "album" } || s.db.tracks().none { !it.album.isNullOrBlank() }) { "no albums: $before" }
            val id = s.db.createPlaylist("Self-test new playlist")
            try {
                val after = s.db.recentAlbumsAndPlaylists(24)
                ensure(after.first().kind == "playlist" && after.first().key == id.toString()) { "newest is ${after.first()}" }
                "${before.count { it.kind == "album" }} albums; a new playlist comes first"
            } finally { s.db.deletePlaylist(id) }
        }
        val formats = StringBuilder()
        for (t in tracks.filter { it.playable }) check("decode ${t.file.name}") {
            val path = Decoders.pathFor(t.file)
            Decoders.open(t.file).use { src ->
                val buf = FloatArray(8192 * src.channels); var n = 0L
                while (true) { val k = src.read(buf, 8192); if (k <= 0) break; n += k }
                ensure(n > 0) { "nothing decoded" }
                // a deliberately truncated or corrupt file decodes what is there (corrupt.mp3 is random bytes,
                // which now and then contain something that looks like an MP3 header); every other file
                // decodes to its stated length
                if (src.totalFrames > 0 && !t.file.name.startsWith("truncated") && !t.file.name.startsWith("corrupt")) ensure(abs(n - src.totalFrames) <= src.sampleRate / 10) { "decoded $n frames, header says ${src.totalFrames}" }
                // sample-accurate seek: frames at an arbitrary position equal a straight read
                val at = (n / 3).coerceAtLeast(1)
                val straight = Decoders.open(t.file).use { it.readRegion(0, (at + 64).toInt()) }.copyOfRange((at * src.channels).toInt(), ((at + 64) * src.channels).toInt())
                val seeked = src.readRegion(at, 64)
                var d = 0f; for (i in straight.indices) d = maxOf(d, abs(straight[i] - seeked.getOrElse(i) { 9f }))
                ensure(d < 1e-4f) { "seek to $at differs by $d" }
                formats.append("${t.file.name} | ${t.codec} | $path | ${src.sampleRate} Hz | ${src.channels} ch | ${src.decodedFormat} | frames $n\n")
                "$path, ${src.sampleRate} Hz, ${src.channels} ch, ${n} frames, ${src.decodedFormat}"
            }
        }
        File(report, "formats.txt").writeText(formats.toString())
        for (t in tracks.filter { !it.playable }) lines += "INFO  not playable: ${t.file.name} (${t.codec})"

        check("ALAC bit-exact through the production decoder") {
            val a = File(fixtures, "song_alac.m4a"); val w = File(fixtures, "song.wav")
            ensure(Decoders.pathFor(a) == Decoders.Path.ALAC) { "ALAC not detected" }
            val x = Decoders.open(a).use { readAll(it) }; val y = Decoders.open(w).use { readAll(it) }
            ensure(x.size == y.size) { "${x.size} vs ${y.size} samples" }
            var d = 0f; for (i in x.indices) d = maxOf(d, abs(x[i] - y[i]))
            ensure(d == 0f) { "max difference $d" }
            val tags = s.db.tracks().first { it.file.name == a.name }
            ensure(tags.title == "Fixture ALAC Song" && tags.hasArt) { "metadata ${tags.title} art=${tags.hasArt}" }
            ensure(s.library.lyrics(tags)?.synced == true) { "no embedded synced lyrics" }
            "identical to the source WAV (${x.size / 2} frames); tags, artwork and synced lyrics read"
        }
        check("AAC in M4A is not taken for ALAC") {
            File(fixtures, "song.m4a").takeIf { it.isFile }?.let { ensure(Decoders.pathFor(it) == Decoders.Path.FFMPEG) { "wrong path" } }; "FFmpeg path"
        }

        var pop: DTrack? = null
        check("loop analysis (FLAC via FFmpeg)") {
            pop = s.db.tracks().first { it.file.name == "song.flac" }
            val r = s.loops.analyzeNow(pop!!)
            ensure(r.outcome == LoopAnalysisOutcome.FOUND) { "outcome ${r.outcome}: ${r.message}" }
            val c = r.candidates.first()
            ensure(r.loudness != null) { "no loudness from the analysis pass" }
            ensure(r.candidates.all { it.durationMs >= com.seemless.loopengine.MIN_LOOP_SECONDS * 1000 - 1 }) { "a recommendation under ${com.seemless.loopengine.MIN_LOOP_SECONDS} s" }
            "A ${c.startMs} ms → B ${c.endMs} ms (${(c.coverage * 100).toInt()} % of the song), ${c.crossfadeMs} ms crossfade, score ${"%.2f".format(c.score)}, ${r.analysisMillis} ms"
        }
        check("rendered loop: intro untouched, then repeats of the loop without a gap") {
            val t = pop!!; val res = s.loops.resolve(t)!!
            val f = Decoders.factory(t.file)
            val r = LoopRenderer(f)
            val region = res.toRegion(r.sampleRate)
            r.setLoop(region, true)
            val frames = (region.endFrame + region.lengthFrames + r.sampleRate * 2L).toInt()
            val out = FloatArray(frames * r.channels); val buf = FloatArray(4096 * r.channels); var got = 0
            while (got < frames) { val n = r.render(buf, minOf(4096, frames - got)); if (n <= 0) break; System.arraycopy(buf, 0, out, got * r.channels, n * r.channels); got += n }
            ensure(r.transitionsCompleted >= 2) { "loop passes ${r.transitionsCompleted}" }
            val firstSeam = (region.endFrame - region.crossfadeFrames).toInt().coerceAtLeast(0)
            val src = f.open().use { it.readRegion(0, firstSeam) }
            var d = 0f; for (i in src.indices) d = maxOf(d, abs(src[i] - out[i])); ensure(d == 0f) { "first pass differs by $d" }
            val win = r.sampleRate / 4; var w = firstSeam
            while (w + win <= got) { var e = 0.0; for (i in w * r.channels until (w + win) * r.channels) e += out[i] * out[i]; val db = 10 * log10(e / (win * r.channels) + 1e-12); ensure(db > -50) { "silence at ${w / r.sampleRate.toDouble()} s" }; w += win }
            r.close(); "${r.transitionsCompleted} seamless jumps, no gap"
        }
        check("ALAC song gets the same loop as its FLAC") {
            val t = s.db.tracks().first { it.file.name == "song_alac.m4a" }
            val r = s.loops.analyzeNow(t); ensure(r.outcome == LoopAnalysisOutcome.FOUND) { "${r.outcome}" }
            val flac = s.loops.candidates(pop!!.id).first()
            ensure(r.candidates.first().startFrame == flac.startFrame && r.candidates.first().endFrame == flac.endFrame) { "different loop" }
            "same loop points"
        }
        check("volume normalization") {
            val loud = Decoders.open(File(fixtures, "song.flac")).use { LoudnessMeter.measure(it) }
            val quiet = Decoders.open(File(fixtures, "song_quiet.flac")).use { LoudnessMeter.measure(it) }
            val a = loud.integratedLufs + LoudnessNormalization.gainDb(loud); val b = quiet.integratedLufs + LoudnessNormalization.gainDb(quiet)
            ensure(abs(a - b) < 0.5) { "after gain %.2f vs %.2f LUFS".format(a, b) }
            "%.1f and %.1f LUFS both play at %.1f LUFS".format(loud.integratedLufs, quiet.integratedLufs, a)
        }
        check("gapless: two tracks join sample-exactly") {
            val frames = 44100 * 3
            fun value(i: Int) = ((i.toLong() * 37) % 20000 - 10000).toInt()
            fun wav(name: String, from: Int): File {
                val f = File(report, name)
                val data = java.nio.ByteBuffer.allocate(frames * 4).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                for (i in from until from + frames) { val v = value(i).toShort(); data.putShort(v); data.putShort(v) }
                val h = java.nio.ByteBuffer.allocate(44).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                h.put("RIFF".toByteArray()).putInt(36 + frames * 4).put("WAVE".toByteArray()).put("fmt ".toByteArray()).putInt(16)
                    .putShort(1).putShort(2).putInt(44100).putInt(44100 * 4).putShort(4).putShort(16).put("data".toByteArray()).putInt(frames * 4)
                f.writeBytes(h.array() + data.array())
                return f
            }
            val a = wav("gapless_a.wav", 0); val b = wav("gapless_b.wav", frames)
            val heard = FloatArray(frames * 2 + 44100); var count = 0
            val gs = NullSink(realtime = false).apply { capture = { d, n, ch -> synchronized(heard) { for (f in 0 until n) if (count < heard.size) heard[count++] = d[f * ch] } } }
            val e = DesktopEngine(gs)
            var advanced: Pair<Long, Long>? = null; var ended = false
            e.listener = object : DesktopEngine.Listener {
                override fun onNearEnd(token: Long) { if (token == 1L) e.setNext(1, 2, Decoders.factory(b), 1f) }
                override fun onGaplessAdvance(from: Long, to: Long) { advanced = from to to }
                override fun onEnded(token: Long) { ended = true }
            }
            e.visualize = true
            e.load(1, Decoders.factory(a), 0, true, 1f)
            val deadline = System.currentTimeMillis() + 15_000
            while (!ended && System.currentTimeMillis() < deadline) Thread.sleep(20)
            val bands = e.spectrumLevels()
            e.release()
            ensure(bands != null && bands.any { it > 0.1f }) { "visualizer levels: ${bands?.toList()}" }
            ensure(advanced == (1L to 2L)) { "no gapless advance ($advanced)" }
            ensure(count >= frames * 2) { "only $count of ${frames * 2} frames" }
            for (i in 0 until frames * 2) ensure(kotlin.math.abs(heard[i] - value(i) / 32768f) < 1e-3f) { "frame $i: ${heard[i]} instead of ${value(i) / 32768f} (gap or lost samples at the join)" }
            "${frames * 2} frames, no gap at frame $frames; visualizer bands active"
        }
        // Linux: MPRIS on a private session bus started for the test (skipped where dbus-daemon is missing)
        if (System.getProperty("os.name").lowercase().contains("linux") && File("/usr/bin/dbus-daemon").canExecute()) check("MPRIS: song shown and controls work over D-Bus") {
            // a socket path, as systemd desktops use (the daemon's default may be an abstract socket)
            val sock = File(System.getProperty("java.io.tmpdir"), "seemless-test-bus-${ProcessHandle.current().pid()}").apply { delete() }
            val daemon = ProcessBuilder("dbus-daemon", "--session", "--nofork", "--address=unix:path=${sock.absolutePath}", "--print-address=1").redirectError(ProcessBuilder.Redirect.DISCARD).start()
            try {
                val addr = daemon.inputStream.bufferedReader().readLine()?.trim()?.takeIf { it.startsWith("unix:") } ?: error("dbus-daemon gave no address")
                val calls = java.util.concurrent.CopyOnWriteArrayList<String>()
                var playing = false
                val target = object : com.seemless.desktop.service.MprisTarget {
                    override fun now() = com.seemless.desktop.service.MprisTarget.Now(5, "Fixture Song", listOf("Seemless"), "Fixtures", 60_000, null, playing, true)
                    override fun positionMs() = 1_000L
                    override fun playPause() { playing = !playing; calls += "PlayPause" }
                    override fun play() { calls += "Play" }
                    override fun pause() { calls += "Pause" }
                    override fun next() { calls += "Next" }
                    override fun previous() { calls += "Previous" }
                    override fun seekTo(ms: Long) { calls += "Seek $ms" }
                    override fun raise() { calls += "Raise" }
                    override fun quit() { calls += "Quit" }
                }
                val m = com.seemless.desktop.service.Mpris.start(target, address = addr)
                    ?: error("MPRIS did not start: " + com.seemless.desktop.service.Mpris.lastError?.let { e -> generateSequence(e) { it.cause }.joinToString(" <- ") { "${it.javaClass.simpleName}: ${it.message}" } })
                fun send(vararg a: String): String {
                    val p = ProcessBuilder(listOf("dbus-send", "--bus=$addr", "--print-reply", "--dest=org.mpris.MediaPlayer2.seemless", "/org/mpris/MediaPlayer2") + a).redirectErrorStream(true).start()
                    return p.inputStream.bufferedReader().readText().also { p.waitFor() }
                }
                val title = send("org.freedesktop.DBus.Properties.Get", "string:org.mpris.MediaPlayer2.Player", "string:Metadata")
                ensure("Fixture Song" in title) { "metadata: $title" }
                send("org.mpris.MediaPlayer2.Player.PlayPause"); send("org.mpris.MediaPlayer2.Player.Next"); send("org.mpris.MediaPlayer2.Player.Seek", "int64:2000000")
                val status = send("org.freedesktop.DBus.Properties.Get", "string:org.mpris.MediaPlayer2.Player", "string:PlaybackStatus")
                m.close()
                ensure(calls.toList() == listOf("PlayPause", "Next", "Seek 3000")) { "calls $calls" }
                ensure("Playing" in status) { "status $status" }
                "metadata, play/pause, next and seek over D-Bus"
            } finally { daemon.destroy() }
        }

        check("metadata editor: details written into a FLAC copy, other tags kept, undo restores the original") {
            val dir = java.nio.file.Files.createTempDirectory("seemless-edit").toFile()
            val f = File(dir, "edit-me.flac"); File(fixtures, "song.flac").copyTo(f)
            val original = f.readBytes()
            val id = s.db.upsertTrack(s.library.read(f))
            val t = s.db.track(id)!!
            ensure(s.metadata.canWriteFile(t)) { "FLAC not writable" }
            val before = FileChannelInput.open(f).use { com.seemless.core.metadata.TagReader.read(it) }
            s.metadata.saveToFile(t, mapOf(com.seemless.core.metadata.TagField.TITLE to "Edited Title", com.seemless.core.metadata.TagField.COMPOSER to "Someone"))
            val after = FileChannelInput.open(f).use { com.seemless.core.metadata.TagReader.read(it) }
            ensure(after.title == "Edited Title" && after.composer == "Someone") { "tags after: ${after.title} / ${after.composer}" }
            ensure(after.artist == before.artist && after.album == before.album) { "other tags changed" }
            ensure(s.db.track(id)!!.title == "Edited Title") { "library not updated" }
            // the audio still decodes to the same samples
            val pa = Decoders.open(File(fixtures, "song.flac")).use { val b = FloatArray(44100 * 2); it.read(b, 44100); b }
            val pb = Decoders.open(f).use { val b = FloatArray(44100 * 2); it.read(b, 44100); b }
            ensure(pa.contentEquals(pb)) { "audio changed" }
            s.metadata.undo(s.db.track(id)!!)
            ensure(f.readBytes().contentEquals(original)) { "undo did not restore the original file" }
            ensure(s.db.track(id)!!.title == t.title) { "undo did not restore the title" }
            s.db.update("DELETE FROM tracks WHERE id = ?", id); dir.deleteRecursively()
            "written, verified, undone"
        }

        check("AutoMix: tempo and beats measured, the next song mixed in on the beat and taking over") {
            val fa = Decoders.factory(File(fixtures, "song.flac")); val fb = Decoders.factory(File(fixtures, "song_quiet.flac"))
            val ma = com.seemless.loopengine.MixAnalyzer.analyze(fa); val mb = com.seemless.loopengine.MixAnalyzer.analyze(fb)
            ensure(kotlin.math.abs(ma.bpm - 120) < 1) { "tempo %.2f instead of 120".format(ma.bpm) }
            val plan = com.seemless.loopengine.MixPlanner.plan(ma, mb, sameAlbumInOrder = false)
            ensure(plan.style == com.seemless.loopengine.MixStyle.BEAT_MATCHED) { "plan ${plan.style}: ${plan.explanation}" }
            val sr = 44100
            val heard = FloatArray(((plan.overlapSec + 4) * sr).toInt()); var count = 0
            val gs = NullSink(realtime = false).apply { capture = { d, n, ch -> synchronized(heard) { for (f in 0 until n) if (count < heard.size) heard[count++] = d[f * ch] } } }
            val e = DesktopEngine(gs)
            var advanced: Pair<Long, Long>? = null
            var sawMixing = false
            e.listener = object : DesktopEngine.Listener { override fun onGaplessAdvance(from: Long, to: Long) { advanced = from to to } }
            e.load(1, fa, ((plan.outStartSec - 1) * 1000).toLong(), true, 1f)
            e.setNextMix(1, 2, fb, 1f, plan, mb.beatSec)
            val deadline = System.currentTimeMillis() + 20_000
            while (synchronized(heard) { count } < heard.size && System.currentTimeMillis() < deadline) { if (e.mixing) sawMixing = true; Thread.sleep(5) }
            val pos = e.positionMs()
            e.release()
            ensure(sawMixing) { "the engine never mixed" }
            ensure(advanced == (1L to 2L)) { "the next song did not take over ($advanced)" }
            ensure(count >= heard.size) { "only $count of ${heard.size} frames" }
            val win = sr / 20
            for (w in 0 until heard.size / win) {
                var en = 0.0
                for (i in w * win until (w + 1) * win) en += heard[i].toDouble() * heard[i]
                ensure(en / win > 1e-6) { "silence at ${w * 50} ms" }
            }
            "%.1f BPM; ${plan.explanation}; next song at %.1f s after the mix".format(ma.bpm, pos / 1000.0)
        }
        check("equalizer: preset applied to playback and saved") {
            val rock = com.seemless.loopengine.EqProfile.PRESETS.first { it.name == "Rock" }
            s.equalizer.setEnabled(true); s.equalizer.setProfile(rock)
            s.player.play(listOf(s.db.tracks().first { it.file.name == "song.flac" }), 0)
            Thread.sleep(700)
            ensure(s.engine.eqActive) { "equalizer not active in the engine" }
            ensure(s.engine.positionMs() > 100) { "playback stalled with the equalizer on (${s.engine.positionMs()} ms)" }
            s.player.stop()
            "Rock preset active, playback running"
        }
        check("normalization target and per-track correction") {
            val t = s.db.tracks().first { it.file.name == "song_quiet.flac" }
            s.loops.analyzeNow(t)
            val before = s.loops.decision(t.id)
            s.loops.setManual(t.id, -2.0)
            val after = s.loops.decision(t.id)
            ensure(abs(after.manualDb + 2.0) < 1e-9 && (after.appliedDb <= before.appliedDb - 1.99 || after.peakLimited || before.peakLimited)) { "$before -> $after" }
            // a quiet file sits near the +12 dB boost limit, so test the target with a quieter target
            s.loops.setTarget(-23.0); val quieter = s.loops.decision(t.id); s.loops.setTarget(-18.0)
            ensure(abs(quieter.automaticDb - before.automaticDb + 5.0) < 1e-6) { "target change ${quieter.automaticDb} vs ${before.automaticDb}" }
            "automatic %+.1f dB, with correction %+.1f dB".format(before.appliedDb, after.appliedDb)
        }

        check("playback engine: seamless loop on the real player") {
            val t = pop!!
            s.player.setSeamless(true)
            s.player.play(listOf(t), 0)
            val until = System.currentTimeMillis() + 20_000
            while (s.player.state.value.resolved == null && System.currentTimeMillis() < until) Thread.sleep(50)
            val res = s.player.state.value.resolved ?: error("no loop applied: analysis ${s.loops.analysis(t.id)?.let { "${it.status} ${it.message}" }}, candidates ${s.loops.candidates(t.id).map { "${it.startMs}-${it.endMs} ${"%.2f".format(it.coverage)}" }}, current ${s.player.state.value.current?.title}")
            s.player.seek(res.endMs - 2000)
            val deadline = System.currentTimeMillis() + 30_000
            while (s.player.state.value.loopsHeard < 1 && System.currentTimeMillis() < deadline) Thread.sleep(50)
            ensure(s.player.state.value.loopsHeard >= 1) { "no loop pass heard" }
            Thread.sleep(500)
            ensure(s.player.positionMs() in res.startMs..res.endMs) { "position ${s.player.positionMs()} outside the loop" }
            s.player.pause(); Thread.sleep(300)
            "loop passes ${s.player.state.value.loopsHeard}, frames written ${sink.written}, position ${s.player.positionMs()} ms"
        }
        check("Next while looping lets the song finish, then moves on") {
            val t = pop!!
            val after = s.db.tracks().first { it.file.name == "short.flac" }
            s.player.setSeamless(true)
            s.player.play(listOf(s.db.track(t.id)!!, after), 0)
            var deadline = System.currentTimeMillis() + 5_000
            while ((s.player.state.value.current?.id != t.id || s.player.state.value.resolved == null) && System.currentTimeMillis() < deadline) Thread.sleep(50)
            fun st() = s.player.state.value.let { "on ${it.current?.title}, behavior ${it.behavior}, finishing ${it.finishing}, loops ${it.loopsHeard}, at ${s.player.positionMs()} ms, loop ${it.resolved?.startMs}-${it.resolved?.endMs}" }
            val res = s.player.state.value.resolved ?: error("no loop: ${st()}")
            ensure(s.player.state.value.behavior == EndBehavior.SEAMLESS_LOOP) { st() }
            val before = s.player.state.value.loopsHeard
            s.player.seek(res.endMs - 1500)
            deadline = System.currentTimeMillis() + 15_000
            while (s.player.state.value.loopsHeard <= before && System.currentTimeMillis() < deadline) Thread.sleep(50)
            ensure(s.player.state.value.loopsHeard > before) { "did not loop: ${st()}" }
            // the test sink renders faster than real time, so "finished" is measured in frames: after Next the
            // rest of the song (at least everything after the loop's end) must still be rendered before the next one
            val writtenAtNext = sink.written
            val rate = (s.db.track(t.id)?.sampleRate ?: 44100).toLong()
            val tail = (s.player.durationMs() - res.endMs) * rate / 1000
            s.player.userNext()
            ensure(s.player.state.value.current?.id == t.id && s.player.state.value.finishing) { "Next cut the song off: ${st()}" }
            ensure(s.player.state.value.behavior == EndBehavior.PLAY_THROUGH) { st() }
            deadline = System.currentTimeMillis() + 15_000
            while (s.player.state.value.current?.id != after.id && System.currentTimeMillis() < deadline) Thread.sleep(20)
            val rendered = sink.written - writtenAtNext
            ensure(s.player.state.value.current?.id == after.id && !s.player.state.value.finishing) { "did not move on: ${st()}" }
            ensure(rendered >= tail * 95 / 100) { "only $rendered frames after Next; the song's last ${tail} frames (after the loop) were cut" }
            s.player.stop()
            "finished the song ($rendered frames after Next, tail $tail), then moved on"
        }
        check("unloopable song plays through and the queue moves on (repeat-one)") {
            val short = s.db.tracks().first { it.file.name == "short.flac" }
            val next = s.db.tracks().first { it.file.name == "song.flac" }
            s.player.setUnloopable(short, true)
            s.player.setRepeat(RepeatMode.ONE)
            s.player.play(listOf(s.db.track(short.id)!!, next), 0)
            val deadline = System.currentTimeMillis() + 20_000
            while (s.player.state.value.current?.id != next.id && System.currentTimeMillis() < deadline) Thread.sleep(50)
            s.player.stop(); s.player.setRepeat(RepeatMode.OFF)
            ensure(s.player.state.value.current?.id == next.id) { "still on ${s.player.state.value.current?.title}" }
            "moved on to ${next.title}"
        }
        check("loopable-only shuffle") {
            val sel = s.player.loopableSelection(s.db.tracks())
            ensure(sel.eligible.isNotEmpty() && s.db.tracks().first { it.file.name == "short.flac" }.id !in sel.eligible) { sel.summary }
            sel.summary
        }
        check("a short manual loop is accepted (no minimum share of the song)") {
            val t = s.db.tracks().first { it.file.name == "song.flac" }
            s.loops.saveManual(t, 8L * 44100, 24L * 44100, 44100)
            val r = s.loops.resolve(t)!!
            ensure(r.type == LoopSelectionType.MANUAL && r.startFrame == 8L * 44100 && r.endFrame == 24L * 44100) { "$r" }
            "16 s loop of a 60 s song saved and used"
        }
        check("manual loop is saved") {
            val t = pop!!
            s.loops.saveManual(t, 4L * 44100, 54L * 44100, 44100)
            val r = s.loops.resolve(t)!!; ensure(r.type == LoopSelectionType.MANUAL && r.startFrame == 4L * 44100) { "$r" }
            "manual saved, ${r.crossfadeMs} ms crossfade"
        }

        val zip = File(report, "loops-export.zip")
        check("export loops") { "${s.portability.export(s.db.tracks(), LoopArchive.Scope("all", null), zip)} songs exported (${zip.length()} bytes)" }
        check("import into another library (paths differ, identity by content)") {
            val other = File(report, "library-copy").apply { deleteRecursively(); mkdirs() }
            for (n in listOf("song.flac", "short.flac")) File(fixtures, n).copyTo(File(other, n))
            AppServices(File(report, "data-import"), NullSink()).use { s2 ->
                s2.db.addFolder(other.absolutePath); s2.library.scan()
                val plan = s2.portability.plan(s2.portability.read(zip), false)
                val applied = s2.portability.apply(plan)
                val t = s2.db.tracks().first { it.file.name == "song.flac" }
                ensure(s2.loops.resolve(t)?.let { it.type == LoopSelectionType.MANUAL && it.startFrame == 4L * 44100 } == true) { "manual loop not imported" }
                ensure(s2.db.tracks().first { it.file.name == "short.flac" }.unloopable) { "unloopable flag not imported" }
                ensure(plan.count(ImportAction.UNMATCHED) >= 1) { "files missing here must be reported" }
                "applied ${applied.applied}, flags ${applied.flags}, unmatched ${plan.count(ImportAction.UNMATCHED)}"
            }
        }
        File(fixtures, "android-export.zip").takeIf { it.isFile }?.let { f ->
            check("import an export made by the Android app") { val a = s.portability.read(f); "${a.entries.size} entries from ${a.platform} ${a.appVersion}" }
        }

        check("recaps, yearly archive, comparison and achievements") {
            val base = LocalDate.of(2024, 12, 1); var n = 0
            for (d in 0 until 400) {
                val day = base.plusDays(d.toLong())
                for ((a, t) in listOf("Artist ${d % 12}" to "Song ${d % 30}", "Regular" to "Favourite")) {
                    s.history.persist(ListenRecord("selftest-${n++}", "$a/$t", t, a, "Album $a", null, "Genre", day.atTime(20, 0).toInstant(ZoneOffset.ofHours(3)).toEpochMilli(),
                        3 * 3600, 200_000, 200_000, true, false, null), 0)
                }
            }
            val m = s.history.period(RecapPeriod.MONTH, LocalDate.of(2025, 3, 5))
            ensure(m.listenedMs == 31 * 400_000L) { "month ${m.listenedMs}" }
            s.history.finalizeCompletedYears()
            ensure(s.history.years().containsAll(listOf(2024, 2025))) { "years ${s.history.years()}" }
            val c = s.history.compare(2024, 2025); ensure(c.listenedMore) { "comparison" }
            val unlocked = s.history.checkAchievements() + s.history.achievements().filter { it.unlocked }
            ensure(unlocked.any { it.def.id == "streak-30" }) { "no streak" }
            ensure(s.history.checkAchievements().isEmpty()) { "duplicate unlocks" }
            "month ${m.minutes} min, years ${s.history.years()}, ${s.history.achievements().count { it.unlocked }} achievements"
        }

        check("Last.fm and ListenBrainz against local services, offline queue") {
            val reqs = CopyOnWriteArrayList<Pair<String, String>>()
            var down = true
            val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
            server.createContext("/") { ex ->
                val body = ex.requestBody.readBytes().toString(Charsets.UTF_8); reqs += ex.requestURI.path to body
                val resp = when {
                    ex.requestURI.path.startsWith("/1/validate-token") -> """{"valid":true,"user_name":"lb"}"""
                    down -> null
                    ex.requestURI.path.startsWith("/1/submit-listens") -> """{"status":"ok"}"""
                    else -> """{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"""
                }
                if (resp == null) { ex.sendResponseHeaders(503, -1); ex.close() } else { val b = resp.toByteArray(); ex.sendResponseHeaders(200, b.size.toLong()); ex.responseBody.use { it.write(b) } }
            }
            server.start()
            try {
                AppServices(File(report, "data-scrobble"), NullSink(), "http://127.0.0.1:${server.address.port}/2.0/", "http://127.0.0.1:${server.address.port}").use { s3 ->
                    val sc = s3.scrobbles
                    sc.setLastFmApiKey("k", "s"); sc.credentials.put("lastfm_session", "sk"); sc.credentials.put("lastfm_user", "u"); sc.lastFmEnabled = true
                    sc.connectListenBrainz("tok").getOrThrow()
                    val rec = ListenRecord("sc-1", "k", "Track", "Artist", "Album", null, null, 1_700_000_000_000, 0, 200_000, 200_000, true, false, null)
                    sc.enqueue(rec, 1); sc.enqueue(rec, 1); Thread.sleep(500)
                    sc.flushNow()
                    ensure(sc.pending(ScrobbleService.LASTFM) == 1 && sc.pending(ScrobbleService.LISTENBRAINZ) == 1) { "offline listens must stay queued" }
                    down = false
                    s3.db.update("UPDATE scrobble_queue SET nextAttemptAt = 0")
                    sc.flushNow()
                    ensure(sc.pending(ScrobbleService.LASTFM) == 0 && sc.pending(ScrobbleService.LISTENBRAINZ) == 0) { "not sent" }
                    val sent = reqs.count { it.second.contains("track.scrobble") || it.first == "/1/submit-listens" }
                    sc.flushNow()
                    ensure(reqs.count { it.second.contains("track.scrobble") || it.first == "/1/submit-listens" } == sent) { "sent twice" }
                    "queued offline, sent once to each service; credentials via ${sc.credentials.mechanism}"
                }
            } finally { server.stop(0) }
        }

        check("audio output device") {
            val real = JavaSoundSink()
            runCatching { real.open(44100, 2) }.fold({
                val tone = FloatArray(44100 * 2) { i -> (0.1 * kotlin.math.sin(2 * Math.PI * 440 * (i / 2) / 44100.0)).toFloat() }
                real.start(); real.write(tone, 44100, 2); real.drain(); real.close()
                "played 1 s through ${real.description}"
            }, { "no audio device on this machine (${it.message}); playback was tested through the engine with a null sink" })
        }
        s.player.setUnloopable(s.db.tracks().first { it.file.name == "short.flac" }, true)
        s.db.setSetting("selftest-marker", "phase1")
        s.close()
    }

    private fun phaseTwo(data: File) {
        AppServices(data, NullSink()).use { s ->
            check("settings survive a restart") { ensure(s.db.setting("selftest-marker") == "phase1") { "marker missing" }; "ok" }
            check("manual loop survives a restart") {
                val t = s.db.tracks().first { it.file.name == "song.flac" }
                val r = s.loops.resolve(t)!!; ensure(r.type == LoopSelectionType.MANUAL && r.startFrame == 4L * 44100 && r.endFrame == 54L * 44100) { "$r" }; "manual, A ${r.startMs} ms, B ${r.endMs} ms"
            }
            check("unloopable flag survives a restart") { ensure(s.db.tracks().first { it.file.name == "short.flac" }.unloopable) { "lost" }; "ok" }
            check("listening history, yearly archive and achievements survive a restart") {
                val n = s.history.count(); ensure(n >= 800) { "$n listens" }
                ensure(s.db.one("SELECT COUNT(*) FROM yearly_recaps") { it.getInt(1) }!! >= 2) { "archives lost" }
                ensure(s.history.achievements().count { it.unlocked } > 5) { "achievements lost" }
                "$n listens, archives and achievements kept"
            }
            check("equalizer settings survive a restart") {
                ensure(s.equalizer.enabled && s.equalizer.profile.name == "Rock") { "${s.equalizer.enabled} ${s.equalizer.profile.name}" }
                s.equalizer.setEnabled(false); "Rock kept"
            }
            check("per-track gain correction survives a restart") {
                val t = s.db.tracks().first { it.file.name == "song_quiet.flac" }
                ensure(s.loops.manualDb(t.id) == -2.0) { "correction ${s.loops.manualDb(t.id)}" }; "-2.0 dB kept"
            }
            check("loudness measurements are cached") { val t = s.db.tracks().first { it.file.name == "song.flac" }; ensure(s.loops.isMeasured(t.id)) { "not cached" }; "no re-measurement needed" }
        }
    }

    private fun readAll(src: com.seemless.loopengine.PcmSource): FloatArray {
        var out = FloatArray(1 shl 20); var n = 0; val buf = FloatArray(8192 * src.channels)
        while (true) {
            val k = src.read(buf, 8192); if (k <= 0) break
            if (n + k * src.channels > out.size) out = out.copyOf(maxOf(out.size * 2, n + k * src.channels))
            System.arraycopy(buf, 0, out, n, k * src.channels); n += k * src.channels
        }
        return out.copyOf(n)
    }
}
