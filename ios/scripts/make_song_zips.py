"""Makes the song ZIPs for SongArchiveTests, the way Windows and older programs write them. Run in ios/."""
import struct, zipfile, zlib
F = "Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures/"
def read(n): return open(F + n, "rb").read()
def add(z, name, data):
    i = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0)); i.compress_type = zipfile.ZIP_DEFLATED; z.writestr(i, data)
PNG = b"\x89PNG\r\n\x1a\n" + b"".join(struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    for t, d in [(b"IHDR", struct.pack(">IIBBBBB", 8, 8, 8, 2, 0, 0, 0)), (b"IDAT", zlib.compress((b"\0" + b"\xc0\x40\x80" * 8) * 8)), (b"IEND", b"")])
with zipfile.ZipFile(F + "song_album.zip", "w") as z:
    add(z, "Album/CD 1/10 Tagged.mp3", read("tagged.mp3")); add(z, "Album/CD 1/2 Groove.flac", read("groove.flac"))
    add(z, "Album/CD 1/1 Über.wav", read("groove.wav")); add(z, "Album/CD 1/2 Groove.lrc", b"[00:01.00]Hello")
    add(z, "Album/Cover.png", PNG); add(z, "Album/back.png", PNG); add(z, "Album/old.wma", b"x"); add(z, "__MACOSX/Album/._2 Groove.flac", b"x"); add(z, "Album/.DS_Store", b"x")
def raw(path, name, flags, data):
    c = zlib.compressobj(9, zlib.DEFLATED, -15); p = c.compress(data) + c.flush(); crc = zlib.crc32(data)
    h = struct.pack("<HHHHHIIIHH", 20, flags, 8, 0, 0x21, crc, len(p), len(data), len(name), 0)
    a = b"PK\3\4" + h + name + p
    cd = b"PK\1\2" + struct.pack("<H", 20) + h + struct.pack("<HHHII", 0, 0, 0, 0, 0) + name
    open(path, "wb").write(a + cd + b"PK\5\6" + struct.pack("<HHHHIIH", 0, 0, 1, 1, len(cd), len(a), 0))
raw(F + "song_cp437.zip", "Musik\\Café.mp3".encode("cp437"), 0, read("tagged.mp3"))
raw(F + "song_locked.zip", b"secret.mp3", 1, read("tagged.mp3"))
