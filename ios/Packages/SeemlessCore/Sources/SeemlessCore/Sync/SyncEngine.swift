import Foundation

/// Keeps the same personal library on several iPhones without a server. Every device writes only its own
/// documents to a place all of them can read (a folder in iCloud Drive) and reads the others'. This type
/// is the whole of the merging and knows nothing about files or the network: `sync` takes what is here,
/// what this device remembers and what the others published, and returns the merged library.
///
/// Rules (ios/SYNC.md):
/// - every value has its own version; the newer one wins. Changes made on two iPhones without knowing of
///   each other are a conflict: playlists are merged song by song, for other values the newer is kept and the user is told;
/// - deletions are remembered. A deleted song never deletes music on another iPhone;
/// - listens are separate events, each kept once; statistics are worked out from the merged events;
/// - play counts only grow; the earlier day of a milestone is kept;
/// - a song whose music is only on the other iPhone is added marked as unavailable, never as playable.
public enum SyncEngine {
    public static func sync(_ state: SyncState, ledger start: SyncLedger, remote: [SyncDocument], deviceName: String, appVersion: String, now: Date = Date(),
                            allowDeletions: Bool = false) -> SyncOutcome {
        var run = Run(state: state, ledger: start, remote: remote, now: now)
        run.identifySongs()
        if let n = run.noteLocalChanges(), !allowDeletions { return .unexpectedDeletions(count: n) }
        run.takeRemoteChanges()
        run.mergeListens()
        run.settle()
        return .merged(state: run.s, ledger: run.ledger, documents: run.documents(name: deviceName, app: appVersion), report: run.report)
    }

    /// After unexpected deletions the user wants everything back: the other iPhones' copies count as new.
    public static func forgetting(_ l: SyncLedger) -> SyncLedger { var n = SyncLedger(device: l.device); n.conflicts = l.conflicts; return n }

    private struct Run {
        var s: SyncState
        var ledger: SyncLedger
        let remote: [SyncDocument]
        let now: Date
        var report = SyncReport()
        var values: [String: String] = [:]
        /// Names changed on this device since the last sync.
        var changed = Set<String>()
        var stamp: Int64
        /// Best entry per name from the other devices.
        var winners: [String: SyncEntry] = [:]
        var trackIndex: [UUID: Int] = [:]
        let others: [SyncDocument]
        /// Song name → that song's track id on the iPhone it came from.
        let origins: [String: UUID]
        /// Playlists of which another iPhone has the version that is now here.
        var shared: [String: [String]] = [:]

        init(state: SyncState, ledger: SyncLedger, remote: [SyncDocument], now: Date) {
            s = state; self.ledger = ledger; self.remote = remote; self.now = now
            others = remote.filter { $0.device != ledger.device }
            origins = Dictionary(others.flatMap { $0.trackKeys.compactMap { id, k in UUID(uuidString: id).map { (k, $0) } } }, uniquingKeysWith: { a, _ in a })
            var newest = ledger.entries.values.map(\.v.stamp).max() ?? 0
            for d in others { for (k, e) in d.entries {
                newest = max(newest, e.v.stamp)
                if let w = winners[k], w.v >= e.v { continue }
                winners[k] = e
            } }
            stamp = max(Int64(now.timeIntervalSince1970 * 1000), newest + 1)
            reindex()
            dropSongPictures()
        }
        /// Songs' pictures are not synchronized any more (each iPhone gets them from the internet): what earlier
        /// versions noted about them is forgotten, never published as deleted, so an older Seemless keeps its pictures.
        private mutating func dropSongPictures() {
            for n in ledger.entries.keys where Self.song(n)?.attribute == "artwork" { ledger.entries[n] = nil }
            for id in trackIndex.keys { ledger.pending[id.uuidString] = nil }
        }
        mutating func reindex() { trackIndex = Dictionary(s.snapshot.tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }

        func key(_ id: UUID) -> String? { ledger.songKeys[id.uuidString] }
        func id(_ song: String) -> UUID? { ledger.aliases[song].flatMap(UUID.init(uuidString:)) }
        func track(_ song: String) -> Track? { id(song).flatMap { trackIndex[$0] }.map { s.snapshot.tracks[$0] } }
        func all() -> [String: String] { SyncValues.all(s, ledger: ledger, key: key) }
        static func song(_ name: String) -> (song: String, attribute: String?)? {
            let p = name.split(separator: "/", maxSplits: 2).map(String.init)
            return p.count > 1 && p[0] == "song" ? (p[1], p.count > 2 ? p[2] : nil) : nil
        }

        // MARK: 1. which song is which

        mutating func identifySongs() {
            for t in s.snapshot.tracks where key(t.id) == nil {
                let base = SyncValues.songKey(t)
                var k = base, n = 2
                while let other = ledger.aliases[k], other != t.id.uuidString, UUID(uuidString: other).map({ trackIndex[$0] != nil }) == true { k = "\(base)#\(n)"; n += 1 }   // the same file twice
                ledger.songKeys[t.id.uuidString] = k; ledger.aliases[k] = t.id.uuidString
            }
            // songs the other iPhones know under another name (another copy of the same recording)
            var renamed: [String: String] = [:]
            for d in others {
                let known = Set(d.entries.keys.compactMap { n -> UUID? in Self.song(n).flatMap { $0.attribute == nil ? id($0.song) : nil } })
                let candidates = s.snapshot.tracks.filter { !known.contains($0.id) }
                guard !candidates.isEmpty else { continue }
                var unknown: [(String, Track)] = []
                for (name, e) in d.entries where e.deleted != true {
                    guard let sk = Self.song(name), sk.attribute == nil, ledger.aliases[sk.song] == nil, let t = SyncValues.value(e.value, Track.self) else { continue }
                    unknown.append((sk.song, t))
                }
                unknown.sort { $0.0 < $1.0 }
                var taken = Set<UUID>()
                for m in SharePackage.match(unknown.enumerated().map { SharePackage.Entry($1.1, position: $0) }, library: candidates) {
                    guard let id = m.trackId, !taken.contains(id), let i = trackIndex[id], m.isSameVersion(s.snapshot.tracks[i]), let mine = key(id) else { continue }
                    taken.insert(id)
                    let theirs = unknown[m.entry.position].0
                    ledger.aliases[theirs] = id.uuidString
                    if theirs < mine { ledger.songKeys[id.uuidString] = theirs; renamed[mine] = theirs }   // both sides choose the same one
                }
            }
            guard !renamed.isEmpty else { return }
            for (name, e) in ledger.entries {
                guard let sk = Self.song(name), var to = renamed[sk.song] else { continue }
                while let next = renamed[to] { to = next }
                let new = "song/\(to)" + (sk.attribute.map { "/\($0)" } ?? "")
                if ledger.entries[new] == nil { ledger.entries[new] = e }
                // the old name goes, so that no iPhone keeps a second copy of the song's entry
                ledger.entries[name] = sk.attribute == nil ? .init(v: .init(stamp, ledger.device), knows: with(e.knows, stamp), deleted: true, digest: "") : nil
            }
        }

        // MARK: 2. what changed here

        /// Gives everything changed on this device a new version. Returns a number when suspiciously much is gone.
        mutating func noteLocalChanges() -> Int? {
            values = all()
            var gone: [String] = [], present = 0
            for (name, e) in ledger.entries {
                if e.deleted { if e.kept, values[name] == nil { ledger.entries[name]!.kept = false }; continue }
                if values[name] != nil { if Self.organises(name) { present += 1 }; continue }
                if e.digest == "-" { continue }
                if let sk = Self.song(name), sk.attribute != nil, track(sk.song) == nil { ledger.entries[name] = nil; continue }
                if name.hasPrefix("artist/") { ledger.entries[name] = nil; continue }          // only a cache
                gone.append(name)
            }
            let organised = gone.filter(Self.organises)
            for name in gone { change(name, nil) }
            for (name, v) in values {
                let d = SyncValues.digest(v)
                if let e = ledger.entries[name] {
                    if e.kept || (!e.deleted && e.digest == d) { continue }
                    change(name, d)
                } else {
                    let first = ledger.initial ? natural(name, v) : stamp
                    ledger.entries[name] = .init(v: .init(first, ledger.device), knows: [ledger.device: first], digest: d)
                    changed.insert(name)
                }
            }
            return organised.count >= 10 && organised.count > present ? organised.count : nil
        }
        /// Things the user made by hand: losing most of them at once is not normal use.
        static func organises(_ n: String) -> Bool { ["playlist/", "loop/", "smart/", "follow/", "favalbum/", "favartist/"].contains { n.hasPrefix($0) } || n.hasSuffix("/favorite") }

        private mutating func change(_ name: String, _ digest: String?) {
            var e = ledger.entries[name] ?? .init(v: .init(0, ledger.device), knows: [:], digest: "")
            e.v = .init(stamp, ledger.device); e.knows = with(e.knows, stamp)
            e.deleted = digest == nil; e.kept = false; e.digest = digest ?? ""
            ledger.entries[name] = e
            changed.insert(name)
        }
        private func with(_ k: [String: Int64], _ stamp: Int64) -> [String: Int64] { var n = k; n[ledger.device] = stamp; return n }
        private static func covers(_ a: [String: Int64], _ b: [String: Int64]) -> Bool { b.allSatisfy { a[$0.key] ?? .min >= $0.value } }
        private static func union(_ a: [String: Int64], _ b: [String: Int64]) -> [String: Int64] { a.merging(b, uniquingKeysWith: max) }
        /// In a first sync the time a thing was really changed, where it is known: otherwise 1, so that any
        /// later change on either side wins.
        private func natural(_ name: String, _ v: String) -> Int64 {
            var d: Date?
            if name.hasPrefix("playlist/") { d = SyncValues.value(v, SyncValues.PlaylistValue.self)?.updatedAt }
            else if name.hasPrefix("artist/") { d = SyncValues.value(v, ArtistProfile.self)?.fetchedAt }
            else if name.hasPrefix("loop/") { d = SyncValues.value(v, SyncValues.LoopValue.self)?.loop.createdAt }
            return d.map { min(stamp, Int64($0.timeIntervalSince1970 * 1000)) } ?? 1
        }

        // MARK: 3. what changed elsewhere

        mutating func takeRemoteChanges() {
            var settings: [String: JSONValue?] = [:]
            // songs first: playlists, loops and attributes refer to them
            let order = winners.keys.sorted { (rank($0), $0) < (rank($1), $1) }
            var songKeysSeen = false
            for name in order {
                if !songKeysSeen, rank(name) > 0 { songKeysSeen = true; reindex() }
                guard let theirs = winners[name] else { continue }
                let mine = ledger.entries[name]
                if name.hasPrefix("milestone/") { earlier(name); continue }
                var known = theirs.knows
                if let mine {
                    if mine.v == theirs.v { ledger.entries[name]!.knows = Self.union(mine.knows, theirs.knows); settled(name); continue }
                    if Self.covers(mine.knows, theirs.knows) { continue }                                   // already taken into account
                    known = Self.union(mine.knows, theirs.knows)
                    if theirs.deleted != true, !mine.deleted, let v = theirs.value, values[name] == v {      // the same on both sides
                        ledger.entries[name]!.v = max(theirs.v, mine.v); ledger.entries[name]!.knows = known
                        if theirs.v > mine.v { changed.remove(name) }
                        settled(name)
                        continue
                    }
                    if !Self.covers(theirs.knows, mine.knows) {
                        // changed on both sides
                        if name.hasPrefix("playlist/"), mergePlaylist(name, mine, theirs, known) { continue }
                        if !ignorable(name), !Set(mine.knows.keys).isDisjoint(with: theirs.knows.keys) {
                            note(SyncValues.describe(name, theirs.value ?? values[name], s.snapshot, { self.track($0) }), "Changed on both iPhones: the newer change was kept.")
                        }
                        if theirs.v < mine.v {
                            ledger.entries[name]!.knows = known
                            if let sk = Self.song(name), sk.attribute == nil, theirs.deleted != true, let i = id(sk.song).flatMap({ trackIndex[$0] }), !s.snapshot.tracks[i].isPlaceholder,
                               let t = SyncValues.value(theirs.value, Track.self) { s.snapshot.tracks[i].fillGaps(from: t) }
                            continue
                        }
                    }
                }
                guard apply(name, theirs, &settings) else { continue }
                ledger.entries[name]!.knows = known
                changed.remove(name)
                settled(name)
                report.received += 1
            }
            s.snapshot.settings = SyncValues.apply(settings, to: s.snapshot.settings)
            for d in others { for (k, c) in d.counts {
                guard let id = id(k), let i = trackIndex[id] else { continue }
                s.snapshot.tracks[i].playCount = max(s.snapshot.tracks[i].playCount, c.plays)
                s.snapshot.tracks[i].skipCount = max(s.snapshot.tracks[i].skipCount, c.skips)
                if let l = c.last, l > (s.snapshot.tracks[i].lastPlayedAt ?? .distantPast) { s.snapshot.tracks[i].lastPlayedAt = l }
            } }
        }
        /// Both sides now have the same version of a playlist: later changes are compared with it.
        private mutating func settled(_ name: String) { if name.hasPrefix("playlist/") { shared[name] = [] } }
        private func rank(_ n: String) -> Int { guard let sk = Self.song(n) else { return n.hasPrefix("loop/") ? 1 : 3 }; return sk.attribute == nil ? 0 : 2 }
        private func ignorable(_ n: String) -> Bool { n.hasPrefix("artist/") || (Self.song(n).map { $0.attribute == nil } ?? false) }
        private mutating func note(_ what: String, _ result: String) {
            ledger.conflicts.insert(.init(at: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)), what: what, result: result), at: 0)
            if ledger.conflicts.count > 50 { ledger.conflicts.removeLast(ledger.conflicts.count - 50) }
            report.conflicts += 1
        }

        /// A milestone is reached on the earliest day any iPhone knows, whatever was written last.
        private mutating func earlier(_ name: String) {
            let id = String(name.dropFirst("milestone/".count))
            let days = others.compactMap { SyncValues.value($0.entries[name]?.value, LocalDate.self) }
            guard let d = days.min(), let v = winners[name]?.v else { return }
            if (s.snapshot.milestones[id] ?? LocalDate(9999, 1, 1)) > d { s.snapshot.milestones[id] = d; report.received += 1; changed.remove(name) }
            if ledger.entries[name] == nil { ledger.entries[name] = .init(v: v, knows: winners[name]!.knows, digest: "") } else if ledger.entries[name]!.v < v { ledger.entries[name]!.v = v }
        }

        /// Both sides changed the playlist: nothing either of them added is lost, what either removed stays removed.
        private mutating func mergePlaylist(_ name: String, _ mine: SyncLedger.Entry, _ theirs: SyncEntry, _ known: [String: Int64]) -> Bool {
            guard theirs.deleted != true, !mine.deleted, let b = SyncValues.value(theirs.value, SyncValues.PlaylistValue.self), let a = SyncValues.value(values[name], SyncValues.PlaylistValue.self),
                  a.mix == nil, b.mix == nil,     // a mix is taken as the newer one has it, never both together
                  a.songs.sorted() != b.songs.sorted() else { return false }
            let newer = theirs.v > mine.v ? b : a, older = theirs.v > mine.v ? a : b
            var v = newer
            v.songs = SyncValues.merge(base: mine.base ?? [], newer: newer.songs, older: older.songs)
            v.favoritedAt = newer.favoritedAt ?? older.favoritedAt; v.picture = newer.picture ?? older.picture; v.details = newer.details ?? older.details
            var none: [String: JSONValue?] = [:]
            _ = apply(name, SyncEntry(v: .init(stamp, ledger.device), knows: with(known, stamp), deleted: nil, value: SyncValues.json(v)), &none)
            changed.insert(name)
            shared[name] = b.songs
            note(SyncValues.describe(name, theirs.value, s.snapshot, { self.track($0) }), "Changed on both iPhones: the songs of both versions were put together.")
            return true
        }

        /// Takes one entry over. Returns whether it was used.
        private mutating func apply(_ name: String, _ e: SyncEntry, _ settings: inout [String: JSONValue?]) -> Bool {
            let p = name.split(separator: "/", maxSplits: 2).map(String.init)
            let gone = e.deleted == true, was = ledger.entries[name]
            guard p.count > 1, gone || e.value != nil else { return false }
            func rest() -> String { String(name.dropFirst(p[0].count + 1)) }
            var kept = false
            switch p[0] {
            case "song":
                if p.count == 2 { guard applySong(p[1], e, &kept) else { return false } }
                else {
                    guard let id = id(p[1]), let i = trackIndex[id] else { return false }
                    if let a = SyncValues.attributeByName[p[2]] { a.set(&s.snapshot.tracks[i], gone ? nil : e.value) }
                    else { return false }     // from a newer Seemless: left for later
                }
            case "setting":
                if gone { settings[rest()] = .some(nil) } else if let v = SyncValues.value(e.value, JSONValue.self) { settings[rest()] = .some(v) } else { return false }
            case "profile":
                guard p[1] == "photo" else { return false }
                if gone { s.photo = nil; ledger.pending["photo"] = nil; report.photoRemoved = true }
                else if let d = SyncValues.value(e.value, String.self) { if d != s.photo { ledger.pending["photo"] = d } else { ledger.pending["photo"] = nil }; report.photoRemoved = false }
            case "playlist":
                guard let id = UUID(uuidString: p[1]) else { return false }
                let at = s.snapshot.playlists.firstIndex { $0.id == id }
                if gone { if let at { s.snapshot.playlists.remove(at: at) } }
                else {
                    guard let v = SyncValues.value(e.value, SyncValues.PlaylistValue.self) else { return false }
                    var l = at.map { s.snapshot.playlists[$0] } ?? Playlist(id: id, name: v.name, createdAt: v.createdAt)
                    l.name = v.name; l.details = v.details; l.createdAt = v.createdAt; l.updatedAt = v.updatedAt; l.favoritedAt = v.favoritedAt
                    l.trackIds = songs(v.songs, present: l.mix == nil && v.mix == nil ? l.trackIds : [])
                    l.mix = v.mix.map { m in var x = MixLink(id: m.id, given: songs(m.given, present: [])); x.removed = Set(songs(m.removed, present: [])); return x }
                    if let d = v.picture {
                        let now = l.artworkId.flatMap { ledger.pending[$0.uuidString] ?? s.pictures[$0] }
                        if now != d { let new = UUID(); l.artworkId = new; ledger.pending[new.uuidString] = d }
                    } else { l.artworkId = nil }
                    if let at { s.snapshot.playlists[at] = l } else { s.snapshot.playlists.append(l) }
                }
            case "smart":
                s.snapshot.smartPlaylists.removeAll { $0.id == rest() }
                if !gone { guard let v = SyncValues.value(e.value, SmartPlaylist.self) else { return false }; s.snapshot.smartPlaylists.append(v) }
            case "loop":
                guard let id = UUID(uuidString: p[1]) else { return false }
                let at = s.snapshot.loops.firstIndex { $0.id == id }
                if gone {
                    if let at { s.snapshot.loops.remove(at: at) }
                    for i in s.snapshot.tracks.indices where s.snapshot.tracks[i].selectedLoopId == id { s.snapshot.tracks[i].selectedLoopId = nil }
                } else {
                    guard var v = SyncValues.value(e.value, SyncValues.LoopValue.self) else { return false }
                    if self.id(v.song) == nil { let new = UUID().uuidString; ledger.aliases[v.song] = new; ledger.songKeys[new] = v.song }   // its song was removed: the loop stays
                    v.loop.trackId = self.id(v.song)!
                    if let at { v.loop.lastUsedAt = s.snapshot.loops[at].lastUsedAt; v.loop.passCount = s.snapshot.loops[at].passCount; s.snapshot.loops[at] = v.loop }
                    else { s.snapshot.loops.append(v.loop) }
                }
            case "follow":
                s.snapshot.followedArtists.removeAll { $0.key == rest() }
                if !gone { guard let v = SyncValues.value(e.value, FollowedArtist.self) else { return false }; s.snapshot.followedArtists.append(v) }
            case "favalbum":
                s.snapshot.favoriteAlbums.removeAll { $0.key == rest() }
                if !gone { guard let v = SyncValues.value(e.value, FavoriteAlbum.self) else { return false }; s.snapshot.favoriteAlbums.append(v) }
            case "favartist":
                s.snapshot.favoriteArtists.removeAll { $0.key == rest() }
                if !gone { guard let v = SyncValues.value(e.value, FavoriteArtist.self) else { return false }; s.snapshot.favoriteArtists.append(v) }
            case "recognition":
                s.snapshot.recognitions.removeAll { $0.id.uuidString == p[1] }
                if !gone {
                    guard var v = SyncValues.value(e.value, SyncValues.RecognitionValue.self) else { return false }
                    v.record.linkedTrackId = v.song.flatMap { self.id($0) }
                    let at = s.snapshot.recognitions.firstIndex { $0.recognizedAt < v.record.recognizedAt } ?? s.snapshot.recognitions.count
                    s.snapshot.recognitions.insert(v.record, at: at)
                }
            case "rotation":
                guard let id = id(rest()) else { return false }
                if gone { s.snapshot.rotation.excludedTrackIds.remove(id) } else { s.snapshot.rotation.excludedTrackIds.insert(id) }
            case "mix":
                if p[1] == "enabled" { s.snapshot.mixPreferences.enabled = gone || e.value != "false"; break }
                guard p.count > 2 else { return false }
                switch p[1] {
                case "song": guard let id = id(p[2]) else { return false }
                    if gone { s.snapshot.mixPreferences.excludedTrackIds.remove(id) } else { s.snapshot.mixPreferences.excludedTrackIds.insert(id) }
                case "artist": if gone { s.snapshot.mixPreferences.excludedArtistKeys.remove(p[2]) } else { s.snapshot.mixPreferences.excludedArtistKeys.insert(p[2]) }
                case "state":
                    let v = SyncValues.value(e.value, SyncValues.MixValue.self)
                    s.snapshot.mixPreferences.states[p[2], default: .init()].customTitle = v?.title
                    s.snapshot.mixPreferences.states[p[2]]?.removed = v?.removed ?? false
                default: return false
                }
            case "artist":
                guard !gone, let v = SyncValues.value(e.value, ArtistProfile.self) else { return false }
                s.artistInfo.profiles[rest()] = v
            case "history":
                guard p[1] == "cleared", let at = SyncValues.value(e.value, Int64.self) else { return false }
                s.snapshot.historyClearedAt = max(at, s.snapshot.historyClearedAt ?? 0)
            default: return false      // from a newer Seemless
            }
            var new = SyncLedger.Entry(v: e.v, knows: e.knows, deleted: gone, kept: kept, digest: "")
            new.base = was?.base
            ledger.entries[name] = new
            return true
        }

        /// The songs of a playlist here. Songs the other iPhone no longer has, but this one does, keep their place.
        private func songs(_ names: [String], present: [UUID]) -> [UUID] {
            var out = names.compactMap { n in id(n).flatMap { trackIndex[$0] != nil ? $0 : nil } }
            for (i, t) in present.enumerated() {
                guard let k = key(t), ledger.entries["song/\(k)"]?.kept == true, trackIndex[t] != nil, !out.contains(t) else { continue }
                let before = present[..<i].last { out.contains($0) }
                out.insert(t, at: before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
            }
            return out
        }

        private mutating func applySong(_ k: String, _ e: SyncEntry, _ kept: inout Bool) -> Bool {
            if e.deleted == true {
                guard let id = id(k), let i = trackIndex[id], key(id) == k else { return true }
                if s.snapshot.tracks[i].isPlaceholder {
                    s.snapshot.tracks.remove(at: i); reindex()
                    for p in s.snapshot.playlists.indices { s.snapshot.playlists[p].trackIds.removeAll { $0 == id } }
                } else { kept = true }        // its music is here: it stays
                return true
            }
            guard let theirs = SyncValues.value(e.value, Track.self) else { return false }
            if let id = id(k), let i = trackIndex[id] {
                let here = s.snapshot.tracks[i]
                if here.isPlaceholder {
                    var t = theirs
                    t.id = here.id; t.fileName = here.fileName
                    t.lastPlayedAt = here.lastPlayedAt; t.playCount = here.playCount; t.skipCount = here.skipCount; t.hasArtwork = here.hasArtwork; t.artworkEdited = here.artworkEdited
                    t.libraryOnlyFields = here.libraryOnlyFields; t.originalTags = here.originalTags
                    for a in SyncValues.attributes { if let v = a.get(here) { a.set(&t, v) } }
                    s.snapshot.tracks[i] = t
                } else { s.snapshot.tracks[i].fillGaps(from: theirs) }
                return true
            }
            // new here: listed, but without music
            var t = theirs
            t.id = id(k) ?? origins[k].flatMap { trackIndex[$0] == nil && ledger.songKeys[$0.uuidString] == nil ? $0 : nil } ?? UUID()
            t.fileName = Track.placeholderPrefix + t.id.uuidString
            ledger.aliases[k] = t.id.uuidString; ledger.songKeys[t.id.uuidString] = k
            s.snapshot.tracks.append(t); trackIndex[t.id] = s.snapshot.tracks.count - 1
            report.newSongs += 1
            return true
        }

        // MARK: 4. listens

        mutating func mergeListens() {
            let cleared = s.snapshot.historyClearedAt ?? .min
            var ids = Set(s.history.map(\.id)), moments = Set(s.history.map { "\($0.trackKey)@\($0.startedAt)" })
            var byText: [String: UUID] = [:]
            for t in s.snapshot.tracks { byText[TextKey.track(t.artist ?? t.albumArtist, t.title)] = t.id }
            var new: [ListenRecord] = []
            let names = Dictionary(others.flatMap { d in d.trackKeys.map { ("\(d.device)/\($0.key)", $0.value) } }, uniquingKeysWith: { a, _ in a })
            for d in others { for var r in d.listens where r.startedAt > cleared && !ids.contains(r.id) && moments.insert("\(r.trackKey)@\(r.startedAt)").inserted {
                ids.insert(r.id)
                r.device = d.device
                r.localTrackId = r.localTrackId.flatMap { names["\(d.device)/\($0.uuidString)"] }.flatMap { id($0) } ?? byText[r.trackKey]
                new.append(r)
            } }
            let before = s.history.count
            s.history.removeAll { $0.startedAt <= cleared }
            report.newListens = new.count
            guard !new.isEmpty || s.history.count != before else { return }
            s.history = (s.history + new).sorted { $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.id < $1.id }
            guard !new.isEmpty else { return }
            var heard: [UUID: Int] = [:]
            for r in s.history where r.genuine { if let id = r.localTrackId { heard[id, default: 0] += 1 } }
            for i in s.snapshot.tracks.indices { s.snapshot.tracks[i].playCount = max(s.snapshot.tracks[i].playCount, heard[s.snapshot.tracks[i].id] ?? 0) }
        }

        // MARK: 5. remember and publish

        /// Remembers how everything looks now, so that only later changes count as made on this iPhone.
        mutating func settle() {
            values = all()
            for (name, v) in values {
                let d = SyncValues.digest(v)
                if ledger.entries[name] == nil { ledger.entries[name] = .init(v: .init(stamp, ledger.device), knows: [ledger.device: stamp], digest: d) }
                else if !ledger.entries[name]!.deleted { ledger.entries[name]!.digest = d }
                // the songs both sides have; empty = as they are now
                if let list = shared[name] { ledger.entries[name]!.base = list.isEmpty ? SyncValues.value(v, SyncValues.PlaylistValue.self)?.songs : list }
            }
            for (name, e) in ledger.entries where !e.deleted && values[name] == nil { ledger.entries[name]!.digest = "-" }
            report.sent = changed.count
            ledger.initial = false
        }

        func documents(name: String, app: String) -> [String: SyncDocument] {
            func empty() -> SyncDocument { SyncDocument(device: ledger.device, deviceName: name, appVersion: app) }
            var songs = empty(), artists = empty(), rest = empty()
            for (k, e) in ledger.entries {
                let v = e.deleted ? nil : values[k]
                guard e.deleted || v != nil else { continue }
                let x = SyncEntry(v: e.v, knows: e.knows, deleted: e.deleted ? true : nil, value: v)
                if k.hasPrefix("artist/") { artists.entries[k] = x } else if Self.song(k).map({ $0.attribute == nil }) == true { songs.entries[k] = x } else { rest.entries[k] = x }
            }
            for t in s.snapshot.tracks {
                guard let k = key(t.id) else { continue }
                songs.trackKeys[t.id.uuidString] = k
                if t.playCount > 0 || t.skipCount > 0 || t.lastPlayedAt != nil { rest.counts[k] = SyncCounts(plays: t.playCount, skips: t.skipCount, last: t.lastPlayedAt) }
            }
            var out = ["songs": songs, "profile": rest, "artists": artists]
            // listens recorded here, by month: a file changes only while its month does
            for r in s.history where r.device == nil {
                let c = r.localDate.components, f = String(format: "listens-%04d-%02d", c.year, c.month)
                out[f, default: empty()].listens.append(r)
            }
            return out
        }
    }
}

extension Track {
    /// Adds what another iPhone knows about this song where nothing is known here.
    mutating func fillGaps(from o: Track) {
        func add<T>(_ f: TagField, _ p: WritableKeyPath<Track, T?>) { if self[keyPath: p] == nil, !editedByUser(f), let v = o[keyPath: p] { self[keyPath: p] = v; if let s = o.provenance[f.rawValue] { provenance[f.rawValue] = s } } }
        add(.artist, \.artist); add(.album, \.album); add(.albumArtist, \.albumArtist); add(.composer, \.composer); add(.track, \.trackNumber); add(.disc, \.discNumber); add(.year, \.year)
        if TextKey.genre(genre) == nil, !editedByUser(.genre), TextKey.genre(o.genre) != nil { setGenres(o.allGenres); if let s = o.provenance["genre"] { provenance["genre"] = s } }
        if catalogue == nil { catalogue = o.catalogue }
        if download == nil { download = o.download }
        if contentHash == nil, o.fileSize == fileSize { contentHash = o.contentHash }
        trackTotal = trackTotal ?? o.trackTotal; discTotal = discTotal ?? o.discTotal
        if dates.original == nil, provenance["originalDate"] == nil, o.provenance["originalDate"] != Track.manual { dates.original = o.dates.original; provenance["originalDate"] = o.provenance["originalDate"] }
        dates.release = dates.release ?? o.dates.release; dates.recorded = dates.recorded ?? o.dates.recorded; dates.reissue = dates.reissue ?? o.dates.reissue
    }
}
