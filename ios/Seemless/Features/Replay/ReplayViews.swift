import SwiftUI
import SeemlessCore

/// The cover of a Replay: every year and month has its own colours; the year is written large behind.
struct ReplayCover: View {
    let replay: Replay
    var large = false

    private var colors: [Color] {
        // a year is gold, as the first Replay ever was meant to look; months go round the colour wheel
        guard let m = replay.month else {
            let shift = Double((replay.year % 5)) * 0.17
            return [Color(hue: (0.13 + shift).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.95), Color(hue: (0.06 + shift).truncatingRemainder(dividingBy: 1), saturation: 0.85, brightness: 0.78)]
        }
        let h = (Double(m - 1) / 12 + 0.55).truncatingRemainder(dividingBy: 1)
        return [Color(hue: h, saturation: 0.6, brightness: 0.9), Color(hue: (h + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.5)]
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                // a curl of light
                Canvas { ctx, s in
                    ctx.addFilter(.blur(radius: s.width * 0.02))
                    var p = Path()
                    p.move(to: CGPoint(x: s.width * 1.05, y: s.height * 0.1))
                    p.addQuadCurve(to: CGPoint(x: s.width * 0.2, y: s.height * 0.62), control: CGPoint(x: s.width * 0.85, y: s.height * 0.66))
                    p.addQuadCurve(to: CGPoint(x: s.width * 1.05, y: s.height * 0.1), control: CGPoint(x: s.width * 0.95, y: s.height * 0.8))
                    ctx.fill(p, with: .linearGradient(Gradient(colors: [.white.opacity(0.55), .white.opacity(0.02)]), startPoint: CGPoint(x: s.width, y: s.height * 0.2), endPoint: CGPoint(x: s.width * 0.3, y: s.height * 0.7)))
                }
                Text("’" + String(format: "%02d", replay.year % 100))
                    .font(.system(size: h * 0.62, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.28))
                    .fixedSize().position(x: w * 0.6, y: h * 0.74)
                VStack(alignment: .leading, spacing: 0) {
                    Text(replay.isYear ? "Replay" : String(replay.title.split(separator: " ")[0]))
                        .font(.system(size: w * (replay.isYear ? 0.17 : 0.13), weight: .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                    if large && !replay.finished { Text("So far").font(.headline).foregroundStyle(.white.opacity(0.85)) }
                }
                .padding(w * 0.07)
            }
            .frame(width: w, height: h).clipped()
        }
        .accessibilityHidden(true)
    }
}

/// Account's Replay section: the newest year as a wide card, then the months.
struct ReplayShelf: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var collections: PersonalCollections
    var body: some View {
        let years = collections.replays.filter(\.isYear), months = collections.replays.filter { !$0.isYear }
        VStack(alignment: .leading, spacing: 18) {
            if years.isEmpty && months.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your first Replay is on its way.").font(.headline)
                    Text("A month's collection appears after five real listens, a year's after 25.").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            }
            if !years.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(years) { r in
                            link(r) {
                                ZStack(alignment: .bottomLeading) {
                                    ReplayCover(replay: r, large: true)
                                    LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Your Top Songs of \(String(r.year))").font(.headline)
                                        Text(ReplayShelf.line(r)).font(.subheadline).opacity(0.9)
                                    }
                                    .foregroundStyle(.white).padding(16)
                                }
                                .frame(width: 310, height: 210)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            if !months.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) { ForEach(months.prefix(12)) { r in link(r) { ReplayCell(replay: r).frame(width: 150) } } }.padding(.horizontal, 16)
                }
            }
        }
    }

    private func link<V: View>(_ r: Replay, @ViewBuilder _ label: () -> V) -> some View {
        NavigationLink { ReplayView(replayId: r.id) } label: { label() }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(r.title), \(Self.line(r))").accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("replay.\(r.id)")
            .contextMenu { ReplayMenu(replay: r) }
    }

    static func line(_ r: Replay) -> String { "\(r.differentSongs) songs · \(minutes(r))" }
    static func minutes(_ r: Replay) -> String { "\(Milestones.format(Int(r.minutes))) minute\(r.minutes == 1 ? "" : "s")" }
}

struct ReplayCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let replay: Replay
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ReplayCover(replay: replay).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(replay.title).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(replay.finished ? ReplayShelf.minutes(replay) : "So far").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
    }
}

/// Every Replay, year by year.
struct ReplaysView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var collections: PersonalCollections
    var body: some View {
        let years = Array(Set(collections.replays.map(\.year))).sorted(by: >)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(years, id: \.self) { y in
                    HomeSectionTitle(title: String(y))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(collections.replays.filter { $0.year == y }) { r in
                            NavigationLink { ReplayView(replayId: r.id) } label: { ReplayCell(replay: r) }
                                .buttonStyle(.plain).contextMenu { ReplayMenu(replay: r) }
                                .accessibilityIdentifier("replays.\(r.id)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                Text("Made on this iPhone from what you listened to. A finished month or year no longer changes.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).padding(16)
            }
        }
        .themedBackground()
        .navigationTitle("Replay")
    }
}

struct ReplayMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections
    let replay: Replay
    var body: some View {
        Button { play(shuffle: false) } label: { Label("Play", systemImage: "play") }
        Button { play(shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }
        Button { player.addToQueue(tracks.map(\.id)) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { library.createPlaylist(replay.title, trackIds: tracks.map(\.id)) } label: { Label("Save as Playlist", systemImage: "square.and.arrow.down") }
        Button { library.pendingShare = .replay(replay.id) } label: { Label("Share…", systemImage: "square.and.arrow.up") }
    }
    private var tracks: [Track] { collections.songs(replay).compactMap(\.track) }
    private func play(shuffle: Bool) { let ts = tracks; if !ts.isEmpty { player.play(ts, startAt: shuffle ? Int.random(in: 0..<ts.count) : 0, shuffle: shuffle) } }
}

/// One Replay: its songs, artists, albums and figures. Songs no longer on this iPhone stay in the list but cannot be played.
struct ReplayView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections
    let replayId: String
    @State private var all = false

    var body: some View {
        if let r = collections.replay(replayId) {
            let songs = collections.songs(r), tracks = songs.compactMap(\.track)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 12) {
                        ReplayCover(replay: r, large: true).frame(width: 250, height: 250)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                        Text(r.title).font(.title.weight(.bold))
                        Text(r.finished ? ReplayShelf.line(r) : ReplayShelf.line(r) + " so far").font(.subheadline).foregroundStyle(Theme.secondaryText)
                        PlayShuffleButtons(play: { player.play(tracks, startAt: 0, shuffle: false) },
                                           shuffle: { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } })
                            .disabled(tracks.isEmpty)
                    }
                    .frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.top, 8)
                    figures(r)
                    if !r.topArtists.isEmpty {
                        HomeSectionTitle(title: "Top Artists")
                        shelf(r.topArtists, round: true)
                    }
                    if !r.topAlbums.isEmpty {
                        HomeSectionTitle(title: "Top Albums")
                        shelf(r.topAlbums, round: false)
                    }
                    HomeSectionTitle(title: "Top Songs", subtitle: tracks.count < songs.count ? "\(songs.count - tracks.count) of them are not on this iPhone and cannot be played." : nil)
                    ForEach(Array(songs.prefix(all ? songs.count : 25).enumerated()), id: \.element.song.id) { i, s in row(i + 1, s.song, s.track, tracks) }
                    if songs.count > 25 && !all { Button("Show All \(songs.count) Songs") { all = true }.padding(16) }
                }
                .padding(.bottom, 24)
            }
            .themedBackground()
            .navigationTitle(r.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { library.pendingShare = .replay(r.id) } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share \(r.title)").accessibilityIdentifier("replay.share")
                    Menu { ReplayMenu(replay: r) } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Replay actions")
                }
            }
        } else {
            ContentUnavailableNote(title: "Replay not available", text: "There is not enough listening for this period.")
        }
    }

    private func figures(_ r: Replay) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
            count(Int(r.minutes), "minute")
            figure(String(format: "%.1f", Double(r.listenedMs) / 3_600_000), "hours")
            count(Int(r.plays), "play")
            count(Int(r.differentSongs), "song")
            count(Int(r.differentArtists), "artist")
            count(Int(r.activeDays), "day")
        }
        .padding(16)
    }
    private func count(_ n: Int, _ unit: String) -> some View { figure(Milestones.format(n), n == 1 ? unit : unit + "s") }
    private func figure(_ v: String, _ k: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.title2.weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(k).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(themeObserver.palette.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func shelf(_ list: [Tally], round: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                    Button { open(t, artist: round) } label: {
                        VStack(alignment: round ? .center : .leading, spacing: 5) {
                            if round { ArtistAvatar(name: t.label, size: 104) } else { ArtworkImage(trackId: t.artTrackId, size: 130, corner: 10) }
                            Text("\(i + 1). \(t.label)").font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("\(t.plays) play\(t.plays == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        .frame(width: round ? 110 : 130, alignment: round ? .center : .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func open(_ t: Tally, artist: Bool) {
        if artist { library.pendingPage = library.page(for: OnlineArtist(name: t.label)) }
        else if let a = t.artTrackId.flatMap({ library.index.album(of: $0) }) { library.pendingPage = .album(a.id) }
    }

    private func row(_ n: Int, _ s: Replay.Song, _ t: Track?, _ playable: [Track]) -> some View {
        Button { if let t { player.play(playable, startAt: playable.firstIndex { $0.id == t.id } ?? 0, shuffle: false) } } label: {
            HStack(spacing: 12) {
                Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(Theme.accent).frame(minWidth: 28, alignment: .trailing)
                ArtworkImage(trackId: t?.id, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).lineLimit(1)
                    Text(t == nil ? "Not on this iPhone · \(s.artist ?? "")" : s.artist ?? "").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("\(s.plays) play\(s.plays == 1 ? "" : "s")").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .opacity(t == nil ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(t == nil)
        .contextMenu { if let t { TrackMenu(track: t) } }
        .accessibilityElement(children: .combine)
    }
}
