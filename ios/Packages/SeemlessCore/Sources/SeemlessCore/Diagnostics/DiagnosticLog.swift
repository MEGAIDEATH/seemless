import Foundation

/// One thing that happened, for finding out afterwards why the app misbehaved. Songs are named by their
/// library id only; titles, artists, lyrics, searches and file paths are never recorded.
public struct DiagnosticEvent: Codable, Equatable, Sendable {
    public enum Category: String, Codable, Sendable, CaseIterable { case app, player, transition, audio, artwork, network, background, system }
    public var at: Date
    public var category: Category
    /// Short, fixed wording, such as "song started".
    public var name: String
    public var trackId: UUID?
    /// Technical detail (error domain and code, numbers).
    public var detail: String?
    public init(at: Date, category: Category, name: String, trackId: UUID? = nil, detail: String? = nil) {
        self.at = at; self.category = category; self.name = name; self.trackId = trackId; self.detail = detail
    }
}

/// What the app was doing at one moment. The last one written before the app disappeared shows its state then.
public struct DiagnosticState: Codable, Equatable, Sendable {
    public var at: Date
    public var foreground = true
    public var playing = false
    public var engineRunning = false
    public var mixing = false
    public var looping = false
    public var trackId: UUID?
    public var positionMs: Int64 = 0
    /// Render callbacks that found no audio, and files that could not be decoded further.
    public var dropouts: Int64 = 0
    public var decodeFailures: Int64 = 0
    /// Kind of background work under way ("loop", "sound"), if any.
    public var backgroundWork: String?
    public var thermal = "nominal"
    public var lowPower = false
    public var memoryMB = 0
    public init(at: Date) { self.at = at }
}

/// One run of the app, from launch until it ended.
public struct DiagnosticSession: Codable, Equatable, Sendable {
    public enum Ending: String, Codable, Sendable {
        /// Still running, or the app announced its end.
        case normal
        /// It was in the background without playing: iOS removes such apps routinely.
        case inBackground
        /// It was on screen or playing music and vanished without a word: a crash, too little memory, or the
        /// user closing it in the app switcher. The app itself cannot tell these apart.
        case unexpected
    }
    public var id: UUID
    public var startedAt: Date
    public var appVersion: String
    public var system: String
    public var endedNormally = false
    public var state: DiagnosticState?
    public init(id: UUID = UUID(), startedAt: Date, appVersion: String, system: String) {
        self.id = id; self.startedAt = startedAt; self.appVersion = appVersion; self.system = system
    }
    public var ending: Ending {
        if endedNormally { return .normal }
        guard let s = state else { return .unexpected }
        return s.foreground || s.playing ? .unexpected : .inBackground
    }
}

/// A small log that survives a crash. Events are appended to a file as they happen (the system keeps what was
/// written even when the app dies at once), and old ones are dropped, so it never grows beyond `limit` events.
/// Usable from any thread; nothing here is called from the audio render callback.
public final class DiagnosticLog: @unchecked Sendable {
    public let directory: URL
    private let limit: Int
    private let queue = DispatchQueue(label: "Seemless diagnostics", qos: .utility)
    private var events: [DiagnosticEvent]
    private var written: Int
    private var handle: FileHandle?
    private var session: DiagnosticSession
    /// The run before this one, as it was left.
    public let previous: DiagnosticSession?
    private var eventsFile: URL { directory.appendingPathComponent("events.jsonl") }
    private var sessionFile: URL { directory.appendingPathComponent("session.json") }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970; e.outputFormatting = [.sortedKeys]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return d }()

    public init(directory: URL, appVersion: String, system: String, limit: Int = 400, now: Date = Date()) {
        self.directory = directory; self.limit = max(limit, 10)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let eventsFile = directory.appendingPathComponent("events.jsonl"), sessionFile = directory.appendingPathComponent("session.json")
        previous = (try? Data(contentsOf: sessionFile)).flatMap { try? Self.decoder.decode(DiagnosticSession.self, from: $0) }
        var old: [DiagnosticEvent] = []
        if let d = try? Data(contentsOf: eventsFile) {
            // a line cut off by a crash is skipped
            for line in d.split(separator: 0x0A) { if let e = try? Self.decoder.decode(DiagnosticEvent.self, from: Data(line)) { old.append(e) } }
        }
        events = Array(old.suffix(self.limit))
        written = 0
        session = DiagnosticSession(startedAt: now, appVersion: appVersion, system: system)
        queue.sync { rewrite(); writeSession() }
    }

    deinit { try? handle?.close() }

    public func record(_ category: DiagnosticEvent.Category, _ name: String, track: UUID? = nil, detail: String? = nil, at: Date = Date()) {
        let e = DiagnosticEvent(at: at, category: category, name: String(name.prefix(80)), trackId: track, detail: detail.map(Self.clean))
        queue.async { [self] in
            // the same failure over and over (a server that is down) is kept once
            if let l = events.last, l.category == e.category, l.name == e.name, l.trackId == e.trackId, l.detail == e.detail, e.at.timeIntervalSince(l.at) < 5 { return }
            events.append(e)
            if events.count > limit { events.removeFirst(events.count - limit) }
            guard written < limit * 2, let h = handle, var line = try? Self.encoder.encode(e) else { rewrite(); return }
            line.append(0x0A)
            do { try h.write(contentsOf: line); written += 1 } catch { rewrite() }
        }
    }

    /// Records an error by its type, domain and code. Its message is left out: it can contain names or addresses.
    public func record(_ category: DiagnosticEvent.Category, _ name: String, track: UUID? = nil, error: Error) {
        record(category, name, track: track, detail: Self.describe(error))
    }

    public static func describe(_ error: Error) -> String {
        let n = error as NSError
        var s = "\(type(of: error)) \(n.domain) \(n.code)"
        if let u = n.userInfo[NSUnderlyingErrorKey] as? NSError { s += " (\(u.domain) \(u.code))" }
        return s
    }

    public func update(_ state: DiagnosticState) { queue.async { [self] in session.state = state; writeSession() } }
    /// The app is about to end in an orderly way.
    public func endNormally() { queue.sync { session.endedNormally = true; writeSession() } }

    /// Oldest first.
    public var recent: [DiagnosticEvent] { queue.sync { events } }
    public var current: DiagnosticSession { queue.sync { session } }

    public func clear() { queue.sync { events = []; rewrite() } }

    /// Addresses, paths and e-mail addresses are removed and the length is limited, whatever a caller passes.
    static func clean(_ s: String) -> String {
        var words: [String] = []
        for w in s.split(whereSeparator: { $0 == " " || $0.isNewline }) {
            words.append(w.contains("/") || w.contains("@") ? "…" : String(w))
        }
        return String(words.joined(separator: " ").prefix(200))
    }

    private func rewrite() {
        try? handle?.close()
        handle = nil
        var d = Data()
        for e in events { if let l = try? Self.encoder.encode(e) { d.append(l); d.append(0x0A) } }
        try? d.write(to: eventsFile, options: .atomic)
        written = events.count
        handle = try? FileHandle(forWritingTo: eventsFile)
        _ = try? handle?.seekToEnd()
    }

    private func writeSession() { if let d = try? Self.encoder.encode(session) { try? d.write(to: sessionFile, options: .atomic) } }
}

/// The text a user can read and choose to share.
public enum DiagnosticReport {
    public static func text(current: DiagnosticSession, previous: DiagnosticSession?, events: [DiagnosticEvent], systemReports: [String], library: [String], now: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out = ["Seemless diagnostic report", "Created: \(f.string(from: now))", "",
                   "Contains technical events and song ids. It contains no titles, artists, lyrics, audio, recordings, searches, file paths or passwords.", ""]
        out += ["THIS RUN"] + describe(current, f) + [""]
        if let p = previous { out += ["THE RUN BEFORE", "Ended: \(label(p.ending))"] + describe(p, f) + [""] }
        if !library.isEmpty { out += ["LIBRARY"] + library + [""] }
        out.append("EVENTS (oldest first)")
        for e in events {
            var l = "\(f.string(from: e.at)) [\(e.category.rawValue)] \(e.name)"
            if let t = e.trackId { l += " song=\(t.uuidString.prefix(8))" }
            if let d = e.detail { l += " \(d)" }
            out.append(l)
        }
        if events.isEmpty { out.append("none") }
        out += ["", "REPORTS FROM iOS"] + (systemReports.isEmpty ? ["none delivered"] : systemReports)
        return out.joined(separator: "\n") + "\n"
    }

    public static func label(_ e: DiagnosticSession.Ending) -> String {
        switch e {
        case .normal: return "normally"
        case .inBackground: return "in the background, not playing (normal for iOS)"
        case .unexpected: return "without notice (a crash, too little memory, or closed in the app switcher)"
        }
    }

    private static func describe(_ s: DiagnosticSession, _ f: ISO8601DateFormatter) -> [String] {
        var l = ["Seemless \(s.appVersion), \(s.system)", "Started: \(f.string(from: s.startedAt))"]
        guard let st = s.state else { return l + ["No state recorded"] }
        l.append("Last state: \(f.string(from: st.at)), \(st.foreground ? "on screen" : "in the background"), \(st.playing ? "playing" : "not playing")")
        l.append("Audio: engine \(st.engineRunning ? "running" : "stopped"), mixing \(st.mixing), looping \(st.looping), position \(st.positionMs) ms, dropouts \(st.dropouts), decode failures \(st.decodeFailures)")
        if let t = st.trackId { l.append("Song: \(t.uuidString.prefix(8))") }
        l.append("Device: \(st.memoryMB) MB used, temperature \(st.thermal), Low Power Mode \(st.lowPower ? "on" : "off"), background work \(st.backgroundWork ?? "none")")
        return l
    }
}
