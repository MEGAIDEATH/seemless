import SwiftUI
import SeemlessCore

/// The picture of something shared: an album, a playlist, an artist, a recap… Always drawn in the same size
/// (a 4:5 picture, 1080 × 1350 pixels) and in its own colours, so it looks the same on every iPhone, in every
/// theme and with every text size. The same view is the preview on the share and import pages.
struct ShareCard: View {
    static let size = CGSize(width: 360, height: 450)
    let manifest: SharePackage.Manifest
    /// Decoded pictures: "cover" and the figures' entry names.
    var images: [String: UIImage] = [:]
    var tint: Color = Color(hex: 0xFA2D48)

    var body: some View {
        ZStack {
            background
            VStack(alignment: .leading, spacing: 0) {
                if let f = manifest.figures { figures(f) } else { music }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Image(systemName: "infinity").font(.system(size: 12, weight: .bold))
                    Text("Seemless").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(manifest.kind.label).font(.system(size: 11, weight: .medium)).opacity(0.7)
                }
            }
            .padding(24)
        }
        .foregroundStyle(.white)
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .environment(\.dynamicTypeSize, .large)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(manifest.kind.label): \(manifest.title)" + (manifest.figures.map { ", \(Milestones.format($0.minutes)) minutes" } ?? ""))
    }

    private var background: some View {
        ZStack {
            Color(white: 0.06)
            if let c = images["cover"] {
                Image(uiImage: c).resizable().scaledToFill().frame(width: Self.size.width, height: Self.size.height).blur(radius: 50, opaque: true).saturation(1.3).opacity(0.75)
            }
            LinearGradient(colors: [tint.opacity(images["cover"] == nil ? 0.9 : 0.35), .black.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    // MARK: songs, albums, playlists, artists

    private var music: some View {
        let artist = manifest.kind == .artist
        return VStack(alignment: artist ? .center : .leading, spacing: 0) {
            picture("cover", size: 250, corner: artist ? 125 : 14, symbol: artist ? "person.fill" : "music.note")
                .shadow(color: .black.opacity(0.4), radius: 16, y: 8).frame(maxWidth: .infinity).padding(.bottom, 20)
            Text(manifest.title).font(.system(size: 25, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(artist ? .center : .leading)
            if let s = manifest.subtitle ?? manifest.details, !s.isEmpty { Text(s).font(.system(size: 15, weight: .medium)).opacity(0.85).lineLimit(2).padding(.top, 3) }
            if let s = facts { Text(s).font(.system(size: 13)).opacity(0.65).padding(.top, 5) }
        }
        .frame(maxWidth: .infinity)
    }
    private var facts: String? {
        let year = manifest.releaseDate.map { String($0.prefix(4)) }
        let ts = manifest.tracks
        guard manifest.kind != .artist, !ts.isEmpty else { return manifest.kind == .artist ? manifest.artist?.profile.activeYears : year }
        let time = formatTime(ts.reduce(0) { $0 + $1.durationMs })
        return [year, ts.count > 1 ? "\(ts.count) songs" : nil, time].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: recaps and statistics

    private func figures(_ f: SharePackage.Figures) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let s = manifest.subtitle { Text(s.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1).opacity(0.7) }
            Text(manifest.title).font(.system(size: 24, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Milestones.format(f.minutes)).font(.system(size: 54, weight: .heavy, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
                Text(f.minutes == 1 ? "minute" : "minutes").font(.system(size: 17, weight: .semibold)).opacity(0.8)
            }
            HStack(spacing: 0) {
                ForEach(f.numbers.filter { ["Plays", "Songs", "Artists", "Albums"].contains($0.label) }, id: \.label) { n in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(n.value).font(.system(size: 17, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                        Text(n.label).font(.system(size: 11)).opacity(0.7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 2).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 14) {
                column("Top Artists", f.topArtists, round: true)
                column("Top Songs", f.topSongs, round: false)
            }
            if let a = f.topAlbums.first {
                HStack(spacing: 8) {
                    picture(a.artwork, size: 34, corner: 5, symbol: "square.stack")
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Top Album").font(.system(size: 10, weight: .semibold)).opacity(0.7)
                        Text([a.name, a.detail].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let m = f.milestones.first, manifest.kind == .statistics { Label(m.label.components(separatedBy: ": ").last ?? m.label, systemImage: "seal.fill").font(.system(size: 11, weight: .semibold)).lineLimit(1) }
                }
                .padding(.top, 12)
            }
        }
    }

    private func column(_ title: String, _ list: [SharePackage.Figures.Ranked], round: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12, weight: .semibold)).opacity(0.7)
            ForEach(Array(list.prefix(5).enumerated()), id: \.offset) { i, r in
                HStack(spacing: 7) {
                    picture(r.artwork, size: 25, corner: round ? 12.5 : 4, symbol: round ? "person.fill" : "music.note")
                    Text(r.name).font(.system(size: 13, weight: i == 0 ? .bold : .medium)).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func picture(_ name: String?, size: CGFloat, corner: CGFloat, symbol: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if let i = name.flatMap({ images[$0] }) { Image(uiImage: i).resizable().scaledToFill().frame(width: size, height: size).clipShape(shape) }
        else { shape.fill(.white.opacity(0.15)).frame(width: size, height: size).overlay(Image(systemName: symbol).font(.system(size: size * 0.4)).opacity(0.7)) }
    }

    @MainActor static func render(_ m: SharePackage.Manifest, images: [String: UIImage], tint: Color) -> UIImage? {
        let r = ImageRenderer(content: ShareCard(manifest: m, images: images, tint: tint))
        r.scale = 3; r.isOpaque = true
        return r.uiImage
    }

    /// Decodes the pictures a card needs, off the main thread.
    static func load(cover: URL?, pictures: [String: URL]) async -> [String: UIImage] {
        await Task.detached(priority: .userInitiated) {
            var out: [String: UIImage] = [:]
            if let cover, let i = ArtworkStore.decode(cover, maxPixel: 900) { out["cover"] = i }
            for (n, u) in pictures { if let i = ArtworkStore.decode(u, maxPixel: 120) { out[n] = i } }
            return out
        }.value
    }
}

/// The card, made to fit the width it gets.
struct ShareCardPreview: View {
    let card: ShareCard
    var height: CGFloat = 270
    var body: some View {
        let scale = height / ShareCard.size.height
        card.scaleEffect(scale).frame(width: ShareCard.size.width * scale, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14) // room for the shadow, which a list row would cut off
    }
}
