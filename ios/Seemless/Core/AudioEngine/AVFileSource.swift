import AVFoundation
import SeemlessCore

/// `PcmSource` backed by `AVAudioFile` (Core Audio decoders): WAV, AIFF, CAF, FLAC, ALAC, AAC/M4A, MP3.
/// Seeking sets `framePosition`, which Core Audio resolves sample-accurately for PCM, FLAC and ALAC and
/// compensates encoder delay for AAC/MP3 when the file carries it (iTunSMPB / edit lists).
final class AVFileSource: PcmSource {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private let capacity: AVAudioFrameCount = 4096
    let sampleRate: Int
    let channels: Int
    let totalFrames: Int64
    private(set) var position: Int64 = 0
    let decodedFormat: String

    init(url: URL) throws {
        do {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw PcmError.unsupported("iOS cannot decode this file (\(url.pathExtension.uppercased())): \(error.localizedDescription)")
        }
        let format = file.processingFormat
        guard format.channelCount > 0, format.sampleRate > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw PcmError.unsupported("Unsupported audio format")
        }
        buffer = buf
        sampleRate = Int(format.sampleRate.rounded())
        channels = Int(format.channelCount)
        totalFrames = file.length
        decodedFormat = AudioFormatInfo.describe(file.fileFormat, ext: url.pathExtension)
    }

    func seek(to frame: Int64) throws {
        let f = min(max(frame, 0), totalFrames)
        file.framePosition = f
        position = f
    }

    func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
        if position >= totalFrames { return 0 }
        let want = AVAudioFrameCount(min(maxFrames, Int(capacity), Int(totalFrames - position)))
        buffer.frameLength = 0
        do { try file.read(into: buffer, frameCount: want) } catch { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0, let data = buffer.floatChannelData else { return 0 }
        for c in 0..<channels {
            let src = data[c]
            for i in 0..<n { dst[i * channels + c] = src[i] }
        }
        position += Int64(n)
        return n
    }

    func close() {}
}

enum AudioFormatInfo {
    /// The codec name shown to the user.
    static func describe(_ format: AVAudioFormat, ext: String) -> String {
        let id = (format.settings[AVFormatIDKey] as? NSNumber)?.uint32Value ?? 0
        let rate = Int(format.sampleRate)
        let name: String
        switch id {
        case kAudioFormatFLAC: name = "FLAC"
        case kAudioFormatAppleLossless: name = "ALAC"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: name = "AAC"
        case kAudioFormatMPEGLayer3: name = "MP3"
        case kAudioFormatLinearPCM: name = ext.lowercased() == "aif" || ext.lowercased() == "aiff" ? "AIFF" : "PCM (\(ext.uppercased()))"
        case kAudioFormatOpus: name = "Opus"
        default: name = ext.uppercased()
        }
        return "\(name), \(rate) Hz, \(format.channelCount == 1 ? "mono" : format.channelCount == 2 ? "stereo" : "\(format.channelCount) ch")"
    }
}

/// Chooses the decoder for a file: stb_vorbis for Ogg (iOS has no Vorbis decoder), Core Audio otherwise.
enum Decoders {
    static let supportedExtensions: Set<String> = ["wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "m4a", "mp4", "aac", "adts", "mp3", "ogg", "oga", "alac"]

    static func open(_ url: URL) throws -> PcmSource {
        switch url.pathExtension.lowercased() {
        case "ogg", "oga": return try VorbisSource(url: url)
        default: return try AVFileSource(url: url)
        }
    }

    static func factory(_ url: URL) -> PcmSourceFactory { { try open(url) } }

    /// Opens the file and decodes its first block, so an import never accepts a file that cannot play.
    static func probe(_ url: URL) throws -> (sampleRate: Int, channels: Int, frames: Int64, format: String) {
        let src = try open(url)
        defer { src.close() }
        var tmp = [Float](repeating: 0, count: 1024 * max(src.channels, 1))
        let n = try tmp.withUnsafeMutableBufferPointer { try src.read(into: $0.baseAddress!, maxFrames: 1024) }
        guard n > 0, src.totalFrames != 0 else { throw PcmError.unreadable("The file contains no decodable audio.") }
        var frames = src.totalFrames
        if frames < 0 {
            // unknown length: count by decoding (rare; streams without a length header)
            frames = Int64(n)
            while true {
                let m = try tmp.withUnsafeMutableBufferPointer { try src.read(into: $0.baseAddress!, maxFrames: 1024) }
                if m <= 0 { break }
                frames += Int64(m)
            }
        }
        return (src.sampleRate, src.channels, frames, src.decodedFormat)
    }
}
