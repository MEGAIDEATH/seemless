import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SeemlessCore

struct LabView: View {
    @EnvironmentObject var lab: Lab
    @State private var picking = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if lab.songs.count < 2 { welcome } else {
                        pair
                        Toggle("Mix even if they don’t go together", isOn: $lab.always).font(.subheadline).padding(.horizontal, 4)
                        mixButton
                        ForEach(Engine.allCases) { e in if let m = lab.mixes[e] { MixCard(engine: e, mix: m) } }
                        if lab.mixes[.new] != nil, lab.working == nil { after }
                    }
                    if !lab.songs.isEmpty { list }
                }
                .padding(16)
            }
            .background(LinearGradient(colors: [Color(red: 0.08, green: 0.05, blue: 0.16), .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle("AutoMix Lab")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button { picking = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add Songs").accessibilityIdentifier("lab.add") } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
                switch r { case .success(let u): lab.add(u); case .failure(let e): lab.problem = e.localizedDescription }
            }
            .alert("AutoMix Lab", isPresented: Binding(get: { lab.problem != nil }, set: { if !$0 { lab.problem = nil } })) { Button("OK") {} } message: { Text(lab.problem ?? "") }
            .onChange(of: lab.from) { _ in copied = false }
            .onChange(of: lab.to) { _ in copied = false }
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.path").font(.system(size: 54)).foregroundStyle(LinearGradient(colors: [Lab.ending, Lab.next], startPoint: .leading, endPoint: .trailing))
            Text("Hear the New AutoMix").font(.title2.weight(.bold))
            Text("Add two or more songs from Files. Your Seemless songs are under On My iPhone › Seemless. You then hear just the transition, made by the new AutoMix and by the one Seemless has today.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { picking = true } label: { Text("Add Songs").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.borderedProminent)
            if let w = lab.working { ProgressView(w) }
        }
        .padding(.vertical, 40)
    }

    private var pair: some View {
        HStack(spacing: 8) {
            SongSlot(label: "ENDING", color: Lab.ending, choice: $lab.from)
            Button { lab.swapSongs() } label: { Image(systemName: "arrow.left.arrow.right").font(.headline).frame(width: 36, height: 44) }.accessibilityLabel("Swap Songs")
            SongSlot(label: "NEXT", color: Lab.next, choice: $lab.to)
        }
    }

    private var mixButton: some View {
        Button { lab.mix() } label: {
            Group {
                if let w = lab.working { HStack(spacing: 10) { ProgressView().tint(.white); Text(w).lineLimit(1) } }
                else { Text(lab.mixes.isEmpty ? "Make the Mix" : "Make It Again") }
            }
            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.borderedProminent)
        .disabled(lab.working != nil || lab.a == nil || lab.b == nil || lab.from == lab.to)
        .accessibilityIdentifier("lab.mix")
    }

    private var after: some View {
        HStack(spacing: 12) {
            Button { UIPasteboard.general.string = lab.report(); copied = true } label: { Label(copied ? "Copied" : "Copy Details", systemImage: copied ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity, minHeight: 40) }
            Button { lab.nextPair() } label: { Label("Next Pair", systemImage: "forward").frame(maxWidth: .infinity, minHeight: 40) }
        }
        .buttonStyle(.bordered).font(.subheadline.weight(.semibold))
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Songs").font(.headline)
            ForEach(lab.songs) { s in
                HStack(spacing: 12) {
                    Cover(song: s, size: 40)
                    VStack(alignment: .leading) { Text(s.title).lineLimit(1); if let a = s.artist { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) } }
                    Spacer()
                    Menu {
                        Button("Use as Ending Song") { lab.from = s.id }
                        Button("Use as Next Song") { lab.to = s.id }
                        Button("Remove from the Lab", role: .destructive) { lab.remove(s) }
                    } label: { Image(systemName: "ellipsis").frame(width: 36, height: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("Actions for \(s.title)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
    }
}

private struct Cover: View {
    let song: LabSong, size: CGFloat
    var body: some View {
        Group {
            if let c = song.cover { Image(uiImage: c).resizable().scaledToFill() }
            else { ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").foregroundStyle(.secondary) } }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size / 7, style: .continuous)).accessibilityHidden(true)
    }
}

private struct SongSlot: View {
    @EnvironmentObject var lab: Lab
    let label: String, color: Color
    @Binding var choice: UUID?
    var body: some View {
        let song = lab.songs.first { $0.id == choice }
        Menu { ForEach(lab.songs) { s in Button(s.title) { choice = s.id } } } label: {
            VStack(spacing: 8) {
                Text(label).font(.caption2.weight(.bold)).foregroundStyle(color)
                if let song { Cover(song: song, size: 92) }
                Text(song?.title ?? "Choose a Song").font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center).frame(minHeight: 38, alignment: .top)
            }
            .frame(maxWidth: .infinity).padding(12)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(color.opacity(0.5), lineWidth: 1))
        }
        .accessibilityLabel("\(label.capitalized) song: \(song?.title ?? "none")")
    }
}

/// One engine's transition: play it, see it, and read what was done.
private struct MixCard: View {
    @EnvironmentObject var lab: Lab
    let engine: Engine, mix: LabMix

    var body: some View {
        let on = lab.playing == engine
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button { lab.toggle(engine) } label: { Image(systemName: on ? "stop.fill" : "play.fill").font(.title3).frame(width: 52, height: 52).background(Circle().fill(engine == .new ? Lab.next : .white.opacity(0.18))).foregroundStyle(engine == .new ? .black : .white) }
                    .buttonStyle(.plain).accessibilityLabel("\(on ? "Stop" : "Play") \(engine.title)").accessibilityIdentifier("lab.play.\(engine.rawValue)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.title).font(.title3.weight(.bold))
                    Text(mix.mixEnd > mix.mixAt ? "\(mix.kind), \(Int((mix.mixEnd - mix.mixAt).rounded())) seconds" : mix.kind).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            GeometryReader { g in
                MixPicture(mix: mix, at: on ? lab.position : nil)
                    .contentShape(Rectangle())
                    .onTapGesture { p in lab.play(engine, from: Double(p.x / g.size.width) * mix.seconds) }
            }
            .frame(height: mix.lanes.isEmpty ? 64 : 172)
            .accessibilityHidden(true)
            ForEach(mix.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
            if mix.onOneBeat, mix.checks.beatOffsetMs == nil { Text("The drums were too unclear to check by ear, so the measured tempo was trusted.").font(.footnote).foregroundStyle(.orange) }
            if mix.mixEnd > mix.mixAt {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(mix.checks.lines, id: \.name) { l in
                        Label("\(l.name) \(l.value)", systemImage: l.good ? "checkmark.circle" : "exclamationmark.triangle").font(.caption).foregroundStyle(l.good ? Color.secondary : Color.orange)
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white.opacity(0.06)))
    }
}

/// The loudness of the excerpt, and below it who has the voice, the music, the drums and the bass when.
private struct MixPicture: View {
    let mix: LabMix
    let at: Double?

    var body: some View {
        Canvas { c, size in
            let x0 = mix.mixAt / max(mix.seconds, 0.1) * size.width, x1 = mix.mixEnd / max(mix.seconds, 0.1) * size.width, top: CGFloat = 60
            for (i, v) in mix.wave.enumerated() {
                let x = (Double(i) + 0.5) / Double(mix.wave.count) * size.width, h = max(1, CGFloat(v) * top)
                let t = x1 > x0 ? min(max((x - x0) / (x1 - x0), 0), 1) : (x < x0 ? 0 : 1)
                c.opacity = 1 - t
                c.fill(Path(CGRect(x: x - 0.8, y: (top - h) / 2, width: 1.6, height: h)), with: .color(Lab.ending))
                c.opacity = t
                c.fill(Path(CGRect(x: x - 0.8, y: (top - h) / 2, width: 1.6, height: h)), with: .color(Lab.next))
            }
            c.opacity = 1
            for (n, lane) in mix.lanes.enumerated() {
                let y = top + 10 + CGFloat(n) * 25, h: CGFloat = 20
                c.fill(Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: h), cornerRadius: 4), with: .color(.white.opacity(0.05)))
                for (values, color) in [(lane.ending, Lab.ending), (lane.next, Lab.next)] {
                    var p = Path(); p.move(to: CGPoint(x: color == Lab.ending ? 0 : x0, y: y + h))
                    if color == Lab.ending { p.addLine(to: CGPoint(x: 0, y: y + 2)) }
                    for (i, v) in values.enumerated() { p.addLine(to: CGPoint(x: x0 + (x1 - x0) * CGFloat(i) / CGFloat(max(values.count - 1, 1)), y: y + h - CGFloat(v) * (h - 2))) }
                    if color == Lab.next { p.addLine(to: CGPoint(x: size.width, y: y + 2)); p.addLine(to: CGPoint(x: size.width, y: y + h)) } else { p.addLine(to: CGPoint(x: x1, y: y + h)) }
                    p.closeSubpath()
                    c.fill(p, with: .color(color.opacity(0.55)))
                }
                c.draw(Text(lane.name).font(.caption2.weight(.semibold)).foregroundColor(.white), at: CGPoint(x: 6, y: y + h / 2), anchor: .leading)
            }
            if let at {
                let x = at / max(mix.seconds, 0.1) * size.width
                c.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
            }
        }
    }
}
