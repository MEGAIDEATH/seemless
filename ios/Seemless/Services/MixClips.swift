import AVFoundation
import SeemlessCore

/// The slow round of a mix's planet as a silent clip, for the top of the mix's page. Drawn once, a picture at a time and
/// with rests, while the page is open; closing the page pauses the work and opening it again goes on from there.
final class MixClips {
    /// Another number when the drawing changes, as in `MixCoverCache`.
    static let shared = MixClips(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("MixClips-1", isDirectory: true))

    private let folder: URL?, size: Int, rate: Int, seconds: Double, rest: TimeInterval
    private let queue = DispatchQueue(label: "Seemless mix clips", qos: .utility)
    private var job: Job?

    init(folder: URL?, size: Int = 540, rate: Int = 24, seconds: Double = MixCoverArt.round, rest: TimeInterval = 0.015) {
        self.folder = folder; self.size = size; self.rate = rate; self.seconds = seconds; self.rest = rest
    }

    private final class Stop {
        private let lock = NSLock()
        private var on = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func set() { lock.lock(); on = true; lock.unlock() }
    }

    /// The finished clip, or nil when it could not be made or the task was cancelled.
    func clip(_ id: String) async -> URL? {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
                queue.async { c.resume(returning: self.make(id, stop)) }
            }
        } onCancel: { stop.set() }
    }

    private func make(_ id: String, _ stop: Stop) -> URL? {
        guard !stop.isSet, let folder, let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        let done = folder.appendingPathComponent(name + ".mp4")
        if FileManager.default.fileExists(atPath: done.path) { return done }
        if job?.id != id {
            job?.drop()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            job = Job(id: id, file: folder.appendingPathComponent("drawing.mp4"), size: size, rate: rate, count: Int(seconds * Double(rate)))
        }
        guard let j = job else { return nil }
        while j.next < j.count {
            if stop.isSet { return nil }
            let went: Bool = autoreleasepool { j.step(stopped: { stop.isSet }) }
            if !went {
                if !stop.isSet { j.drop(); job = nil }
                return nil
            }
            if rest > 0 { Thread.sleep(forTimeInterval: rest) }
        }
        job = nil
        guard j.finish() else { j.drop(); return nil }
        do { try FileManager.default.moveItem(at: j.file, to: done); return done } catch { return nil }
    }

    /// One clip being written.
    private final class Job {
        let id: String, file: URL, size: Int, rate: Int, count: Int
        private(set) var next = 0
        private let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor

        init?(id: String, file: URL, size: Int, rate: Int, count: Int) {
            self.id = id; self.file = file; self.size = size; self.rate = rate; self.count = count
            try? FileManager.default.removeItem(at: file)
            guard let w = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { return nil }
            let compression: [String: Any] = [AVVideoAverageBitRateKey: 1_400_000, AVVideoMaxKeyFrameIntervalKey: rate * 5]
            let video: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size, AVVideoCompressionPropertiesKey: compression]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: video)
            input.expectsMediaDataInRealTime = false
            let pixels: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size, kCVPixelBufferHeightKey as String: size]
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pixels)
            self.input = input
            writer = w
            guard w.canAdd(input) else { return nil }
            w.add(input)
            guard w.startWriting() else { return nil }
            w.startSession(atSourceTime: .zero)
        }

        func step(stopped: () -> Bool) -> Bool {
            var waited = 0
            while !input.isReadyForMoreMediaData {
                if stopped() || writer.status != .writing || waited > 1_000 { return false }
                Thread.sleep(forTimeInterval: 0.005); waited += 1
            }
            guard let pool = adaptor.pixelBufferPool else { return false }
            var made: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return false }
            let picture: [UInt8] = MixCoverArt.render(id, size: size, place: .page, time: Double(next) / Double(count))
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                let row = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<size {
                    let to = base + y * row
                    var from = 4 * y * size
                    for x in 0..<size {
                        let o = 4 * x
                        to[o] = picture[from + 2]; to[o + 1] = picture[from + 1]; to[o + 2] = picture[from]; to[o + 3] = 255
                        from += 4
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(next), timescale: CMTimeScale(rate))) else { return false }
            next += 1
            return true
        }

        func finish() -> Bool {
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(rate)))
            let wait = DispatchSemaphore(value: 0)
            writer.finishWriting { wait.signal() }
            return wait.wait(timeout: .now() + 20) == .success && writer.status == .completed
        }

        func drop() { if writer.status == .writing { writer.cancelWriting() }; try? FileManager.default.removeItem(at: file) }
    }
}
