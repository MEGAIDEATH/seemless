import Foundation

/// "Receive from Computer": the iPhone shows an address, a browser on the same Wi-Fi opens it and sends ZIP files or
/// songs. This is the part that speaks HTTP, without any networking of its own, so it is tested on Linux.
/// No code is asked for: the user opens the page on the iPhone, and only their own network reaches it. What stays is that
/// other websites open in the same browser cannot send anything here (see `isFromThePage`).

/// One browser connection. Feed it what arrives, do what it says; every answer closes the connection.
public final class ReceiverConnection {
    public struct File: Equatable, Sendable {
        /// The name on the computer, safe to show and to take the ending from. Never used as a path.
        public let name: String
        public let url: URL
    }
    public enum Step: Equatable {
        case more
        case answer(Data)
        /// A whole file has arrived. Answer with `ReceiverConnection.accepted(id)`.
        case file(File)
        /// The browser asks how far a file is. Answer with `ReceiverConnection.status(…)`.
        case question(id: String)
    }

    private let folder: URL
    private let freeSpace: () -> Int64
    private var head = Data()
    private var out: FileHandle?
    private var file: File?
    private var finished = false
    public private(set) var expected: Int64 = 0
    public private(set) var received: Int64 = 0
    /// The file arriving now.
    public var arriving: String? { finished ? nil : file?.name }

    static let headLimit = 32 << 10
    /// Kept free on the iPhone.
    static let reserve: Int64 = 200 << 20

    public init(folder: URL, freeSpace: @escaping () -> Int64) {
        self.folder = folder; self.freeSpace = freeSpace
    }
    deinit { abandon() }

    /// The connection is gone: a half-received file is removed.
    public func abandon() {
        guard !finished else { return }
        finished = true
        try? out?.close(); out = nil
        if let f = file { try? FileManager.default.removeItem(at: f.url) }
    }

    public func receive(_ d: Data) -> Step {
        guard !finished else { return .more }
        if out != nil { return write(d) }
        head.append(d)
        guard let end = head.range(of: Data("\r\n\r\n".utf8)) else {
            return head.count > Self.headLimit ? finish(Self.reply(431, "Request too large")) : .more
        }
        let rest = Data(head[end.upperBound...]), top = String(decoding: head[..<end.lowerBound], as: UTF8.self)
        head = Data()
        return start(top, rest)
    }

    private func finish(_ d: Data) -> Step { abandon(); return .answer(d) }

    private func start(_ top: String, _ rest: Data) -> Step {
        let lines = top.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ").map(String.init)
        guard first.count == 3, first[2].hasPrefix("HTTP/1") else { return finish(Self.reply(400, "Bad request")) }
        var fields: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":") else { continue }
            fields[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let target = first[1].split(separator: "?", maxSplits: 1).map(String.init), path = target.first ?? "/"
        var query: [String: String] = [:]
        for q in (target.count > 1 ? target[1] : "").split(separator: "&") {
            let kv = q.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { query[kv[0]] = kv[1].removingPercentEncoding }
        }
        if first[0] == "GET", path == "/" { return finish(Self.page()) }
        guard ["/check", "/upload", "/status"].contains(path) else { return finish(Self.reply(404, "Not found")) }
        guard Self.isFromThePage(fields) else { return finish(Self.reply(403, "Open the address shown on your iPhone.")) }
        switch (first[0], path) {
        // asked before sending: a refusal in the middle of an upload does not reach every browser
        case ("GET", "/check"): return finish(refusal(Self.clean(query["name"] ?? ""), query["size"].flatMap { Int64($0) }) ?? Self.reply(200, "OK"))
        case ("GET", "/status"): finished = true; return .question(id: query["id"] ?? "")
        case ("PUT", "/upload"): return begin(query["name"] ?? "", fields["content-length"].flatMap { Int64($0) }, rest)
        default: return finish(Self.reply(405, "Not allowed"))
        }
    }

    /// A website cannot send this header to another address without being allowed to (this never allows it), and one whose name
    /// was pointed at the iPhone's address shows by that name.
    static func isFromThePage(_ fields: [String: String]) -> Bool {
        guard fields["x-seemless"] == "1", let host = fields["host"]?.lowercased() else { return false }
        if host.hasPrefix("[") { return true }
        let name = host.split(separator: ":").first ?? ""
        return name == "localhost" || (!name.isEmpty && name.allSatisfy { $0 == "." || ("0"..."9").contains($0) })
    }

    private func refusal(_ name: String, _ length: Int64?) -> Data? {
        guard Self.accepts(name) else { return Self.reply(415, "Seemless takes ZIP files and songs.") }
        guard let length, length > 0 else { return Self.reply(411, "This file is empty.") }
        // songs are unpacked beside the ZIP, so it needs room twice
        let need = SongArchive.ending(name) == "zip" ? length.multipliedReportingOverflow(by: 2) : (length, false)
        guard !need.1, need.0 < freeSpace() - Self.reserve else { return Self.reply(507, "There is not enough free space on your iPhone.") }
        return nil
    }

    private func begin(_ given: String, _ length: Int64?, _ rest: Data) -> Step {
        let name = Self.clean(given)
        if let r = refusal(name, length) { return finish(r) }
        expected = length ?? 0
        let f = File(name: name, url: folder.appendingPathComponent("\(UUID().uuidString).\(SongArchive.ending(name))"))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: f.url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            file = f
            out = try FileHandle(forWritingTo: f.url)
        } catch { return finish(Self.reply(500, "The file could not be saved on your iPhone.")) }
        return write(rest)
    }

    private func write(_ d: Data) -> Step {
        guard let out, let f = file else { return .more }
        let part = d.prefix(Int(min(Int64(d.count), expected - received)))
        do { if !part.isEmpty { try out.write(contentsOf: part) } } catch { return finish(Self.reply(507, "The file could not be saved. Your iPhone may be full.")) }
        received += Int64(part.count)
        guard received == expected else { return .more }
        do { try out.close() } catch { return finish(Self.reply(507, "The file could not be saved. Your iPhone may be full.")) }
        self.out = nil; finished = true
        return .file(f)
    }

    public static func accepts(_ name: String) -> Bool { let e = SongArchive.ending(name); return e == "zip" || SongArchive.songExtensions.contains(e) }

    /// The last part of whatever was sent, without control characters.
    static func clean(_ s: String) -> String {
        let last = s.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let safe = String(String.UnicodeScalarView(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        guard safe.count > 200 else { return safe }
        return String(safe.prefix(190)) + "." + ending(safe)
    }
    private static func ending(_ s: String) -> String { String(SongArchive.ending(s).prefix(8)) }

    // MARK: answers

    /// How a received file is doing.
    public struct Status: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case waiting, importing, done, failed, unknown }
        public var state: State
        public var done: Int
        public var total: Int
        public var text: String
        public init(_ state: State, done: Int = 0, total: Int = 0, text: String = "") { self.state = state; self.done = done; self.total = total; self.text = text }
    }
    public static func accepted(_ id: String) -> Data { json(["id": id]) }
    public static func status(_ s: Status) -> Data { json(s) }

    private static func json<T: Encodable>(_ v: T) -> Data { response(200, "application/json", (try? JSONEncoder().encode(v)) ?? Data("{}".utf8)) }
    static func reply(_ status: Int, _ text: String) -> Data { response(status, "text/plain; charset=utf-8", Data(text.utf8)) }
    static func page() -> Data { response(200, "text/html; charset=utf-8", Data(ReceiverPage.html.utf8)) }
    private static func response(_ status: Int, _ type: String, _ body: Data) -> Data {
        let head = ["HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")", "Content-Type: \(type)", "Content-Length: \(body.count)", "Connection: close",
                    "Cache-Control: no-store", "X-Content-Type-Options: nosniff", "X-Frame-Options: DENY", "Referrer-Policy: no-referrer",
                    "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'"]
        return Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }
}
