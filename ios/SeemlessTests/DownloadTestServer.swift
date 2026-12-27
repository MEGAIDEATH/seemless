import Foundation
import Network

/// A small web server on this machine for the download tests: real HTTP with byte ranges, slow answers,
/// broken-off connections and addresses that stop working.
final class DownloadTestServer {
    struct Request { let path: String; let headers: [String: String]; var range: String? { headers["range"] } }
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// The connection is closed after this many bytes of the body.
        var cutAfter: Int?
        /// Pause between parts of 32 KB.
        var delay: TimeInterval = 0
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test server")
    private let handler: (Request) -> Answer
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var log: [Request] = []
    private var open = 0
    private var most = 0

    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return log }
    /// The largest number of answers being sent at one time.
    var peak: Int { lock.lock(); defer { lock.unlock() }; return most }
    func url(_ path: String) -> String { "http://localhost:\(port)\(path)" }

    init(_ handler: @escaping (Request) -> Answer) throws {
        self.handler = handler
        listener = try NWListener(using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success, let p = listener.port else { throw URLError(.cannotConnectToHost) }
        port = p.rawValue
    }
    func stop() { listener.cancel() }

    /// A file, with byte ranges unless `ranges` is off.
    static func file(_ d: Data, _ r: Request, ranges: Bool = true, tag: String = "\"v1\"") -> Answer {
        var a = Answer()
        if ranges { a.headers["Accept-Ranges"] = "bytes"; a.headers["ETag"] = tag }
        if ranges, let s = r.range?.replacingOccurrences(of: "bytes=", with: "").split(separator: "-", omittingEmptySubsequences: false).first, let from = Int(s), from < d.count {
            a.status = 206
            a.headers["Content-Range"] = "bytes \(from)-\(d.count - 1)/\(d.count)"
            a.body = d.subdata(in: from..<d.count)
        } else { a.body = d }
        return a
    }

    private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, error in
            guard let self else { return }
            var all = got
            if let d { all.append(d) }
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil { c.cancel() } else { self.read(c, all) }
                return
            }
            let lines = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var h: [String: String] = [:]
            for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
            let first = lines[0].split(separator: " ")
            let r = Request(path: first.count > 1 ? String(first[1]) : "/", headers: h)
            self.lock.lock(); self.log.append(r); self.open += 1; self.most = max(self.most, self.open); self.lock.unlock()
            self.send(c, self.handler(r))
        }
    }

    private func send(_ c: NWConnection, _ a: Answer) {
        var head = "HTTP/1.1 \(a.status) X\r\nContent-Length: \(a.body.count)\r\nConnection: close\r\n"
        for (k, v) in a.headers { head += "\(k): \(v)\r\n" }
        let body = a.cutAfter.map { a.body.prefix($0) } ?? a.body
        func finish() { lock.lock(); open -= 1; lock.unlock(); c.cancel() }
        func part(_ from: Int) {
            if from >= body.count {
                if a.cutAfter != nil { finish() } else { c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in finish() }) }
                return
            }
            let to = min(from + 32_768, body.count)
            c.send(content: body.subdata(in: body.startIndex + from..<body.startIndex + to), completion: .contentProcessed { [queue] e in
                if e != nil { finish() } else if a.delay > 0 { queue.asyncAfter(deadline: .now() + a.delay) { part(to) } } else { part(to) }
            })
        }
        c.send(content: Data((head + "\r\n").utf8), completion: .contentProcessed { e in if e != nil { finish() } else { part(0) } })
    }
}
