import SwiftUI
import SeemlessCore

/// Waveform loop editor: drag A and B, fine-tune them, preview the seam, save or replace the loop.
struct LoopEditorView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    let track: Track
    /// The saved loop being edited (Replace), or nil for a new loop.
    let editing: SavedLoop?
    /// Starting boundaries when not editing a saved loop (e.g. a candidate being adjusted).
    var initial: LoopRegion? = nil

    @State private var peaks: [Float] = []
    @State private var totalFrames: Int64 = 0
    @State private var rate = 44_100
    @State private var start: Int64 = 0
    @State private var end: Int64 = 0
    @State private var initialStart: Int64 = 0
    @State private var initialEnd: Int64 = 0
    @State private var name = ""
    @State private var loadError: String?
    @State private var message: String?
    @State private var busy = false
    @State private var dragging: Marker?

    enum Marker { case a, b }

    var body: some View {
        NavigationStack {
            Group {
                if let loadError {
                    Text(loadError).foregroundStyle(.yellow).padding()
                } else if peaks.isEmpty {
                    ProgressView("Reading the waveform…")
                } else {
                    editor
                }
            }
            .navigationTitle(editing == nil ? "New Loop" : "Edit Loop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { player.endPreview(); dismiss() } }
            }
            .task { await load() }
        }
    }

    // MARK: layout

    private var editor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(track.title).font(.headline)
                waveform.frame(height: 150)
                HStack {
                    timeLabel("A", start)
                    Spacer()
                    Text("Length \(String(format: "%.3f", Double(end - start) / Double(rate))) s").font(.subheadline.monospacedDigit())
                    Spacer()
                    timeLabel("B", end)
                }
                fineTune("Start (A)", marker: .a)
                fineTune("End (B)", marker: .b)
                if player.current?.id == track.id {
                    HStack {
                        Button { setFromPlayhead(.a) } label: { Label("A = playhead", systemImage: "arrow.down.to.line") }
                        Spacer()
                        Button { setFromPlayhead(.b) } label: { Label("B = playhead", systemImage: "arrow.down.to.line") }
                    }
                    .font(.subheadline)
                }
                TextField("Name (optional)", text: $name).textFieldStyle(.roundedBorder)
                if let message { Text(message).font(.footnote).foregroundStyle(.yellow) }
                HStack(spacing: 12) {
                    Button { preview() } label: {
                        Label(player.preview?.label == previewLabel ? "Stop" : "Preview", systemImage: player.preview?.label == previewLabel ? "stop.fill" : "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button { start = initialStart; end = initialEnd; message = nil } label: { Label("Reset", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                }
                HStack(spacing: 12) {
                    if editing != nil {
                        Button { save(replace: true) } label: { Text("Replace Loop").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                        Button { save(replace: false) } label: { Text("Save as New").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    } else {
                        Button { save(replace: false) } label: { Text("Save Loop").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                    }
                }
                .disabled(busy)
                Text("Drag the handles under the waveform, or fine-tune with the buttons. Preview plays the last seconds before B and jumps back to A, the way the loop will sound.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .padding()
        }
    }

    private var waveform: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let waveH = geo.size.height - 44
            let ax = x(start, w)
            let bx = x(end, w)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let n = peaks.count
                    guard n > 0 else { return }
                    let mid = waveH / 2
                    let barW = size.width / CGFloat(n)
                    for i in 0..<n {
                        let px = CGFloat(i) * barW
                        let h = max(1, CGFloat(peaks[i]) * waveH)
                        let inside = px >= ax && px <= bx
                        ctx.fill(Path(CGRect(x: px, y: mid - h / 2, width: max(barW - 0.5, 0.5), height: h)),
                                 with: .color(inside ? Theme.accent : Color.white.opacity(0.35)))
                    }
                }
                .frame(height: waveH)
                Rectangle().fill(Theme.accent.opacity(0.12)).frame(width: max(bx - ax, 1), height: waveH).offset(x: ax)
                Rectangle().fill(Theme.accent).frame(width: 2, height: waveH).offset(x: ax - 1)
                Rectangle().fill(Theme.accent).frame(width: 2, height: waveH).offset(x: bx - 1)
                if player.current?.id == track.id && player.engine.sampleRate == rate {
                    Playhead(clock: player.clock, x: { x(player.engine.currentFrame, w) }, height: waveH)
                }
                handle("A").offset(x: ax - 22, y: waveH + 2).gesture(drag(.a, width: w))
                handle("B").offset(x: bx - 22, y: waveH + 2).gesture(drag(.b, width: w))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Waveform with loop from \(formatTime(ms(start))) to \(formatTime(ms(end)))")
    }

    private func handle(_ s: String) -> some View {
        Text(s).font(.headline).foregroundStyle(.black)
            .frame(width: 44, height: 40)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }

    private func drag(_ m: Marker, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                dragging = m
                let f = frame(atX: v.location.x, width: width)
                setMarker(m, f)
            }
            .onEnded { _ in dragging = nil }
    }

    private func fineTune(_ title: String, marker m: Marker) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                ForEach([-1000, -100, -10, -1, 1, 10, 100, 1000], id: \.self) { stepMs in
                    Button(stepMs > 0 ? "+\(label(stepMs))" : "−\(label(-stepMs))") {
                        nudge(m, ms: stepMs)
                    }
                    .font(.caption.monospacedDigit())
                    .buttonStyle(.bordered)
                    .frame(minWidth: 36, minHeight: 36)
                }
            }
            Button { snapZero(m) } label: { Label("Snap to zero crossing", systemImage: "waveform.path") }.font(.caption)
        }
    }

    private func label(_ ms: Int) -> String { ms >= 1000 ? "\(ms / 1000)s" : "\(ms)" }

    private func timeLabel(_ s: String, _ f: Int64) -> some View {
        Text("\(s) \(preciseTime(f))").font(.subheadline.monospacedDigit().weight(.semibold))
    }

    // MARK: geometry / values

    private func x(_ f: Int64, _ w: CGFloat) -> CGFloat { totalFrames > 0 ? CGFloat(Double(f) / Double(totalFrames)) * w : 0 }
    private func frame(atX x: CGFloat, width: CGFloat) -> Int64 { Int64(Double(min(max(x / width, 0), 1)) * Double(totalFrames)) }
    private func ms(_ f: Int64) -> Int64 { f * 1000 / Int64(max(rate, 1)) }
    private func preciseTime(_ f: Int64) -> String {
        let s = Double(f) / Double(rate)
        return String(format: "%ld:%06.3f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }

    /// Redrawn on its own as the song moves on, without drawing the waveform again.
    private struct Playhead: View {
        @ObservedObject var clock: PlaybackClock
        let x: () -> CGFloat
        let height: CGFloat
        var body: some View { Rectangle().fill(Color.white).frame(width: 1, height: height).offset(x: x()) }
    }

    private func setMarker(_ m: Marker, _ f: Int64) {
        let minGap = Int64(rate) / 10
        switch m {
        case .a: start = min(max(f, 0), end - minGap)
        case .b: end = max(min(f, totalFrames), start + minGap)
        }
        message = nil
        if player.preview?.label == previewLabel { pushPreview() }
    }

    private func nudge(_ m: Marker, ms: Int) {
        let delta = Int64(ms) * Int64(rate) / 1000
        setMarker(m, (m == .a ? start : end) + delta)
    }

    private func setFromPlayhead(_ m: Marker) { setMarker(m, player.engine.currentFrame) }

    private func snapZero(_ m: Marker) {
        let url = library.fileURL(track)
        let f = m == .a ? start : end
        if let z = try? ManualLoopTools.nearestZeroCrossing(Decoders.factory(url), frame: f) { setMarker(m, z) }
    }

    // MARK: actions

    private var previewLabel: String { "your loop" }

    private func currentRegion() -> LoopRegion {
        LoopRegion(startFrame: start, endFrame: end, crossfadeFrames: (editing?.crossfadeMs ?? 30) * rate / 1000, correlation: editing?.correlation ?? 0.5)
    }

    private func preview() {
        if player.preview?.label == previewLabel { player.endPreview(); return }
        pushPreview()
    }

    private func pushPreview() {
        player.startPreview(currentRegion(), label: previewLabel, for: track)
    }

    private func save(replace: Bool) {
        if let problem = SavedLoop.validate(startFrame: start, endFrame: end, sampleRate: rate, totalFrames: totalFrames) {
            message = problem; return
        }
        busy = true
        let url = library.fileURL(track)
        let s = start, e = end
        DispatchQueue.global(qos: .userInitiated).async {
            let seam = (try? ManualLoopTools.measureSeam(Decoders.factory(url), start: s, end: e)) ?? (correlation: 0.5, crossfadeMs: 30)
            DispatchQueue.main.async {
                busy = false
                let n = name.trimmingCharacters(in: .whitespaces)
                if replace, let old = editing {
                    library.updateLoop(old.id) { l in
                        l.startFrame = s; l.endFrame = e; l.sampleRate = rate
                        l.crossfadeMs = seam.crossfadeMs; l.correlation = seam.correlation
                        l.name = n.isEmpty ? l.name : n; l.origin = .manual
                    }
                    library.selectLoop(old.id, for: track.id)
                } else {
                    library.saveLoop(SavedLoop(trackId: track.id, name: n.isEmpty ? nil : n, startFrame: s, endFrame: e, sampleRate: rate,
                                               crossfadeMs: seam.crossfadeMs, correlation: seam.correlation, origin: .manual,
                                               trackTitle: track.title, trackArtist: track.artist))
                }
                player.endPreview()
                if player.current?.id == track.id { player.applyLoop() }
                dismiss()
            }
        }
    }

    private func load() async {
        let url = library.fileURL(track)
        let res: Result<(peaks: [Float], totalFrames: Int64, rate: Int), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let src = try Decoders.open(url)
                let r = src.sampleRate
                src.close()
                let p = try WaveformBuilder.peaks(Decoders.factory(url), buckets: 600)
                return .success((p.peaks, p.totalFrames, r))
            } catch { return .failure(error) }
        }.value
        switch res {
        case .failure(let e):
            loadError = "The waveform could not be read: \((e as? LocalizedError)?.errorDescription ?? e.localizedDescription)"
        case .success(let v):
            let mx = max(v.peaks.max() ?? 1, 0.0001)
            rate = v.rate
            totalFrames = v.totalFrames
            if let l = editing {
                let k = Double(v.rate) / Double(l.sampleRate)
                start = Int64(Double(l.startFrame) * k); end = Int64(Double(l.endFrame) * k); name = l.name ?? ""
            } else if let r = initial {
                start = r.startFrame; end = r.endFrame
            } else if let cur = player.resolved, player.current?.id == track.id {
                start = cur.region.startFrame; end = cur.region.endFrame
            } else {
                start = v.totalFrames / 4; end = v.totalFrames * 3 / 4
            }
            end = min(end, v.totalFrames)
            initialStart = start; initialEnd = end
            peaks = v.peaks.map { ($0 / mx).squareRoot() }
        }
    }
}
