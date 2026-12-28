import Accelerate
import AVFoundation
import SeemlessCore

/// Turns a downloaded file into the one kind Seemless keeps: AAC in an M4A file. AAC that arrives as AAC
/// is never encoded again. Everything else is encoded once, at 256 kbit/s, and the result is opened
/// again to see what it really is.
enum AACDownloadService {
    static let bitrate = 256_000

    struct Output {
        var file: URL
        var info: MP4AudioInfo
        /// What the source sent, when it had to be converted ("FLAC", "MP3").
        var convertedFrom: String?
    }

    /// `codec`: what the decoder says the file holds. The result is `file` itself or a new file in `folder`.
    static func prepare(_ file: URL, codec: String, in folder: URL) throws -> Output {
        if codec == "AAC" {
            if let i = try? MP4AudioInfo.read(file) {
                if i.codec == .protected { throw DownloadFailureError(.protected) }
                if i.isAAC { return Output(file: file, info: i, convertedFrom: nil) }
            }
            // bare AAC, or AAC in another container: only the packaging changes
            let out = folder.appendingPathComponent("repacked.m4a")
            if repack(file, to: out), let i = try? MP4AudioInfo.read(out), i.isAAC { return Output(file: out, info: i, convertedFrom: nil) }
        }
        let out = folder.appendingPathComponent("encoded.m4a")
        let seconds = try encode(file, to: out)
        let i = try verify(out)
        guard abs(Double(i.durationMs) / 1000 - seconds) < 0.5 else { throw DownloadFailureError(.importFailed("The conversion to AAC is incomplete.")) }
        return Output(file: out, info: i, convertedFrom: codec)
    }

    /// The file is AAC, whole, and in clear.
    @discardableResult static func verify(_ file: URL) throws -> MP4AudioInfo {
        guard let i = try MP4AudioInfo.read(file), i.isAAC, i.durationMs > 0, i.bitrate > 0 else { throw DownloadFailureError(.importFailed("The conversion to AAC did not work.")) }
        return i
    }

    // MARK: packaging

    private static func repack(_ file: URL, to out: URL) -> Bool {
        try? FileManager.default.removeItem(at: out)
        guard let e = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: AVAssetExportPresetPassthrough), e.supportedFileTypes.contains(.m4a) else { return false }
        e.outputURL = out; e.outputFileType = .m4a
        let done = DispatchSemaphore(value: 0)
        e.exportAsynchronously { done.signal() }
        if done.wait(timeout: .now() + 60) == .timedOut { e.cancelExport(); return false }
        return e.status == .completed
    }

    // MARK: encoding

    /// Rates AAC-LC is made for; higher ones are brought down to the closest of them.
    static func outputRate(_ rate: Double) -> Double {
        if rate <= 48_000 { return [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000].min { abs($0 - rate) < abs($1 - rate) }! }
        return rate.truncatingRemainder(dividingBy: 44_100) == 0 ? 44_100 : 48_000
    }

    /// The highest rate the encoder offers up to 256 kbit/s (mono and low sample rates allow less).
    private static func offeredBitrate(rate: Double, channels: AVAudioChannelCount) -> Int {
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels),
              let aac = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]),
              let c = AVAudioConverter(from: pcm, to: aac) else { return 128_000 }
        let offered = (c.applicableEncodeBitRates ?? c.availableEncodeBitRates ?? []).map(\.intValue).filter { $0 > 0 }
        return offered.filter { $0 <= bitrate }.max() ?? offered.min() ?? 128_000
    }

    /// Returns the length of the source in seconds. Works through the file in small pieces, so its size does not matter.
    private static func encode(_ file: URL, to out: URL) throws -> Double {
        try? FileManager.default.removeItem(at: out)
        let src = try Decoders.open(file)
        defer { src.close() }
        let rate = Double(src.sampleRate), channels = AVAudioChannelCount(src.channels)
        let outRate = outputRate(rate), outChannels = min(channels, 2)
        let format: AVAudioFormat?
        if channels <= 2 { format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels) } else {
            // more than two channels need to be told apart before they can be mixed down to stereo
            format = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)
                .map { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: $0) }
        }
        return try encode(src, from: format, rate: outRate, channels: outChannels, to: out)
    }

    private static func encode(_ src: PcmSource, from format: AVAudioFormat?, rate: Double, channels: AVAudioChannelCount, to out: URL) throws -> Double {
        let failed = DownloadFailureError(.importFailed("iOS could not convert this file to AAC."))
        guard let format else { throw failed }
        var target: AVAudioFile? = try AVAudioFile(forWriting: out, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: offeredBitrate(rate: rate, channels: channels), AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let write = target!.processingFormat
        let block: AVAudioFrameCount = 8192
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { throw failed }
        var samples = [Float](repeating: 0, count: Int(block) * src.channels)
        var frames: Int64 = 0

        /// The next piece in `input`; false at the end.
        func read() throws -> Bool {
            let n = try samples.withUnsafeMutableBufferPointer { try src.read(into: $0.baseAddress!, maxFrames: Int(block)) }
            guard n > 0, let d = input.floatChannelData else { return false }
            samples.withUnsafeBufferPointer { s in
                var zero: Float = 0
                for c in 0..<src.channels { vDSP_vsadd(s.baseAddress! + c, vDSP_Stride(src.channels), &zero, d[c], 1, vDSP_Length(n)) }
            }
            input.frameLength = AVAudioFrameCount(n); frames += Int64(n)
            return true
        }

        if format.sampleRate == rate && format.channelCount == channels {
            while try autoreleasepool(invoking: { () throws -> Bool in guard try read() else { return false }; try target!.write(from: input); return true }) {}
        } else {
            guard let c = AVAudioConverter(from: format, to: write) else { throw failed }
            c.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            c.downmix = format.channelCount > channels
            let room = AVAudioFrameCount(Double(block) * rate / format.sampleRate) + 64
            var ended = false, problem: Error?
            while !ended {
                try autoreleasepool {
                    guard let o = AVAudioPCMBuffer(pcmFormat: write, frameCapacity: room) else { throw failed }
                    var e: NSError?
                    let s = c.convert(to: o, error: &e) { _, status in
                        do { if try read() { status.pointee = .haveData; return input } } catch { problem = error }
                        status.pointee = .endOfStream
                        return nil
                    }
                    if let x = problem ?? e { throw x }
                    if s == .error { throw failed }
                    if o.frameLength > 0 { try target!.write(from: o) }
                    if s == .endOfStream { ended = true }
                }
            }
        }
        target = nil   // finishes the file
        guard frames > 0 else { throw DownloadFailureError(.damaged) }
        return Double(frames) / format.sampleRate
    }
}
