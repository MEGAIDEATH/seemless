// MD5 of the files the Kotlin TagWriter produces for the iOS fixtures. Output: tag_goldens.json.
import com.seemless.core.metadata.*
import java.io.File
import java.security.MessageDigest

fun main(args: Array<String>) {
    val dir = File(args[0])
    fun md5(f: File) = MessageDigest.getInstance("MD5").digest(f.readBytes()).joinToString("") { "%02x".format(it) }
    val pic = EmbeddedPicture("image/png", ByteArray(300) { (it * 7).toByte() })
    val cases = listOf(
        Triple("groove.flac", linkedMapOf<TagField, String?>(TagField.TITLE to "Nouveau titre é", TagField.ARTIST to null, TagField.GENRE to "Ambient", TagField.YEAR to "2026"), null),
        Triple("groove.flac", linkedMapOf<TagField, String?>(TagField.ALBUM_ARTIST to "Various"), pic),
        Triple("tagged.mp3", linkedMapOf<TagField, String?>(TagField.TITLE to "New Title ñ", TagField.ALBUM_ARTIST to "Various", TagField.YEAR to "2026"), null),
        Triple("tagged.mp3", linkedMapOf<TagField, String?>(TagField.ARTIST to "  "), pic),
    )
    val out = cases.mapIndexed { i, (name, edits, p) ->
        val o = File.createTempFile("tagwriter", ".bin")
        TagWriter.write(File(dir, name), o, edits, p)
        "\"$i\": \"${md5(o)}\""
    }
    File(dir, "tag_goldens.json").writeText("{" + out.joinToString(", ") + "}\n")
}
