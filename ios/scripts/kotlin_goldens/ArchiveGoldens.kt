// A loop export written by the Kotlin core (DEFLATE ZIP) and the file fingerprint of a fixture,
// for the iOS import tests. Output: android_export.zip, archive_goldens.json.
import com.seemless.core.portable.*
import com.seemless.core.identity.*
import com.seemless.loopengine.FileChannelInput
import java.io.File
import java.time.Instant

fun main(args: Array<String>) {
    val dir = File(args[0])
    val a = LoopArchive.Archive(1, Instant.parse("2026-12-24T10:00:00Z"), "1.2.1", "Android", LoopArchive.Scope("all", null), listOf(
        LoopArchive.Entry(LoopArchive.Identity("0123456789abcdef0123456789abcdef", 1006463, "flac", "FLAC", 22050, 2, 16, 705600, 32000),
            LoopArchive.Metadata("Groove Fixture", "Seemless Tests", "Fixtures", null, 3, null, 2026, "groove.flac"), false,
            LoopArchive.Loop(LoopSelectionType.MANUAL, 22050, 143326, 496128, 60, 0.97, 0.846, 4, floatArrayOf(-12.25f, -11.5f), floatArrayOf(-12.0f)),
            LoopArchive.Normalization(-16.45, 0.01, 1)),
        LoopArchive.Entry(LoopArchive.Identity(null, 5, "mp3", "MP3", 44100, 2, null, null, 200000),
            LoopArchive.Metadata("Ünloopable Song", "Ärtist", null, null, null, null, null, null), true, null, null),
    ))
    File(dir, "android_export.zip").outputStream().use { LoopArchive.writeZip(a, it) }
    val h = FileIdentity.quickHash(FileChannelInput.open(File(dir, "groove.flac")))
    val h2 = FileIdentity.quickHash(FileChannelInput.open(File(dir, "tagged.mp3")))
    File(dir, "archive_goldens.json").writeText("{\"grooveFlac\": \"$h\", \"taggedMp3\": \"$h2\"}\n")
}
